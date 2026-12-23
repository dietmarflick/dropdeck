import 'package:flutter/material.dart';

import '../core/models.dart';

enum TransferPlaybackChoice {
  cancel,
  switchOnly,
  playOnBoth,
  transferAndResume,
}

Future<TransferPlaybackChoice?> showTransferPlaybackDialog(
  BuildContext context, {
  required String targetName,
  required PlayerState currentState,
}) {
  return showDialog<TransferPlaybackChoice>(
    context: context,
    builder: (ctx) => _TransferPlaybackDialog(
      targetName: targetName,
      currentState: currentState,
    ),
  );
}

class _TransferPlaybackDialog extends StatelessWidget {
  final String targetName;
  final PlayerState currentState;

  const _TransferPlaybackDialog({
    required this.targetName,
    required this.currentState,
  });

  String _fmtMs(int ms) {
    final totalSec = (ms / 1000).floor().clamp(0, 86400 * 10);
    final m = totalSec ~/ 60;
    final s = totalSec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final track = currentState.currentTrack;
    final statusLabel = currentState.isPlaying ? 'Playing' : 'Paused';
    final posLabel = currentState.durationMs > 0
        ? '${_fmtMs(currentState.positionMs)} / ${_fmtMs(currentState.durationMs)}'
        : _fmtMs(currentState.positionMs);

    return AlertDialog(
      title: Text('Transfer playback to $targetName?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (track != null) ...[
            Text(
              track.title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 2),
            Text(
              '${track.artist} • $statusLabel at $posLabel',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Colors.white70,
                  ),
            ),
            const SizedBox(height: 12),
          ],
          const Text(
            'Continue listening at the same playback position on the new server, or play on both servers together.',
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, TransferPlaybackChoice.cancel),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.pop(context, TransferPlaybackChoice.switchOnly),
          child: const Text('Switch Only'),
        ),
        OutlinedButton(
          onPressed: () =>
              Navigator.pop(context, TransferPlaybackChoice.playOnBoth),
          child: const Text('Play on Both'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(context, TransferPlaybackChoice.transferAndResume),
          child: const Text('Transfer & Resume'),
        ),
      ],
    );
  }
}
