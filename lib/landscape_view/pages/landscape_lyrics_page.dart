import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:sylvakru/base/audio_handler.dart';
import 'package:sylvakru/base/services/color_manager.dart';
import 'package:sylvakru/base/app.dart';
import 'package:sylvakru/base/asset_images.dart';
import 'package:sylvakru/base/services/interaction.dart';
import 'package:sylvakru/base/widgets/buttons.dart';
import 'package:sylvakru/base/widgets/cover_art_widget.dart';
import 'package:sylvakru/base/data/setting.dart';
import 'package:sylvakru/landscape_view/speaker.dart';
import 'package:sylvakru/landscape_view/title_bar.dart';
import 'package:sylvakru/landscape_view/volume_bar.dart';
import 'package:sylvakru/base/widgets/lyric_list_view.dart';
import 'package:sylvakru/base/services/lyric_bridge_service.dart';
import 'package:sylvakru/base/services/jam_bridge_service.dart';
import 'package:sylvakru/base/widgets/jam_session_sheet.dart';
import 'package:sylvakru/base/widgets/seekbar.dart';
import 'package:sylvakru/base/my_audio_metadata.dart';
import 'package:sylvakru/base/utils/metadata_utils.dart';
import 'package:text_scroll/text_scroll.dart';

class LandscapeLyricsPage extends StatefulWidget {
  const LandscapeLyricsPage({super.key});

  @override
  State<StatefulWidget> createState() => _LandscapeLyricsPageState();
}

class _LandscapeLyricsPageState extends State<LandscapeLyricsPage> {
  Timer? immersiveModeTimer;
  final ValueNotifier<bool> immersiveModeNotifier = ValueNotifier(false);

  @override
  void dispose() {
    immersiveModeTimer?.cancel();
    immersiveModeNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    immersiveModeTimer?.cancel();
    immersiveModeTimer = Timer(const Duration(milliseconds: 5000), () {
      immersiveModeNotifier.value = true;
    });
    final mediaQueryData = MediaQuery.of(context);
    final pageWidth = mediaQueryData.size.width;
    final pageHight =
        mediaQueryData.size.height -
        mediaQueryData.padding.top -
        mediaQueryData.padding.bottom;
    return ValueListenableBuilder(
      valueListenable: immersiveModeNotifier,
      builder: (context, value, child) {
        return MouseRegion(
          cursor: value ? SystemMouseCursors.none : MouseCursor.defer,
          onHover: (event) {
            immersiveModeNotifier.value = false;
            immersiveModeTimer?.cancel();
            immersiveModeTimer = Timer(const Duration(milliseconds: 5000), () {
              immersiveModeNotifier.value = true;
            });
          },
          child: child,
        );
      },
      child: immersiveWideLayoutNotifier.value
          ? content(pageWidth, pageHight)
          : SafeArea(child: content(pageWidth, pageHight)),
    );
  }

  Widget content(double pageWidth, double pageHight) {
    return ValueListenableBuilder(
      valueListenable: currentSongNotifier,
      builder: (context, currentSong, child) {
        final coverArtSize = min(
          pageWidth * (isMobile ? 0.35 : 0.3),
          pageHight * (isMobile ? 0.7 : 0.6),
        );

        return Material(
          color: Colors.transparent,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (lyricsPageThemeNotifier.value == .vivid) ...[
                CoverArtWidget(
                  picture: currentSong?.picture,
                  color: colorManager.getSpecificLyricsPageCoverArtBaseColor(),
                ),
                RepaintBoundary(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(
                      sigmaX: pageWidth * 0.03,
                      sigmaY: pageHight * 0.03,
                    ),
                    child: AnimatedContainer(
                      duration: Duration(milliseconds: 300),
                      curve: Curves.easeInOutCubic,
                      color: currentCoverArtColor.withAlpha(180),
                    ),
                  ),
                ),
              ],

              ValueListenableBuilder(
                valueListenable: lyricsPageBackgroundColor.valueNotifier,
                builder: (context, value, child) {
                  return Container(color: value, child: child);
                },
                child: Row(
                  children: [
                    Spacer(),
                    Column(
                      children: [
                        if (pageHight >= 600) SizedBox(height: 75),
                        Spacer(),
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
                          child: GestureDetector(
                            onVerticalDragEnd: (details) {
                              if (isMobile &&
                                  (details.primaryVelocity ?? 0) > 500) {
                                Navigator.pop(context);
                              }
                            },
                            child: CoverArtWidget(
                              size: coverArtSize,
                              borderRadius: coverArtSize * 0.05,
                              picture: currentSong?.picture,
                              elevation: 15,
                              color: colorManager
                                  .getSpecificLyricsPageCoverArtBaseColor(),
                              useResize: false,
                            ),
                          ),
                        ),
                        if (pageHight >= 600) ...[
                          information(coverArtSize, pageHight, currentSong),
                          playControls(coverArtSize, pageHight, currentSong),
                        ],

                        Spacer(),
                      ],
                    ),
                    SizedBox(width: pageWidth * 0.05),
                    SizedBox(
                      width: pageWidth * 0.45,
                      child: Column(
                        children: [
                          if (!isMobile) SizedBox(height: 75),

                          if (pageHight < 600) ...[
                            SizedBox(height: 15),

                            information(
                              pageWidth * 0.4,
                              pageHight,
                              currentSong,
                            ),
                          ],

                          Expanded(
                            child: ScrollConfiguration(
                              behavior: ScrollConfiguration.of(
                                context,
                              ).copyWith(scrollbars: false),
                              child: currentSong == null
                                  ? SizedBox()
                                  : ValueListenableBuilder<int>(
                                      valueListenable:
                                          lyricBridge.lyricsRevisionNotifier,
                                      builder: (context, rev, _) {
                                        final parsed = currentSong.parsedLyrics;
                                        if (parsed == null) {
                                          return SizedBox();
                                        }
                                        return LyricsListView(
                                          key: ValueKey(
                                            '${currentSong.id}:$rev',
                                          ),
                                          expanded: pageHight < 600
                                              ? false
                                              : true,
                                          lines: parsed.lines,
                                          isKaraoke: parsed.isKaraoke,
                                        );
                                      },
                                    ),
                            ),
                          ),

                          if (pageHight < 600) ...[
                            playControls(
                              pageWidth * 0.45,
                              pageHight,
                              currentSong,
                            ),
                            SizedBox(height: 10),
                          ],
                        ],
                      ),
                    ),
                    SizedBox(width: pageWidth * 0.05),
                  ],
                ),
              ),

              Positioned(
                right: pageHight < 600 ? pageWidth * 0.05 : 60,
                bottom: 100,
                child: ValueListenableBuilder(
                  valueListenable: immersiveModeNotifier,
                  builder: (context, value, child) {
                    List<Widget> children = [
                      ListenableBuilder(
                        listenable: Listenable.merge([
                          lyricBridge.isConfiguredNotifier,
                          lyricBridge.translationEnabledNotifier,
                          lyricBridge.isTranslatingNotifier,
                        ]),
                        builder: (context, _) {
                          if (!lyricBridge.isConfigured) {
                            return const SizedBox.shrink();
                          }
                          final enabled =
                              lyricBridge.translationEnabledNotifier.value;
                          final loading = lyricBridge.isTranslatingNotifier.value;
                          return GestureDetector(
                            onLongPress: () {
                              if (currentSong == null) return;
                              showCenterMessage('Retranslating lyrics...');
                              lyricBridge.enrichLyricsForSong(
                                currentSong,
                                forceRefresh: true,
                              );
                            },
                            child: IconButton(
                              tooltip: 'Translate (hold to retranslate)',
                              color: enabled
                                  ? Colors.lightGreenAccent
                                  : lyricsPageForegroundColor.value,
                              onPressed: () {
                                lyricBridge.toggleTranslation();
                                if (lyricBridge
                                        .translationEnabledNotifier.value &&
                                    currentSong != null) {
                                  lyricBridge.enrichLyricsForSong(currentSong);
                                }
                              },
                              icon: loading
                                  ? SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: lyricsPageForegroundColor.value,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.translate_rounded,
                                      size: 20,
                                    ),
                            ),
                          );
                        },
                      ),
                      ListenableBuilder(
                        listenable: Listenable.merge([
                          lyricBridge.isConfiguredNotifier,
                          lyricBridge.romanizationEnabledNotifier,
                        ]),
                        builder: (context, _) {
                          if (!lyricBridge.isConfigured) {
                            return const SizedBox.shrink();
                          }
                          final enabled =
                              lyricBridge.romanizationEnabledNotifier.value;
                          return IconButton(
                            tooltip: 'Romanization',
                            color: enabled
                                ? Colors.amberAccent
                                : lyricsPageForegroundColor.value,
                            onPressed: () => lyricBridge.toggleRomanization(),
                            icon: const Icon(Icons.abc_rounded, size: 22),
                          );
                        },
                      ),
                      ListenableBuilder(
                        listenable: jamBridge,
                        builder: (context, _) {
                          final active = jamBridge.isActive;
                          return IconButton(
                            tooltip: active
                                ? 'Jam (${jamBridge.room?.onlineCount ?? 0} online)'
                                : 'Jam Session',
                            color: active
                                ? Colors.greenAccent
                                : lyricsPageForegroundColor.value,
                            onPressed: () => showJamSessionPanel(context),
                            icon: const Icon(Icons.group_rounded, size: 20),
                          );
                        },
                      ),
                      IconButton(
                        color: lyricsPageForegroundColor.value,
                        onPressed: () {
                          lyricsFontSizeOffsetNotifier.value += 2;
                          setting.save();
                        },
                        icon: Icon(Icons.text_increase_rounded, size: 20),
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
                        icon: Icon(Icons.text_decrease_rounded, size: 18),
                      ),
                    ];
                    return Offstage(
                      offstage: value,
                      child: pageHight <= 600
                          ? Column(children: children)
                          : Row(children: children),
                    );
                  },
                ),
              ),

              if (!isMobile)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: immersiveModeNotifier,
                    builder: (context, value, child) {
                      return Offstage(offstage: value, child: child);
                    },
                    child: TitleBar(isMainPage: false),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget information(
    double width,
    double pageHight,
    MyAudioMetadata? currentSong,
  ) {
    return Column(
      children: [
        SizedBox(height: pageHight * 0.01),
        SizedBox(
          width: width - 30,
          height: 36,
          child: Center(
            child: ValueListenableBuilder(
              valueListenable: lyricsPageHighlightTextColor.valueNotifier,
              builder: (context, value, child) {
                return TextScroll(
                  key: UniqueKey(),
                  getTitle(currentSong),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 20,
                    color: value,
                  ),
                  velocity: const .new(pixelsPerSecond: .new(40, 0)),
                  intervalSpaces: 10,
                  pauseBetween: Duration(seconds: 2),
                );
              },
            ),
          ),
        ),

        SizedBox(
          width: width - 30,
          height: 28,
          child: Center(
            child: ValueListenableBuilder(
              valueListenable: lyricsPageForegroundColor.valueNotifier,
              builder: (context, value, child) {
                return TextScroll(
                  key: UniqueKey(),
                  '${getArtist(currentSong)} - ${getAlbum(currentSong)}',
                  style: TextStyle(fontSize: 14, color: value),
                  velocity: const .new(pixelsPerSecond: .new(40, 0)),
                  intervalSpaces: 10,
                  pauseBetween: Duration(seconds: 2),
                );
              },
            ),
          ),
        ),

        SizedBox(height: pageHight * 0.01),
      ],
    );
  }

  Widget playControls(
    double width,
    double pageHight,
    MyAudioMetadata? currentSong,
  ) {
    return ValueListenableBuilder(
      valueListenable: lyricsPageForegroundColor.valueNotifier,
      builder: (context, value, child) {
        return Column(
          children: [
            SizedBox(
              width: width - 15,
              child: SeekBar(color: value, widgetHeight: 20, seekBarHeight: 10),
            ),

            SizedBox(
              width: width,
              child: Row(
                children: [
                  playModeButton(25, iconColor: value),
                  Spacer(),

                  if (isTV) rewindButton(25, iconColor: value),

                  skip2PreviousButton(25, iconColor: value),

                  playOrPauseButton(35, iconColor: value),

                  skip2NextButton(25, iconColor: value),

                  if (isTV) forwardButton(25, iconColor: value),

                  Spacer(),
                  showPlayQueueButton(25, iconColor: value),
                ],
              ),
            ),
            if (!isMobile)
              SizedBox(
                width: width,
                child: Row(
                  children: [
                    Spacer(),

                    SizedBox(width: 40, child: Speaker(color: value)),
                    SizedBox(
                      height: 10,
                      width: width * 0.5,
                      child: VolumeBar(activeColor: value),
                    ),
                    SizedBox(
                      width: 40,
                      child: IconButton(
                        onPressed: () async {
                          showCenterMessage('Desktop lyrics has been removed');
                        },
                        icon: const ImageIcon(desktopLyricsImage, size: 25),

                        color: value,
                      ),
                    ),
                    Spacer(),
                  ],
                ),
              ),
            SizedBox(height: pageHight * 0.02),
          ],
        );
      },
    );
  }
}
