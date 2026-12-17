import 'package:flutter/material.dart';

import '../core/controller.dart';
import '../core/models.dart';

/// Prompts the user to confirm deletion and, when both local and server copies
/// exist, choose between [DeleteScope.remote], [DeleteScope.local], or [DeleteScope.both].
Future<DeleteScope?> showDeleteTracksDialog(
  BuildContext context, {
  required String title,
  required List<LibraryTrack> tracks,
  required bool connected,
}) async {
  final localCount = tracks.where((t) => t.localTrack != null).length;
  final remoteCount =
      connected ? tracks.where((t) => t.remoteTrack != null).length : 0;

  if (localCount == 0 && remoteCount == 0) return null;

  if (localCount > 0 && remoteCount > 0) {
    var selected = DeleteScope.remote;
    return showDialog<DeleteScope>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) {
          final errColor = Theme.of(ctx).colorScheme.error;
          return AlertDialog(
            title: Text(title),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Choose where to delete from:'),
                const SizedBox(height: 8),
                RadioListTile<DeleteScope>(
                  contentPadding: EdgeInsets.zero,
                  value: DeleteScope.remote,
                  groupValue: selected,
                  title: const Text('Server only'),
                  subtitle: Text(
                    'Remove $remoteCount ${remoteCount == 1 ? 'track' : 'tracks'} from server',
                  ),
                  onChanged: (v) {
                    if (v != null) setState(() => selected = v);
                  },
                ),
                RadioListTile<DeleteScope>(
                  contentPadding: EdgeInsets.zero,
                  value: DeleteScope.local,
                  groupValue: selected,
                  title: const Text('Local device only'),
                  subtitle: Text(
                    'Delete $localCount ${localCount == 1 ? 'file' : 'files'} from this device',
                  ),
                  onChanged: (v) {
                    if (v != null) setState(() => selected = v);
                  },
                ),
                RadioListTile<DeleteScope>(
                  contentPadding: EdgeInsets.zero,
                  value: DeleteScope.both,
                  groupValue: selected,
                  title: const Text('Both (device & server)'),
                  subtitle: const Text('Permanently delete local and server copies'),
                  onChanged: (v) {
                    if (v != null) setState(() => selected = v);
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: errColor),
                onPressed: () => Navigator.pop(ctx, selected),
                child: const Text('Delete'),
              ),
            ],
          );
        },
      ),
    );
  }

  final isLocalOnly = localCount > 0;
  final count = isLocalOnly ? localCount : remoteCount;
  final noun = isLocalOnly
      ? (count == 1 ? 'local file' : 'local files')
      : (count == 1 ? 'track' : 'tracks');
  final message = isLocalOnly
      ? 'Permanently delete $count $noun from this device? This cannot be undone.'
      : 'Delete $count $noun from the server? Local files on this device will not be deleted.';

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(ctx).colorScheme.error,
          ),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );

  if (confirmed != true) return null;
  return isLocalOnly ? DeleteScope.local : DeleteScope.remote;
}

/// Prompts for delete scope, executes the deletion, and displays a feedback SnackBar.
/// Returns true if deletion was confirmed and executed.
Future<bool> confirmAndDeleteTracks(
  BuildContext context,
  DropDeckController controller, {
  required String title,
  required List<LibraryTrack> tracks,
  LibraryAlbumSummary? album,
}) async {
  final scope = await showDeleteTracksDialog(
    context,
    title: title,
    tracks: tracks,
    connected: controller.connected,
  );
  if (scope == null) return false;

  try {
    int remoteDeleted = 0;
    int localDeleted = 0;
    List<String> failedLocalPaths = const [];
    String? localFailureReason;

    if (album != null &&
        (scope == DeleteScope.remote || scope == DeleteScope.both)) {
      remoteDeleted = await controller.deleteRemoteAlbum(album);
      if (scope == DeleteScope.both) {
        final locals =
            tracks.map((t) => t.localTrack).whereType<LocalTrack>().toList();
        if (locals.isNotEmpty) {
          final res = await controller.deleteLocalTracks(locals);
          localDeleted = res.deleted;
          failedLocalPaths = res.failedPaths;
          localFailureReason = res.failureReason;
        }
      }
    } else {
      final res = await controller.deleteLibraryTracks(tracks, scope);
      localDeleted = res.localDeleted;
      remoteDeleted = res.remoteDeleted;
      failedLocalPaths = res.failedLocalPaths;
      localFailureReason = res.localFailureReason;
    }

    if (context.mounted) {
      final parts = <String>[
        if (remoteDeleted > 0) '$remoteDeleted from server',
        if (localDeleted > 0) '$localDeleted from device',
      ];
      final summary = parts.isEmpty
          ? 'No tracks deleted'
          : 'Deleted ${parts.join(' and ')}';
      final suffix = failedLocalPaths.isNotEmpty
          ? (localFailureReason != null && localFailureReason.isNotEmpty
              ? ': $localFailureReason'
              : ' (${failedLocalPaths.length} local file(s) could not be deleted)')
          : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$summary$suffix')),
      );
    }
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Delete failed: $e')),
      );
    }
    return false;
  }
}
