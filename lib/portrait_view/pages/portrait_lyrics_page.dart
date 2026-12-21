import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:sylvakru/base/audio_handler.dart';
import 'package:sylvakru/base/data/library.dart';
import 'package:sylvakru/base/services/color_manager.dart';
import 'package:sylvakru/base/app.dart';
import 'package:sylvakru/base/asset_images.dart';
import 'package:sylvakru/base/services/interaction.dart';
import 'package:sylvakru/base/utils/dynamic_lyrics_page_route.dart';
import 'package:sylvakru/base/widgets/buttons.dart';
import 'package:sylvakru/base/widgets/cover_art_widget.dart';
import 'package:sylvakru/base/widgets/my_divider.dart';
import 'package:sylvakru/base/widgets/playlist_widgets.dart';
import 'package:sylvakru/base/data/setting.dart';
import 'package:sylvakru/base/widgets/song_info.dart';
import 'package:sylvakru/portrait_view/sleep_timer.dart';
import 'package:sylvakru/base/widgets/my_sheet.dart';
import 'package:sylvakru/l10n/generated/app_localizations.dart';
import 'package:sylvakru/base/widgets/lyric_list_view.dart';
import 'package:sylvakru/base/services/lyric_bridge_service.dart';
import 'package:sylvakru/base/services/jam_bridge_service.dart';
import 'package:sylvakru/base/widgets/jam_session_sheet.dart';
import 'package:sylvakru/base/my_audio_metadata.dart';
import 'package:sylvakru/base/data/playlist.dart';
import 'package:sylvakru/base/widgets/seekbar.dart';
import 'package:sylvakru/base/utils/metadata_utils.dart';
import 'package:smooth_corner/smooth_corner.dart';
import 'package:text_scroll/text_scroll.dart';

class PortraitLyricsPage extends StatefulWidget {
  const PortraitLyricsPage({super.key});

  @override
  State<PortraitLyricsPage> createState() => _PortraitLyricsPageState();
}

class _PortraitLyricsPageState extends State<PortraitLyricsPage> {
  final dragOffsetNotifier = ValueNotifier(0.0);

  final canDragNotifier = ValueNotifier(false);

  final draggingNotifier = ValueNotifier(false);

  int _animationDuration = 0;

  Timer? concealRouteTimer;

  final enableAllNotifier = ValueNotifier(Platform.isAndroid ? false : true);

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await Future.delayed(Duration(milliseconds: 500));
      if (Platform.isAndroid) {
        enableAllNotifier.value = true;
      }
      canDragNotifier.value = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.heightOf(context);
    final screenWidth = MediaQuery.widthOf(context);

    bool isShort = screenHeight - 400 < screenWidth * 0.85;

    return ValueListenableBuilder(
      valueListenable: canDragNotifier,
      builder: (context, value, child) {
        return GestureDetector(
          onVerticalDragStart: value
              ? (_) {
                  draggingNotifier.value = true;
                  concealRouteTimer?.cancel();
                  final route = ModalRoute.of(context);
                  if (route is DynamicLyricsPageRoute) {
                    route.revealRoutesBelow();
                  }
                }
              : null,
          onVerticalDragUpdate: value
              ? (details) {
                  _animationDuration = 0;
                  dragOffsetNotifier.value += details.delta.dy;
                  dragOffsetNotifier.value = dragOffsetNotifier.value.clamp(
                    0.0,
                    screenHeight,
                  );
                }
              : null,

          onVerticalDragEnd: value
              ? (details) {
                  double velocity = details.primaryVelocity ?? 0;

                  if (dragOffsetNotifier.value * 3 > screenHeight ||
                      velocity > 500) {
                    Navigator.pop(context);
                  } else {
                    _animationDuration = 250;
                    dragOffsetNotifier.value = 0.0;
                    concealRouteTimer = Timer(Duration(milliseconds: 250), () {
                      draggingNotifier.value = false;
                      final route = ModalRoute.of(context);
                      if (route is DynamicLyricsPageRoute) {
                        route.concealRoutesBelow();
                      }
                    });
                  }
                }
              : null,
          onVerticalDragCancel: value
              ? () {
                  _animationDuration = 250;
                  dragOffsetNotifier.value = 0.0;
                  concealRouteTimer = Timer(Duration(milliseconds: 250), () {
                    draggingNotifier.value = false;
                    final route = ModalRoute.of(context);
                    if (route is DynamicLyricsPageRoute) {
                      route.concealRoutesBelow();
                    }
                  });
                }
              : null,
          child: child,
        );
      },
      child: ValueListenableBuilder(
        valueListenable: dragOffsetNotifier,
        builder: (context, value, child) {
          return AnimatedContainer(
            duration: Duration(milliseconds: _animationDuration),
            curve: Curves.easeOutCubic,
            transform: Matrix4.translationValues(0, value, 0),
            child: child,
          );
        },
        child: content(isShort),
      ),
    );
  }

  Widget content(bool isShort) {
    return ValueListenableBuilder(
      valueListenable: currentSongNotifier,
      builder: (context, currentSong, child) {
        return AnnotatedRegion(
          value: lyricsPageForegroundColor.value.computeLuminance() > 0.5
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark,
          child: ValueListenableBuilder(
            valueListenable: draggingNotifier,
            builder: (context, value, child) {
              return Material(
                color: Colors.transparent,
                shape: SmoothRectangleBorder(
                  smoothness: 0.6,
                  borderRadius: .only(
                    topLeft: Radius.circular(value ? screenTopLeftRadius : 0),
                    topRight: Radius.circular(value ? screenTopRightRadius : 0),
                  ),
                ),
                clipBehavior: value ? .antiAliasWithSaveLayer : .antiAlias,
                child: child,
              );
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (lyricsPageThemeNotifier.value == .vivid) ...[
                  CoverArtWidget(
                    picture: currentSong?.picture,
                    color: colorManager
                        .getSpecificLyricsPageCoverArtBaseColor(),
                  ),
                  RepaintBoundary(
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
                      child: AnimatedContainer(
                        duration: Duration(milliseconds: 300),
                        curve: Curves.easeInOutCubic,
                        color: currentCoverArtColor.withAlpha(180),
                      ),
                    ),
                  ),
                ],
                Container(
                  color: lyricsPageBackgroundColor.value,
                  child: Column(
                    children: [
                      SizedBox(height: MediaQuery.of(context).padding.top + 15),
                      if (isShort)
                        Row(
                          children: [
                            SizedBox(width: 20),
                            Hero(
                              tag: 'cover',
                              flightShuttleBuilder:
                                  (
                                    flightContext,
                                    animation,
                                    flightDirection,
                                    fromHeroContext,
                                    toHeroContext,
                                  ) => FittedBox(child: toHeroContext.widget),
                              child: CoverArtWidget(
                                size: 80,
                                borderRadius: 8,
                                picture: currentSong?.picture,
                                useResize: false,
                              ),
                            ),
                            SizedBox(width: 15),

                            Expanded(
                              child: Column(
                                crossAxisAlignment: .start,
                                children: [
                                  TextScroll(
                                    getTitle(currentSong),
                                    velocity: const Velocity(
                                      pixelsPerSecond: Offset(40, 0),
                                    ),
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 20,
                                      color: lyricsPageHighlightTextColor.value,
                                      overflow: .ellipsis,
                                    ),
                                    intervalSpaces: 10,
                                    pauseBetween: Duration(seconds: 2),
                                  ),
                                  SizedBox(height: 10),
                                  TextScroll(
                                    '${getArtist(currentSong)} - ${getAlbum(currentSong)}',
                                    velocity: const Velocity(
                                      pixelsPerSecond: Offset(40, 0),
                                    ),
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: lyricsPageForegroundColor.value,
                                      overflow: .ellipsis,
                                    ),
                                    intervalSpaces: 10,
                                    pauseBetween: Duration(seconds: 2),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(width: 20),
                          ],
                        )
                      else ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 30),
                          child: SizedBox(
                            height: 36,
                            child: ValueListenableBuilder(
                              valueListenable: enableAllNotifier,
                              builder: (context, value, child) {
                                final data = getTitle(currentSong);
                                final textStyle = TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 20,
                                  color: lyricsPageHighlightTextColor.value,
                                  overflow: .ellipsis,
                                );
                                if (!value) {
                                  return Text(data, style: textStyle);
                                }
                                return TextScroll(
                                  textAlign: .center,
                                  data,
                                  velocity: const Velocity(
                                    pixelsPerSecond: Offset(40, 0),
                                  ),
                                  style: textStyle,
                                  intervalSpaces: 10,
                                  pauseBetween: Duration(seconds: 2),
                                );
                              },
                            ),
                          ),
                        ),

                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 30),
                          child: SizedBox(
                            height: 28,
                            child: ValueListenableBuilder(
                              valueListenable: enableAllNotifier,
                              builder: (context, value, child) {
                                final data =
                                    '${getArtist(currentSong)} - ${getAlbum(currentSong)}';
                                final textStyle = TextStyle(
                                  fontSize: 14,
                                  color: lyricsPageForegroundColor.value,
                                  overflow: .ellipsis,
                                );
                                if (!value) {
                                  return Text(data, style: textStyle);
                                }
                                return TextScroll(
                                  textAlign: .center,
                                  data,
                                  velocity: const Velocity(
                                    pixelsPerSecond: Offset(40, 0),
                                  ),
                                  style: textStyle,
                                  intervalSpaces: 10,
                                  pauseBetween: Duration(seconds: 2),
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                      SizedBox(height: 10),

                      Expanded(
                        child: PageView(
                          children: [
                            controlsPage(context, currentSong, isShort),
                            ValueListenableBuilder(
                              valueListenable: enableAllNotifier,
                              builder: (context, value, child) {
                                if (!value) {
                                  return SizedBox.shrink();
                                }
                                return expandedLyricsPage(context, currentSong);
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget lyricWidget(
    MyAudioMetadata? currentSong,
    EdgeInsetsGeometry padding,
    bool expanded,
  ) {
    return Expanded(
      child: Padding(
        padding: padding,
        child: ShaderMask(
          shaderCallback: (rect) {
            return LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent, // fade out at top
                Colors.grey.shade50, // fully visible
                Colors.grey.shade50, // fully visible
                Colors.transparent, // fade out at bottom
              ],
              stops: [0.0, 0.1, 0.8, 1.0], // adjust fade height
            ).createShader(rect);
          },
          blendMode: BlendMode.dstIn,
          // use key to force update
          child: currentSong == null
              ? SizedBox()
              : ValueListenableBuilder(
                  valueListenable: enableAllNotifier,
                  builder: (context, value, child) {
                    if (!value) {
                      return SizedBox.shrink();
                    }
                    return ValueListenableBuilder<int>(
                      valueListenable: lyricBridge.lyricsRevisionNotifier,
                      builder: (context, rev, _) {
                        final parsed = currentSong.parsedLyrics;
                        if (parsed == null) {
                          return SizedBox.shrink();
                        }
                        return LyricsListView(
                          key: ValueKey('${currentSong.id}:$rev'),
                          expanded: expanded,
                          lines: parsed.lines,
                          isKaraoke: parsed.isKaraoke,
                        );
                      },
                    );
                  },
                ),
        ),
      ),
    );
  }

  Widget controlsPage(
    BuildContext context,
    MyAudioMetadata? currentSong,
    bool isShort,
  ) {
    final mobileWidth = MediaQuery.widthOf(context);

    return Column(
      children: [
        if (!isShort) ...[
          Hero(
            tag: 'cover',
            flightShuttleBuilder:
                (
                  flightContext,
                  animation,
                  flightDirection,
                  fromHeroContext,
                  toHeroContext,
                ) => FittedBox(child: toHeroContext.widget),
            child: CoverArtWidget(
              size: mobileWidth * 0.84,
              borderRadius: mobileWidth * 0.04,
              picture: currentSong?.picture,
              elevation: 15,
              color: colorManager.getSpecificLyricsPageCoverArtBaseColor(),
              useResize: false,
            ),
          ),

          const SizedBox(height: 30),
        ],

        lyricWidget(
          currentSong,
          EdgeInsets.symmetric(horizontal: isShort ? 0 : 40),
          false,
        ),

        Row(
          children: [
            SizedBox(width: 25),
            FavoriteButton(),
            _jamActionButton(context),
            IconButton(
              color: lyricsPageForegroundColor.value,
              onPressed: () {
                displayTimedPauseSetting(context);
              },
              icon: ImageIcon(timerImage, size: 25),
            ),
            remainTimesText(textColor: lyricsPageForegroundColor.value),
            Spacer(),
            _lyricBridgeTranslateButton(currentSong, compact: true),
            _lyricBridgeRomanizeButton(compact: true),
            IconButton(
              color: lyricsPageForegroundColor.value,
              onPressed: () {
                lyricsFontSizeOffsetNotifier.value += 2;
                setting.save();
              },
              icon: Icon(Icons.text_increase_rounded),
            ),
            IconButton(
              color: lyricsPageForegroundColor.value,
              onPressed: () {
                if (lyricsFontSizeOffsetNotifier.value < -2) {
                  return;
                }
                lyricsFontSizeOffsetNotifier.value -= 2;
                setting.save();
              },
              icon: Icon(Icons.text_decrease_rounded),
            ),

            moreButton(currentSong),

            SizedBox(width: 25),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 30),
          child: ValueListenableBuilder(
            valueListenable: lyricsPageForegroundColor.valueNotifier,
            builder: (context, value, child) {
              return SeekBar(color: value, widgetHeight: 60, seekBarHeight: 40);
            },
          ),
        ),

        playControls(),

        SizedBox(height: 40),
      ],
    );
  }

  Widget moreButton(MyAudioMetadata? currentSong) {
    final l10n = AppLocalizations.of(context);
    return IconButton(
      onPressed: () {
        tryVibrate();
        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          builder: (context) {
            return MySheet(
              height: 250,
              ValueListenableBuilder(
                valueListenable: lyricsPageForegroundColor.valueNotifier,
                builder: (context, value, child) {
                  return Column(
                    children: [
                      SizedBox(height: 5),

                      ListTile(
                        leading: CoverArtWidget(
                          size: 50,
                          borderRadius: 5,
                          picture: currentSong?.picture,
                        ),
                        title: Text(
                          getTitle(currentSong),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: value),
                        ),
                        subtitle: Text(
                          "${getArtist(currentSong)} - ${getAlbum(currentSong)}",
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: value),
                        ),
                      ),

                      SizedBox(height: 5),
                      MyDivider(
                        color: lyricsPageDividerColor,
                        thickness: 0.5,
                        height: 1,
                      ),
                      SizedBox(height: 5),

                      Expanded(
                        child: ListView(
                          physics: const ClampingScrollPhysics(),
                          children: [
                            ListTile(
                              leading: Icon(Icons.add_rounded, color: value),
                              title: Text(
                                l10n.add2Playlist,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: value,
                                ),
                              ),
                              visualDensity: const VisualDensity(
                                horizontal: 0,
                                vertical: -4,
                              ),
                              onTap: () {
                                Navigator.pop(context);

                                showAddPlaylistDialog(context, [currentSong!]);
                              },
                            ),

                            ListTile(
                              leading: Transform.scale(
                                scale: 0.85,
                                child: Icon(
                                  Icons.info_outline_rounded,
                                  color: value,
                                ),
                              ),
                              title: Text(
                                l10n.songInfo,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: value,
                                ),
                              ),
                              visualDensity: const VisualDensity(
                                horizontal: 0,
                                vertical: -4,
                              ),
                              onTap: () {
                                Navigator.pop(context);
                                showAnimationDialog(
                                  context: context,
                                  child: SongInfo(song: currentSong!),
                                );
                              },
                            ),

                            ListTile(
                              leading: ImageIcon(
                                desktopLyricsImage,
                                color: value,
                              ),
                              title: Text(
                                l10n.adjustLyrics,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: value,
                                ),
                              ),
                              visualDensity: const VisualDensity(
                                horizontal: 0,
                                vertical: -4,
                              ),
                              onTap: () {
                                Navigator.pop(context);
                                showAdjustLyrics(context);
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            );
          },
        );
      },
      icon: Icon(Icons.more_vert, color: lyricsPageForegroundColor.value),
    );
  }

  void showAdjustLyrics(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        final l10n = AppLocalizations.of(context);

        return MySheet(
          height: 200,
          ValueListenableBuilder(
            valueListenable: lyricsPageForegroundColor.valueNotifier,
            builder: (context, value, child) {
              return Column(
                children: [
                  SizedBox(height: 10),
                  Row(
                    children: [
                      SizedBox(width: 20),
                      Text(
                        l10n.fontSize,
                        style: .new(fontWeight: .bold, color: value),
                      ),
                      Spacer(),

                      IconButton(
                        color: value,
                        onPressed: () {
                          if (lyricsFontSizeOffsetNotifier.value < -2) {
                            return;
                          }
                          lyricsFontSizeOffsetNotifier.value -= 2;
                          setting.save();
                        },
                        icon: ImageIcon(minimizeImage),
                      ),
                      ValueListenableBuilder(
                        valueListenable: lyricsFontSizeOffsetNotifier,
                        builder: (context, fontSizeOffset, child) {
                          return SizedBox(
                            width: 50,
                            child: Text(
                              textAlign: .center,
                              fontSizeOffset.toString(),
                              style: .new(fontWeight: .bold, color: value),
                            ),
                          );
                        },
                      ),
                      IconButton(
                        color: value,
                        onPressed: () {
                          lyricsFontSizeOffsetNotifier.value += 2;
                          setting.save();
                        },
                        icon: Icon(Icons.add),
                      ),
                      SizedBox(width: 20),
                    ],
                  ),

                  StatefulBuilder(
                    builder: (context, thisSetState) {
                      bool saving = false;
                      final currentSong = currentSongNotifier.value!;
                      return Row(
                        children: [
                          SizedBox(width: 20),
                          Text(
                            l10n.offset,
                            style: .new(fontWeight: .bold, color: value),
                          ),
                          Spacer(),

                          IconButton(
                            color: value,
                            onPressed: () async {
                              if (saving) {
                                return;
                              }
                              currentSong.lyricsTimeOffset -= 100;

                              saving = true;
                              await library.updateLyricsTimeOffset(currentSong);

                              thisSetState(() {});
                            },
                            icon: ImageIcon(minimizeImage),
                          ),
                          SizedBox(
                            width: 50,
                            child: Text(
                              textAlign: .center,
                              '${currentSong.lyricsTimeOffset / 1000} s',
                              style: .new(fontWeight: .bold, color: value),
                            ),
                          ),
                          IconButton(
                            color: value,
                            onPressed: () async {
                              if (saving) {
                                return;
                              }
                              currentSong.lyricsTimeOffset += 100;

                              saving = true;
                              await library.updateLyricsTimeOffset(currentSong);

                              thisSetState(() {});
                            },
                            icon: Icon(Icons.add),
                          ),

                          SizedBox(width: 20),
                        ],
                      );
                    },
                  ),

                  Row(
                    children: [
                      SizedBox(width: 20),
                      Text(
                        l10n.fontWeight,
                        style: .new(fontWeight: .bold, color: value),
                      ),
                      Expanded(
                        child: ValueListenableBuilder<FontWeight>(
                          valueListenable: lyricsFontWeightNotifier,
                          builder: (context, weight, _) {
                            final fontWeights = [
                              FontWeight.w100,
                              FontWeight.w200,
                              FontWeight.w300,
                              FontWeight.w400,
                              FontWeight.w500,
                              FontWeight.w600,
                              FontWeight.w700,
                              FontWeight.w800,
                              FontWeight.w900,
                            ];
                            final index = fontWeights.indexOf(weight);

                            return SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 3,

                                activeTrackColor: value,
                                inactiveTrackColor: value,

                                thumbColor: value,

                                overlayColor: Colors.transparent,

                                tickMarkShape: const RoundSliderTickMarkShape(
                                  tickMarkRadius: 1.5,
                                ),
                                activeTickMarkColor:
                                    value.computeLuminance() > 0.5
                                    ? Colors.black
                                    : Colors.white,
                                inactiveTickMarkColor:
                                    value.computeLuminance() > 0.5
                                    ? Colors.black
                                    : Colors.white,

                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 4,
                                ),
                              ),
                              child: Slider(
                                value: index.toDouble(),
                                min: 0,
                                max: (fontWeights.length - 1).toDouble(),
                                divisions: fontWeights.length - 1,
                                onChanged: (value) {
                                  lyricsFontWeightNotifier.value =
                                      fontWeights[value.round()];
                                  setting.save();
                                },
                              ),
                            );
                          },
                        ),
                      ),

                      SizedBox(width: 5),
                    ],
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget playControls() {
    final value = lyricsPageForegroundColor.value;
    return Row(
      children: [
        SizedBox(width: 25),

        playModeButton(32, iconColor: value),

        Spacer(),

        skip2PreviousButton(32, iconColor: value),

        Spacer(),

        playOrPauseButton(50, iconColor: value),

        Spacer(),

        skip2NextButton(32, iconColor: value),

        Spacer(),

        showPlayQueueButton(32, iconColor: value),

        SizedBox(width: 25),
      ],
    );
  }

  Widget expandedLyricsPage(
    BuildContext context,
    MyAudioMetadata? currentSong,
  ) {
    return Stack(
      children: [
        Column(
          children: [
            lyricWidget(currentSong, .zero, true),
            SizedBox(height: 50),
          ],
        ),

        Positioned(
          left: 20,
          bottom: 44,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _lyricBridgeTranslateButton(currentSong, compact: false),
              const SizedBox(width: 8),
              _lyricBridgeRomanizeButton(compact: false),
              const SizedBox(width: 8),
              _jamActionButton(context, pillStyle: true),
            ],
          ),
        ),

        Positioned(
          right: 25,
          bottom: 40,
          child: ValueListenableBuilder(
            valueListenable: lyricsPageForegroundColor.valueNotifier,
            builder: (context, value, child) {
              return IconButton(
                color: value,
                icon: ValueListenableBuilder(
                  valueListenable: isPlayingNotifier,
                  builder: (_, isPlaying, _) {
                    return Icon(
                      isPlaying
                          ? Icons.pause_circle_rounded
                          : Icons.play_circle_rounded,
                      size: 48,
                    );
                  },
                ),
                onPressed: () => audioHandler.togglePlay(),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _lyricBridgeTranslateButton(
    MyAudioMetadata? currentSong, {
    required bool compact,
  }) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        lyricBridge.isConfiguredNotifier,
        lyricBridge.translationEnabledNotifier,
        lyricBridge.isTranslatingNotifier,
        lyricsPageForegroundColor.valueNotifier,
      ]),
      builder: (context, _) {
        if (!lyricBridge.isConfigured) return const SizedBox.shrink();
        final enabled = lyricBridge.translationEnabledNotifier.value;
        final loading = lyricBridge.isTranslatingNotifier.value;
        final fg = lyricsPageForegroundColor.value;

        void onTap() {
          tryVibrate();
          lyricBridge.toggleTranslation();
          if (lyricBridge.translationEnabledNotifier.value &&
              currentSong != null) {
            lyricBridge.enrichLyricsForSong(currentSong);
          }
        }

        void onLongPress() {
          if (currentSong == null) return;
          tryVibrate();
          showCenterMessage('Retranslating lyrics...');
          lyricBridge.enrichLyricsForSong(currentSong, force: true);
        }

        if (compact) {
          return GestureDetector(
            onLongPress: onLongPress,
            child: IconButton(
              tooltip: 'Translate (hold to retranslate)',
              onPressed: onTap,
              icon: loading
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: fg,
                      ),
                    )
                  : Icon(
                      Icons.translate_rounded,
                      size: 22,
                      color: enabled ? Colors.lightGreenAccent : fg.withAlpha(150),
                    ),
            ),
          );
        }

        return GestureDetector(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: enabled
                  ? Colors.lightGreenAccent.withAlpha(42)
                  : Colors.black.withAlpha(80),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: enabled
                    ? Colors.lightGreenAccent.withAlpha(160)
                    : fg.withAlpha(70),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (loading)
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: fg,
                    ),
                  )
                else
                  Icon(
                    Icons.translate_rounded,
                    size: 18,
                    color: enabled ? Colors.lightGreenAccent : fg,
                  ),
                const SizedBox(width: 6),
                Text(
                  lyricBridge.resolvedTargetLanguage().toUpperCase(),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: enabled ? Colors.lightGreenAccent : fg,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _lyricBridgeRomanizeButton({required bool compact}) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        lyricBridge.isConfiguredNotifier,
        lyricBridge.romanizationEnabledNotifier,
        lyricsPageForegroundColor.valueNotifier,
      ]),
      builder: (context, _) {
        if (!lyricBridge.isConfigured) return const SizedBox.shrink();
        final enabled = lyricBridge.romanizationEnabledNotifier.value;
        final fg = lyricsPageForegroundColor.value;

        void onTap() {
          tryVibrate();
          lyricBridge.toggleRomanization();
        }

        if (compact) {
          return IconButton(
            tooltip: 'Romanization',
            onPressed: onTap,
            icon: Icon(
              Icons.abc_rounded,
              size: 24,
              color: enabled ? Colors.amberAccent : fg.withAlpha(150),
            ),
          );
        }

        return GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: enabled
                  ? Colors.amberAccent.withAlpha(42)
                  : Colors.black.withAlpha(80),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: enabled
                    ? Colors.amberAccent.withAlpha(160)
                    : fg.withAlpha(70),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.abc_rounded,
                  size: 20,
                  color: enabled ? Colors.amberAccent : fg,
                ),
                const SizedBox(width: 4),
                Text(
                  'ROM',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: enabled ? Colors.amberAccent : fg,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _jamActionButton(BuildContext context, {bool pillStyle = false}) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        jamBridge.badgeNotifier,
        lyricsPageForegroundColor.valueNotifier,
      ]),
      builder: (context, _) {
        final badge = jamBridge.badgeNotifier.value;
        final active = badge.active;
        final count = badge.count;
        final fg = lyricsPageForegroundColor.value;

        if (pillStyle) {
          return GestureDetector(
            onTap: () {
              tryVibrate();
              showJamSessionPanel(context);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: active
                    ? Colors.greenAccent.withAlpha(45)
                    : Colors.black.withAlpha(80),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: active
                      ? Colors.greenAccent.withAlpha(180)
                      : fg.withAlpha(70),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.group_rounded,
                    size: 18,
                    color: active ? Colors.greenAccent : fg,
                  ),
                  if (active) ...[
                    const SizedBox(width: 5),
                    Text(
                      '$count',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: Colors.greenAccent,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }

        return IconButton(
          tooltip: active ? 'Jam active ($count online)' : 'Start / Join Jam',
          onPressed: () {
            tryVibrate();
            showJamSessionPanel(context);
          },
          icon: Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(
                Icons.group_rounded,
                size: 24,
                color: active ? Colors.greenAccent : fg,
              ),
              if (active)
                Positioned(
                  right: -6,
                  top: -4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.greenAccent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$count',
                      style: const TextStyle(
                        color: Colors.black,
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class FavoriteButton extends StatelessWidget {
  const FavoriteButton({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: currentSongNotifier,
      builder: (_, currentSong, _) {
        if (currentSong == null) return SizedBox();
        return ValueListenableBuilder(
          valueListenable: currentSong.isFavoriteNotifier,
          builder: (_, value, _) {
            return IconButton(
              color: lyricsPageForegroundColor.value,

              onPressed: () {
                tryVibrate();
                toggleFavoriteState(currentSong);
              },
              icon: Transform.scale(
                scale: 1.1,
                child: Icon(
                  value ? Icons.star_rounded : Icons.star_outline_rounded,
                  color: value ? Colors.red : null,
                  size: 25,
                ),
              ),
            );
          },
        );
      },
    );
  }
}
