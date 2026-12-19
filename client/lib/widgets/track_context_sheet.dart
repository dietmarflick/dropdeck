import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/background_sync_service.dart';
import '../core/controller.dart';
import '../core/models.dart';
import 'cover_art.dart';
import 'delete_scope_dialog.dart';
import 'edit_metadata_dialog.dart';

/// Prompts the user to pick a remote playlist and appends either [localTrack]
/// (syncing it first) or [remoteTrack] to that playlist.
Future<void> showAddToPlaylistDialog(
  BuildContext context,
  DropDeckController controller, {
  LocalTrack? localTrack,
  Track? remoteTrack,
}) async {
  assert(localTrack != null || remoteTrack != null);
  if (!controller.connected) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Connect to a DropDeck server in Settings first.')),
      );
    }
    return;
  }

  final title = localTrack?.title ?? remoteTrack!.title;
  try {
    String sha256;
    if (remoteTrack != null) {
      sha256 = remoteTrack.sha256;
    } else {
      if (!BackgroundSyncService.isSyncable(localTrack!)) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Format ${localTrack.ext} is not supported for remote playlists.',
              ),
            ),
          );
        }
        return;
      }
      final synced = await controller.backgroundSync.ensureSynced(localTrack);
      sha256 = synced.sha256;
    }

    final playlists = await controller.api.listPlaylists();
    if (!context.mounted) return;
    if (playlists.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Create a playlist in the Playlists tab first.')),
      );
      return;
    }

    final chosen = await showDialog<PlaylistSummary>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Add to Playlist'),
        children: playlists
            .map((pl) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, pl),
                  child: Text('${pl.name} (${pl.trackCount})'),
                ))
            .toList(),
      ),
    );
    if (chosen == null) return;

    final detail = await controller.api.getPlaylist(chosen.id);
    final nextIds = [...detail.trackSha256s, sha256];
    await controller.api.updatePlaylist(chosen.id, trackSha256s: nextIds);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Added "$title" to ${chosen.name}')),
      );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add to playlist: $e')),
      );
    }
  }
}

/// Opens a unified Material 3 bottom sheet for track actions and metadata
/// across Local, Remote, Album, and Playlist track lists.
Future<void> showTrackContextSheet(
  BuildContext context, {
  required DropDeckController controller,
  LocalTrack? localTrack,
  Track? remoteTrack,
  required VoidCallback onPlay,
  Future<void> Function()? onPlayNext,
  Future<void> Function()? onAddToQueue,
  Future<void> Function()? onAddToPlaylist,
  Future<void> Function()? onRemoveFromPlaylist,
}) async {
  assert(localTrack != null || remoteTrack != null);
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => _TrackContextSheetContent(
      controller: controller,
      localTrack: localTrack,
      remoteTrack: remoteTrack,
      onPlay: onPlay,
      onPlayNext: onPlayNext,
      onAddToQueue: onAddToQueue,
      onAddToPlaylist: onAddToPlaylist,
      onRemoveFromPlaylist: onRemoveFromPlaylist,
    ),
  );
}

class _TrackContextSheetContent extends StatefulWidget {
  final DropDeckController controller;
  final LocalTrack? localTrack;
  final Track? remoteTrack;
  final VoidCallback onPlay;
  final Future<void> Function()? onPlayNext;
  final Future<void> Function()? onAddToQueue;
  final Future<void> Function()? onAddToPlaylist;
  final Future<void> Function()? onRemoveFromPlaylist;

  const _TrackContextSheetContent({
    required this.controller,
    required this.localTrack,
    required this.remoteTrack,
    required this.onPlay,
    this.onPlayNext,
    this.onAddToQueue,
    this.onAddToPlaylist,
    this.onRemoveFromPlaylist,
  });

  @override
  State<_TrackContextSheetContent> createState() => _TrackContextSheetContentState();
}

class _TrackContextSheetContentState extends State<_TrackContextSheetContent> {
  bool _showInfo = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final lt = widget.localTrack;
    final rt = widget.remoteTrack;
    final starTrack = rt ?? lt!.toTrack();

    final title = (lt != null && lt.hasMetadata)
        ? lt.title
        : (rt?.title ?? lt!.title);
    final artist = (lt != null && lt.hasMetadata)
        ? lt.artist
        : (rt?.artist ?? lt!.artist);
    final album = (lt != null && lt.hasMetadata)
        ? lt.album
        : (rt?.album ?? lt!.album);
    final albumArtist = (lt != null && lt.albumArtist.isNotEmpty)
        ? lt.albumArtist
        : (rt?.albumArtist ?? '');
    final trackNumber = (lt != null && lt.trackNumber > 0)
        ? lt.trackNumber
        : (rt?.trackNumber ?? 0);
    final durationMs = (rt != null && rt.durationMs > 0)
        ? rt.durationMs
        : (lt?.durationMs ?? 0);
    final fileSize = lt?.fileSize ?? rt!.fileSize;
    final ext = (lt?.ext ?? rt!.ext).replaceFirst('.', '').toUpperCase();

    final captionParts = <String>[
      if (ext.isNotEmpty) ext,
      if (durationMs > 0) formatDurationMs(durationMs),
      if (fileSize > 0) formatFileSize(fileSize),
      if (rt != null && rt.uploadedBy.isNotEmpty) 'by ${rt.uploadedBy}',
    ];

    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final isStarred = !starTrack.isCdTrack && c.isTrackStarred(starTrack);
        final maxHeight = MediaQuery.of(context).size.height * 0.85;

        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
                  child: Row(
                    children: [
                      if (lt != null)
                        CoverArtWidget.local(
                          filePath: lt.filePath,
                          api: c.connected ? c.api : null,
                          remoteSha256: rt?.sha256,
                          size: 52,
                          borderRadius: 10,
                        )
                      else
                        CoverArtWidget.remote(
                          api: c.api,
                          sha256: rt!.sha256,
                          size: 52,
                          borderRadius: 10,
                        ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$artist • $album',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: Colors.white70),
                            ),
                            if (captionParts.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                captionParts.join(' • '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(color: Colors.white54),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.play_arrow_rounded),
                  title: const Text('Play'),
                  onTap: () {
                    Navigator.pop(context);
                    widget.onPlay();
                  },
                ),
                if (widget.onPlayNext != null)
                  ListTile(
                    leading: const Icon(Icons.queue_play_next_rounded),
                    title: const Text('Play Next'),
                    onTap: () async {
                      Navigator.pop(context);
                      await widget.onPlayNext!();
                    },
                  ),
                if (widget.onAddToQueue != null)
                  ListTile(
                    leading: const Icon(Icons.add_to_queue_rounded),
                    title: const Text('Add to Queue'),
                    onTap: () async {
                      Navigator.pop(context);
                      await widget.onAddToQueue!();
                    },
                  ),
                if (!starTrack.isCdTrack)
                  ListTile(
                    leading: Icon(
                      isStarred ? Icons.star : Icons.star_border,
                      color: isStarred ? Colors.amber : null,
                    ),
                    title: Text(isStarred ? 'Unstar' : 'Star'),
                    onTap: () => c.toggleTrackStar(starTrack),
                  ),
                if (!starTrack.isCdTrack && !starTrack.isRadioTrack)
                  ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: const Text('Edit info…'),
                    onTap: () {
                      final hostContext = Navigator.of(context).context;
                      final libTrack = LibraryTrack(localTrack: lt, remoteTrack: rt);
                      Navigator.pop(context);
                      if (hostContext.mounted) {
                        showEditTrackMetadataDialog(hostContext, c, libTrack);
                      }
                    },
                  ),
                if (!starTrack.isCdTrack && !starTrack.isRadioTrack)
                  Builder(
                    builder: (ctx) {
                      final libTrack = LibraryTrack(localTrack: lt, remoteTrack: rt);
                      final rule = c.hiddenRuleForTrack(libTrack);
                      if (rule == null) {
                        return ListTile(
                          leading: const Icon(Icons.visibility_off_outlined),
                          title: const Text('Hide'),
                          onTap: () async {
                            final hostContext = Navigator.of(context).context;
                            Navigator.pop(context);
                            final created = await c.hideTrack(libTrack);
                            if (hostContext.mounted) {
                              ScaffoldMessenger.of(hostContext).showSnackBar(
                                SnackBar(
                                  content: Text('Hid "$title"'),
                                  action: SnackBarAction(
                                    label: 'Undo',
                                    onPressed: () => c.unhideItem(created),
                                  ),
                                ),
                              );
                            }
                          },
                        );
                      }
                      final isIndirect = rule.kind != HiddenItemKind.track;
                      final actionLabel = switch (rule.kind) {
                        HiddenItemKind.album => 'Unhide album',
                        HiddenItemKind.artist => 'Unhide artist',
                        HiddenItemKind.track => 'Unhide',
                      };
                      final subLabel = switch (rule.kind) {
                        HiddenItemKind.album => 'Hidden by album rule',
                        HiddenItemKind.artist => 'Hidden by artist rule',
                        HiddenItemKind.track => null,
                      };
                      return ListTile(
                        leading: const Icon(Icons.visibility_outlined),
                        title: Text(actionLabel),
                        subtitle: isIndirect && subLabel != null ? Text(subLabel) : null,
                        onTap: () async {
                          Navigator.pop(context);
                          await c.unhideItem(rule);
                        },
                      );
                    },
                  ),
                if (widget.onAddToPlaylist != null)
                  ListTile(
                    leading: const Icon(Icons.playlist_add_rounded),
                    title: const Text('Add to Playlist'),
                    onTap: () async {
                      Navigator.pop(context);
                      await widget.onAddToPlaylist!();
                    },
                  ),
                if (!kIsWeb &&
                    c.connected &&
                    rt != null &&
                    !rt.isCdTrack &&
                    !rt.isRadioTrack &&
                    lt == null &&
                    !c.isTrackDownloaded(rt.sha256)) ...[
                  if (c.downloadService.itemForSha(rt.sha256)?.isActive == true)
                    ListTile(
                      leading: const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      title: const Text('Downloading…'),
                      trailing: TextButton(
                        onPressed: () => c.downloadService.cancelTrack(rt.sha256),
                        child: const Text('Cancel'),
                      ),
                    )
                  else
                    ListTile(
                      leading: const Icon(Icons.download_rounded),
                      title: const Text('Download to device'),
                      onTap: () async {
                        final hostContext = Navigator.of(context).context;
                        Navigator.pop(context);
                        final res = await c.downloadTracks([rt]);
                        if (hostContext.mounted) {
                          final msg = res.error ??
                              (res.queued > 0
                                  ? 'Downloading "$title"'
                                  : (res.alreadyLocal > 0
                                      ? '"$title" is already on this device'
                                      : 'Could not queue download'));
                          ScaffoldMessenger.of(hostContext).showSnackBar(
                            SnackBar(content: Text(msg)),
                          );
                        }
                      },
                    ),
                ],
                if (widget.onRemoveFromPlaylist != null)
                  ListTile(
                    leading: Icon(
                      Icons.playlist_remove_rounded,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(
                      'Remove from Playlist',
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                    onTap: () async {
                      Navigator.pop(context);
                      await widget.onRemoveFromPlaylist!();
                    },
                  ),
                if (!starTrack.isCdTrack &&
                    (lt != null || (c.connected && rt != null)))
                  ListTile(
                    leading: Icon(
                      Icons.delete_outline_rounded,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(
                      'Delete…',
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                    onTap: () async {
                      final hostContext = Navigator.of(context).context;
                      final libTrack = LibraryTrack(
                        localTrack: lt,
                        remoteTrack: rt,
                      );
                      Navigator.pop(context);
                      await confirmAndDeleteTracks(
                        hostContext,
                        c,
                        title: 'Delete "$title"',
                        tracks: [libTrack],
                      );
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.info_outline_rounded),
                  title: const Text('Track Info'),
                  trailing: Icon(
                    _showInfo ? Icons.expand_less : Icons.expand_more,
                  ),
                  onTap: () => setState(() => _showInfo = !_showInfo),
                ),
                if (_showInfo)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: _buildMetadataRows(
                            context,
                            controller: c,
                            localTrack: lt,
                            remoteTrack: rt,
                            title: title,
                            artist: artist,
                            album: album,
                            albumArtist: albumArtist,
                            trackNumber: trackNumber,
                            durationMs: durationMs,
                            ext: ext,
                            fileSize: fileSize,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildMetadataRows(
    BuildContext context, {
    required DropDeckController controller,
    required LocalTrack? localTrack,
    required Track? remoteTrack,
    required String title,
    required String artist,
    required String album,
    required String albumArtist,
    required int trackNumber,
    required int durationMs,
    required String ext,
    required int fileSize,
  }) {
    final rows = <MapEntry<String, String>>[
      MapEntry('Title', title),
      MapEntry('Artist', artist),
      MapEntry('Album', album),
      if (albumArtist.isNotEmpty) MapEntry('Album Artist', albumArtist),
      if (trackNumber > 0) MapEntry('Track #', '$trackNumber'),
      if (durationMs > 0) MapEntry('Duration', formatDurationMs(durationMs)),
      if (ext.isNotEmpty) MapEntry('Format', ext),
      if (fileSize > 0) MapEntry('File Size', formatFileSize(fileSize)),
    ];

    if (localTrack != null) {
      rows.add(MapEntry('Filename', localTrack.filename));
      rows.add(MapEntry('Folder', p.dirname(localTrack.filePath)));
      if (controller.connected) {
        final syncItem = controller.backgroundSync.itemForPath(localTrack.filePath);
        if (syncItem != null) {
          rows.add(MapEntry('Sync Status', _syncStatusLabel(syncItem.status)));
        } else if (remoteTrack != null) {
          rows.add(const MapEntry('Sync Status', 'Synced'));
        }
      }
    }
    if (remoteTrack != null) {
      if (localTrack == null && remoteTrack.originalFilename.isNotEmpty) {
        rows.add(MapEntry('Filename', remoteTrack.originalFilename));
      }
      if (remoteTrack.uploadedBy.isNotEmpty) {
        rows.add(MapEntry('Uploaded by', remoteTrack.uploadedBy));
      }
      if (remoteTrack.uploaders.length > 1) {
        rows.add(MapEntry('Uploaders', remoteTrack.uploaders.join(', ')));
      }
      if (remoteTrack.comment.isNotEmpty) {
        rows.add(MapEntry('Comment', remoteTrack.comment));
      }
      if (!remoteTrack.isCdTrack && remoteTrack.sha256.isNotEmpty) {
        final shortSha = remoteTrack.sha256.length > 12
            ? remoteTrack.sha256.substring(0, 12)
            : remoteTrack.sha256;
        rows.add(MapEntry('SHA-256', '$shortSha…'));
      }
    }

    final labelStyle =
        Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54);
    final valueStyle = Theme.of(context).textTheme.bodySmall;

    return [
      for (var i = 0; i < rows.length; i++)
        Padding(
          padding: EdgeInsets.only(bottom: i == rows.length - 1 ? 0 : 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 96,
                child: Text(rows[i].key, style: labelStyle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(rows[i].value, style: valueStyle),
              ),
            ],
          ),
        ),
    ];
  }

  static String _syncStatusLabel(SyncStatus status) {
    switch (status) {
      case SyncStatus.synced:
        return 'Synced';
      case SyncStatus.hashing:
        return 'Hashing';
      case SyncStatus.checking:
        return 'Checking';
      case SyncStatus.uploading:
        return 'Uploading';
      case SyncStatus.error:
        return 'Error';
      case SyncStatus.pending:
        return 'Pending';
    }
  }
}
