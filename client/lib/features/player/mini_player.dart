import 'package:flutter/material.dart';

import '../../core/controller.dart';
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

    final progress = st.durationMs > 0
        ? (st.positionMs / st.durationMs).clamp(0.0, 1.0)
        : 0.0;

    return Material(
      color: const Color(0xFF1C1E2B),
      child: InkWell(
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => NowPlayingScreen(controller: controller)),
          );
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(value: progress, minHeight: 2),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  const Icon(Icons.music_note, size: 28),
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
                          track != null ? '${track.artist} • ${track.album}' : 'Tap to open player',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_previous),
                    onPressed: () => controller.api.previous(),
                  ),
                  IconButton(
                    icon: Icon(st.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled, size: 34),
                    onPressed: () => st.isPlaying ? controller.api.pause() : controller.api.resume(),
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next),
                    onPressed: () => controller.api.next(),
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
