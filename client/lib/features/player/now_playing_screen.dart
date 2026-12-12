import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/models.dart';

class NowPlayingScreen extends StatelessWidget {
  final DropDeckController controller;

  const NowPlayingScreen({super.key, required this.controller});

  String _nextRepeat(String current) {
    switch (current) {
      case 'off':
        return 'all';
      case 'all':
        return 'one';
      default:
        return 'off';
    }
  }

  IconData _repeatIcon(String mode) {
    if (mode == 'one') return Icons.repeat_one;
    return Icons.repeat;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final st = controller.playerState;
        final track = st.currentTrack;
        final maxMs = st.durationMs > 0 ? st.durationMs.toDouble() : 1.0;
        final posMs = st.positionMs.toDouble().clamp(0.0, maxMs);

        return Scaffold(
          appBar: AppBar(
            title: const Text('Now Playing'),
            actions: [
              IconButton(
                icon: const Icon(Icons.queue_music),
                onPressed: () => _showQueueSheet(context, st),
              ),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                const Spacer(),
                Container(
                  width: 220,
                  height: 220,
                  decoration: BoxDecoration(
                    color: const Color(0xFF1F2233),
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: const Icon(Icons.album, size: 110),
                ),
                const SizedBox(height: 28),
                Text(
                  track?.title ?? 'Nothing Playing',
                  style: Theme.of(context).textTheme.headlineSmall,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(
                  track != null ? '${track.artist} • ${track.album}' : '',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
                if (track != null && track.uploadedBy.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'by ${track.uploadedBy}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54),
                  ),
                ],
                const SizedBox(height: 24),
                Slider(
                  value: posMs,
                  min: 0,
                  max: maxMs,
                  onChanged: (v) => controller.api.seek(v.toInt()),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(formatDurationMs(st.positionMs), style: Theme.of(context).textTheme.bodySmall),
                      Text(formatDurationMs(st.durationMs), style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton(
                      icon: Icon(
                        Icons.shuffle,
                        color: st.shuffle ? Theme.of(context).colorScheme.primary : Colors.white54,
                      ),
                      onPressed: () => controller.api.setMode(shuffle: !st.shuffle),
                    ),
                    IconButton(
                      iconSize: 36,
                      icon: const Icon(Icons.skip_previous),
                      onPressed: () => controller.api.previous(),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        shape: const CircleBorder(),
                        padding: const EdgeInsets.all(18),
                      ),
                      onPressed: () => st.isPlaying ? controller.api.pause() : controller.api.resume(),
                      child: Icon(st.isPlaying ? Icons.pause : Icons.play_arrow, size: 36),
                    ),
                    IconButton(
                      iconSize: 36,
                      icon: const Icon(Icons.skip_next),
                      onPressed: () => controller.api.next(),
                    ),
                    IconButton(
                      icon: Icon(
                        _repeatIcon(st.repeat),
                        color: st.repeat != 'off' ? Theme.of(context).colorScheme.primary : Colors.white54,
                      ),
                      onPressed: () => controller.api.setMode(repeat: _nextRepeat(st.repeat)),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    const Icon(Icons.volume_down),
                    Expanded(
                      child: Slider(
                        value: st.volume.clamp(0.0, 1.0),
                        onChanged: (v) => controller.api.setVolume(v),
                      ),
                    ),
                    const Icon(Icons.volume_up),
                  ],
                ),
                const Spacer(),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showQueueSheet(BuildContext context, PlayerState st) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Text('Playback Queue (${st.queue.length})', style: Theme.of(ctx).textTheme.titleMedium),
                const Spacer(),
                TextButton(
                  onPressed: () {
                    controller.api.queueAction('clear');
                    Navigator.pop(ctx);
                  },
                  child: const Text('Clear'),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: st.queue.isEmpty
                ? const Center(child: Text('Queue is empty'))
                : ListView.builder(
                    itemCount: st.queue.length,
                    itemBuilder: (_, idx) {
                      final t = st.queue[idx];
                      final isCurrent = idx == st.queueIndex;
                      return ListTile(
                        leading: Icon(isCurrent ? Icons.equalizer : Icons.music_note),
                        title: Text(
                          t.title,
                          style: isCurrent ? TextStyle(color: Theme.of(ctx).colorScheme.primary) : null,
                        ),
                        subtitle: Text('${t.artist} • ${t.album}'),
                        trailing: IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => controller.api.queueAction('remove', index: idx),
                        ),
                        onTap: () => controller.api.playTrack(t.sha256),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
