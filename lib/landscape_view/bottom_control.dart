import 'package:material_ui/material_ui.dart';
import 'package:sylvakru/base/audio_handler.dart';
import 'package:sylvakru/base/services/color_manager.dart';
import 'package:sylvakru/base/app.dart';
import 'package:sylvakru/base/asset_images.dart';
import 'package:sylvakru/base/services/interaction.dart';
import 'package:sylvakru/base/widgets/buttons.dart';
import 'package:sylvakru/base/widgets/cover_art_widget.dart';
import 'package:sylvakru/base/utils/dynamic_lyrics_page_route.dart';
import 'package:sylvakru/landscape_view/speaker.dart';
import 'package:sylvakru/landscape_view/volume_bar.dart';
import 'package:sylvakru/base/widgets/seekbar.dart';
import 'package:sylvakru/layer/lyrics_page_layer.dart';
import 'package:sylvakru/base/utils/metadata_utils.dart';
import 'package:sylvakru/base/services/jam_bridge_service.dart';
import 'package:sylvakru/base/widgets/jam_session_sheet.dart';
import 'package:smooth_corner/smooth_corner.dart';

class BottomControl extends StatelessWidget {
  const BottomControl({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: bottomColor.valueNotifier,
      builder: (context, value, child) {
        return Material(
          color: value,
          child: SizedBox(
            height: 75,
            child: Row(
              children: [
                Expanded(flex: 2, child: currentSongTile(context)),

                if (isMobile) ...[
                  Expanded(flex: 2, child: bottomSeekBar()),
                  Expanded(
                    flex: 2,
                    child: Row(
                      mainAxisAlignment: .end,
                      children: [...playControls(), SizedBox(width: 10)],
                    ),
                  ),
                ] else ...[
                  Expanded(
                    flex: 3,
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: .center,
                          children: playControls(),
                        ),
                        Transform.translate(
                          offset: Offset(0, -6),
                          child: bottomSeekBar(),
                        ),
                      ],
                    ),
                  ),
                  Expanded(flex: 2, child: otherControls(context)),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget currentSongTile(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: currentSongNotifier,
      builder: (_, currentSong, _) {
        return Theme(
          data: Theme.of(context).copyWith(
            highlightColor: Colors.transparent,
            splashColor: Colors.transparent,
            hoverColor: Colors.transparent,
          ),
          child: Material(
            color: Colors.transparent,
            shape: SmoothRectangleBorder(
              smoothness: 1,
              borderRadius: .all(.circular(10)),
            ),
            clipBehavior: .antiAlias,
            child: ListenableBuilder(
              listenable: Listenable.merge([currentSong?.updateNotifier]),
              builder: (context, _) {
                return ListTile(
                  leading: Hero(
                    tag: 'cover',
                    child: CoverArtWidget(
                      size: 50,
                      borderRadius: 5,
                      picture: currentSong?.picture,
                      useResize: false,
                    ),
                  ),
                  title: Text(
                    getTitle(currentSong),
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: currentSong != null
                      ? Text(
                          "${getArtist(currentSong)} - ${getAlbum(currentSong)}",
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13),
                        )
                      : null,
                  onTap: () {
                    if (playQueue.isEmpty) {
                      return;
                    }
                    Navigator.of(context, rootNavigator: true).push(
                      DynamicLyricsPageRoute(
                        pageBuilder: (_, _, _) => LyricsPageLayer(),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget bottomSeekBar() {
    return SizedBox(
      width: isMobile ? 300 : 400,
      child: ValueListenableBuilder(
        valueListenable: currentSongNotifier,
        builder: (_, _, _) {
          return SeekBar(widgetHeight: 20, seekBarHeight: 10);
        },
      ),
    );
  }

  List<Widget> playControls() {
    return [
      playModeButton(25),

      skip2PreviousButton(25),

      playOrPauseButton(35),

      skip2NextButton(25),

      showPlayQueueButton(25),
    ];
  }

  Widget otherControls(BuildContext context) {
    return Row(
      children: [
        Spacer(),
        ListenableBuilder(
          listenable: Listenable.merge([
            jamBridge.badgeNotifier,
            iconColor.valueNotifier,
          ]),
          builder: (context, _) {
            final badge = jamBridge.badgeNotifier.value;
            final active = badge.active;
            final count = badge.count;
            return IconButton(
              tooltip: active
                  ? 'Jam active ($count online)'
                  : 'Start / Join Jam',
              onPressed: () => showJamSessionPanel(context),
              icon: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    Icons.group_rounded,
                    size: 24,
                    color: active ? Colors.greenAccent : iconColor.value,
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
        ),
        IconButton(
          onPressed: () {
            showCenterMessage('Desktop lyrics has been removed');
          },
          icon: const ImageIcon(desktopLyricsImage, size: 25),
        ),
        ValueListenableBuilder(
          valueListenable: iconColor.valueNotifier,
          builder: (context, value, child) {
            return Speaker(color: value);
          },
        ),
        Center(
          child: SizedBox(
            height: 20,
            width: 120,
            child: ValueListenableBuilder(
              valueListenable: volumeBarColor.valueNotifier,
              builder: (context, value, child) {
                return VolumeBar(activeColor: value);
              },
            ),
          ),
        ),
        SizedBox(width: 30),
      ],
    );
  }
}
