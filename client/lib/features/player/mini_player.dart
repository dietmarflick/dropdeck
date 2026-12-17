import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/remote_volume_sheet.dart';
import 'now_playing_screen.dart';

class MiniPlayerBar extends StatelessWidget {
  final DropDeckController controller;

  const MiniPlayerBar({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final st = controller.playerState;
    final track = st.currentTrack;
    if (track == null && st.queue.isEmpty) {
      return const SizedBox.shrink();
    }

    final isRadio = !controller.isLocalActive && (track?.isRadioTrack == true);
    final progress = isRadio
        ? 1.0
        : (st.durationMs > 0 ? (st.positionMs / st.durationMs).clamp(0.0, 1.0) : 0.0);
    final heroTag = 'now-playing-cover-${ModalRoute.of(context)?.hashCode ?? 0}';
    const compactBtnPadding = EdgeInsets.all(6);
    const compactBtnConstraints = BoxConstraints(minWidth: 36, minHeight: 40);

    return Material(
      color: const Color(0xFF1C1E2B),
      child: InkWell(
        onTap: () {
          Navigator.of(context).push(
            NowPlayingScreen.route(controller, coverHeroTag: heroTag),
          );
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(value: progress, minHeight: 3),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  if (track != null)
                    SizedBox(
                      width: 48,
                      height: 48,
                      child: Hero(
                        tag: heroTag,
                        child: controller.isLocalActive
                            ? CoverArtWidget.local(
                                filePath: track.sha256,
                                api: controller.connected ? controller.api : null,
                                remoteSha256: controller.connected
                                    ? controller.localShaByPath[track.sha256]
                                    : null,
                                size: 48,
                                borderRadius: 8,
                                expand: true,
                              )
                            : CoverArtWidget.remote(
                                api: controller.api,
                                sha256: track.sha256,
                                size: 48,
                                borderRadius: 8,
                                fallbackIcon: isRadio ? Icons.radio : Icons.music_note,
                                expand: true,
                              ),
                      ),
                    )
                  else
                    SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(
                        controller.isLocalActive ? Icons.smartphone : Icons.speaker,
                        size: 30,
                      ),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track?.title ?? 'Queue Ready',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        Text(
                          track != null
                              ? (isRadio
                                  ? 'Radio • ${track.artist}'
                                  : '${controller.isLocalActive ? 'Local' : (track.isCdTrack ? 'CD' : 'Remote')} • ${track.artist} • ${track.album}')
                              : 'Tap to open player',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (track != null && isRadio)
                    IconButton(
                      tooltip: controller.isRadioStationFavorite(track.radioStationUuid)
                          ? 'Remove from favourite radio'
                          : 'Add to favourite radio',
                      padding: compactBtnPadding,
                      constraints: compactBtnConstraints,
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        controller.isRadioStationFavorite(track.radioStationUuid)
                            ? Icons.favorite
                            : Icons.favorite_border,
                        size: 24,
                        color: controller.isRadioStationFavorite(track.radioStationUuid)
                            ? Colors.pinkAccent
                            : Colors.white70,
                      ),
                      onPressed: () async {
                        try {
                          await controller.togglePlayingRadioFavorite(track);
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('$e')),
                            );
                          }
                        }
                      },
                    )
                  else if (track != null && !track.isCdTrack)
                    IconButton(
                      tooltip: controller.isTrackStarred(track) ? 'Unstar song' : 'Star song',
                      padding: compactBtnPadding,
                      constraints: compactBtnConstraints,
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        controller.isTrackStarred(track) ? Icons.star : Icons.star_border,
                        size: 24,
                        color: controller.isTrackStarred(track) ? Colors.amber : Colors.white70,
                      ),
                      onPressed: () => controller.toggleTrackStar(track),
                    ),
                  IconButton(
                    tooltip: controller.isLocalActive ? 'Local volume' : 'Backend volume',
                    padding: compactBtnPadding,
                    constraints: compactBtnConstraints,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.volume_up, size: 24),
                    onPressed: () => showVolumeControlSheet(context, controller),
                  ),
                  IconButton(
                    padding: compactBtnPadding,
                    constraints: compactBtnConstraints,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.skip_previous, size: 28),
                    onPressed: () => controller.previous(),
                  ),
                  IconButton(
                    padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      st.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled,
                      size: 40,
                    ),
                    onPressed: () => st.isPlaying ? controller.pause() : controller.resume(),
                  ),
                  IconButton(
                    padding: compactBtnPadding,
                    constraints: compactBtnConstraints,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.skip_next, size: 28),
                    onPressed: () => controller.next(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
