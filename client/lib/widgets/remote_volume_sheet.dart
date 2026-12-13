import 'package:flutter/material.dart';

import '../core/controller.dart';

/// Opens a compact bottom sheet to control volume (local or remote backend).
/// When [forceRemote] is true, it always adjusts the remote backend mixer/volume.
Future<void> showVolumeControlSheet(
  BuildContext context,
  DropDeckController controller, {
  bool forceRemote = false,
}) async {
  double? dragging;
  await showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) => AnimatedBuilder(
        animation: controller,
        builder: (ctx, _) {
          final isRemote = forceRemote || !controller.isLocalActive;
          final currentVol = isRemote
              ? controller.remotePlayerState.volume
              : controller.localPlayer.state.volume;
          final vol = (dragging ?? currentVol).clamp(0.0, 1.0);
          final pct = (vol * 100).round();

          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(isRemote ? Icons.speaker : Icons.smartphone),
                    const SizedBox(width: 10),
                    Text(
                      isRemote ? 'Backend Volume' : 'Local Volume',
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                    const Spacer(),
                    Text('$pct%', style: Theme.of(ctx).textTheme.titleSmall),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    IconButton(
                      tooltip: vol <= 0.01 ? 'Unmute' : 'Mute',
                      icon: Icon(vol <= 0.01 ? Icons.volume_off : Icons.volume_down),
                      onPressed: () {
                        final target = vol <= 0.01 ? 0.5 : 0.0;
                        if (isRemote) {
                          controller.setRemoteVolume(target);
                        } else {
                          controller.setVolume(target);
                        }
                      },
                    ),
                    Expanded(
                      child: Slider(
                        value: vol,
                        onChanged: (v) => setSheetState(() => dragging = v),
                        onChangeEnd: (v) {
                          setSheetState(() => dragging = null);
                          if (isRemote) {
                            controller.setRemoteVolume(v);
                          } else {
                            controller.setVolume(v);
                          }
                        },
                      ),
                    ),
                    const Icon(Icons.volume_up),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}
