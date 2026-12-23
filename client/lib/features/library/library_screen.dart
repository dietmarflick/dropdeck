import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/background_sync_service.dart';
import '../../core/controller.dart';
import '../../core/local_library_service.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/delete_scope_dialog.dart';
import '../../widgets/edit_metadata_dialog.dart';
import '../../widgets/local_folders_dialog.dart';
import '../../widgets/track_context_sheet.dart';

class LibraryScreen extends StatefulWidget {
  final DropDeckController controller;

  const LibraryScreen({super.key, required this.controller});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final TextEditingController _searchCtrl = TextEditingController();
  LibraryFilter _filter = LibraryFilter.off;
  bool _showHidden = false;
  bool _selectionMode = false;
  bool _uploading = false;
  final Set<String> _selectedIds = {};

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshLibrary() async {
    final c = widget.controller;
    await Future.wait([
      c.scanLocalLibrary(),
      if (c.connected) c.refreshRemoteLibrary(),
    ]);
  }

  Future<void> _playTrack(
    LibraryTrack track, {
    List<LibraryTrack>? contextQueue,
  }) async {
    final c = widget.controller;
    final needsSync = c.connected &&
        track.remoteTrack == null &&
        track.localTrack != null &&
        c.backgroundSync.remoteTrackForPath(track.localTrack!.filePath) == null &&
        c.localShaByPath[track.localTrack!.filePath] == null;

    if (needsSync && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Syncing "${track.title}" to server...'),
          duration: const Duration(seconds: 2),
        ),
      );
    }

    try {
      await c.playLibraryTrack(track, contextQueue: contextQueue);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Playback failed: $e')),
        );
      }
    }
  }

  Future<void> _queueTrack(
    LibraryTrack track, {
    required bool playNext,
  }) async {
    try {
      await widget.controller.queueLibraryTrack(track, playNext: playNext);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              playNext
                  ? 'Queued "${track.title}" next'
                  : 'Added "${track.title}" to queue',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Queue failed: $e')),
        );
      }
    }
  }

  Future<void> _openTrackMenu(
    LibraryTrack track, {
    required List<LibraryTrack> contextQueue,
  }) async {
    final c = widget.controller;
    final canAddToPlaylist = c.connected &&
        (track.remoteTrack != null ||
            (track.localTrack != null &&
                BackgroundSyncService.isSyncable(track.localTrack!)));

    await showTrackContextSheet(
      context,
      controller: c,
      localTrack: track.localTrack,
      remoteTrack: track.remoteTrack,
      onPlay: () => _playTrack(track, contextQueue: contextQueue),
      onPlayNext: () => _queueTrack(track, playNext: true),
      onAddToQueue: () => _queueTrack(track, playNext: false),
      onAddToPlaylist: canAddToPlaylist
          ? () => showAddToPlaylistDialog(
                context,
                c,
                localTrack: track.localTrack,
                remoteTrack: track.remoteTrack,
              )
          : null,
    );
  }

  void _enterSelectionMode([LibraryTrack? initial]) {
    setState(() {
      _selectionMode = true;
      if (initial != null) {
        _selectedIds.add(initial.id);
      }
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _toggleSelected(LibraryTrack track) {
    setState(() {
      if (!_selectedIds.remove(track.id)) {
        _selectedIds.add(track.id);
      }
    });
  }

  void _toggleAlbumSelected(LibraryAlbumSummary album) {
    final ids = album.tracks.map((t) => t.id).toList();
    final allSelected = ids.isNotEmpty && ids.every(_selectedIds.contains);
    setState(() {
      if (allSelected) {
        _selectedIds.removeAll(ids);
      } else {
        _selectedIds.addAll(ids);
      }
    });
  }

  void _toggleSelectAll(List<LibraryTrack> visibleTracks) {
    final visibleIds = visibleTracks.map((t) => t.id).toList();
    final allSelected =
        visibleIds.isNotEmpty && visibleIds.every(_selectedIds.contains);
    setState(() {
      if (allSelected) {
        _selectedIds.removeAll(visibleIds);
      } else {
        _selectedIds.addAll(visibleIds);
      }
    });
  }

  bool _hasSyncableTracks(List<LibraryTrack> tracks) {
    final c = widget.controller;
    if (!c.connected) return false;
    return tracks.any(
      (t) =>
          t.localTrack != null &&
          t.remoteTrack == null &&
          BackgroundSyncService.isSyncable(t.localTrack!) &&
          c.backgroundSync.remoteTrackForPath(t.localTrack!.filePath) == null,
    );
  }

  bool _hasDeletableTracks(List<LibraryTrack> tracks) {
    final c = widget.controller;
    return tracks.any(
      (t) => t.localTrack != null || (c.connected && t.remoteTrack != null),
    );
  }

  Future<void> _pickAndUploadFiles() async {
    final c = widget.controller;
    if (!c.connected || _uploading) return;

    final result = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      allowMultiple: true,
      withData: true,
    );
    if (result == null || result.files.isEmpty || !mounted) return;

    setState(() => _uploading = true);
    var uploaded = 0;
    var claimed = 0;
    var failed = 0;
    String? lastError;

    try {
      for (final file in result.files) {
        final bytes = file.bytes;
        if (bytes == null) {
          failed++;
          lastError ??= 'Could not read ${file.name}';
          continue;
        }
        try {
          final sha = c.api.computeBytesSha256(bytes);
          final check = await c.api.checkTrack(sha, file.name);
          if (check.exists) {
            claimed++;
          } else {
            await c.api.uploadBytes(file.name, bytes);
            uploaded++;
          }
        } catch (e) {
          failed++;
          lastError ??= e.toString();
        }
      }
      await c.refreshRemoteLibrary();
    } finally {
      if (mounted) {
        setState(() => _uploading = false);
      }
    }

    if (!mounted) return;
    final parts = <String>[
      if (uploaded > 0) 'Uploaded $uploaded',
      if (claimed > 0) '$claimed already on server',
      if (failed > 0) '$failed failed',
    ];
    final msg = parts.isNotEmpty
        ? parts.join(' • ')
        : (lastError ?? 'No files uploaded');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  bool _hasDownloadableTracks(List<LibraryTrack> tracks) {
    if (kIsWeb) return false;
    final c = widget.controller;
    if (!c.connected) return false;
    return tracks.any(
      (t) =>
          t.remoteTrack != null &&
          !t.remoteTrack!.isCdTrack &&
          !t.remoteTrack!.isRadioTrack &&
          t.localTrack == null &&
          !c.isTrackDownloaded(t.remoteTrack!.sha256),
    );
  }

  Future<void> _downloadTracks(
    List<LibraryTrack> tracks, {
    bool exitSelectionOnDone = false,
  }) async {
    final remoteTracks = tracks
        .map((t) => t.remoteTrack)
        .whereType<Track>()
        .toList();
    if (exitSelectionOnDone) {
      _exitSelectionMode();
    }
    if (remoteTracks.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No remote tracks to download.')),
        );
      }
      return;
    }

    final res = await widget.controller.downloadTracks(remoteTracks);
    if (!mounted) return;
    final String message;
    if (res.error != null && res.error!.isNotEmpty) {
      message = res.error!;
    } else if (res.queued == 0 && res.alreadyLocal > 0) {
      message = 'All tracks are already on this device.';
    } else if (res.queued == 0) {
      message = 'No tracks queued for download.';
    } else {
      final noun = res.queued == 1 ? 'track' : 'tracks';
      final skipped = res.alreadyLocal > 0
          ? ' (${res.alreadyLocal} already on device)'
          : '';
      message = 'Downloading ${res.queued} $noun$skipped';
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void _syncTracks(
    List<LibraryTrack> tracks, {
    bool exitSelectionOnDone = false,
  }) {
    final count = widget.controller.syncLibraryTracks(tracks);
    if (exitSelectionOnDone) {
      _exitSelectionMode();
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            count > 0
                ? 'Queued $count ${count == 1 ? 'track' : 'tracks'} for sync'
                : 'No unsynced tracks to sync',
          ),
        ),
      );
    }
  }

  Future<void> _batchDeleteTracks(List<LibraryTrack> selected) async {
    if (selected.isEmpty) return;
    final deleted = await confirmAndDeleteTracks(
      context,
      widget.controller,
      title: 'Delete ${selected.length} ${selected.length == 1 ? 'track' : 'tracks'}',
      tracks: selected,
    );
    if (deleted && mounted) {
      _exitSelectionMode();
    }
  }

  Future<void> _batchHideTracks(List<LibraryTrack> selected) async {
    if (selected.isEmpty) return;
    final added = await widget.controller.hideTracksBatch(selected);
    if (mounted) {
      _exitSelectionMode();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Hid ${added.length} ${added.length == 1 ? 'track' : 'tracks'}',
          ),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () async {
              for (final rule in added) {
                await widget.controller.unhideItem(rule);
              }
            },
          ),
        ),
      );
    }
  }

  Future<void> _batchAddToQueue(List<LibraryTrack> selected) async {
    if (selected.isEmpty) return;
    var added = 0;
    for (final track in selected) {
      try {
        await widget.controller.queueLibraryTrack(track, playNext: false);
        added++;
      } catch (_) {}
    }
    if (mounted) {
      _exitSelectionMode();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            added > 0
                ? 'Added $added ${added == 1 ? 'track' : 'tracks'} to queue'
                : 'Could not add selected tracks to queue',
          ),
        ),
      );
    }
  }

  Future<void> _batchAddToPlaylist(List<LibraryTrack> selected) async {
    final c = widget.controller;
    if (!c.connected || selected.isEmpty) return;
    try {
      final playlists = await c.api.listPlaylists();
      if (!mounted) return;
      if (playlists.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Create a playlist in the Playlists tab first.'),
          ),
        );
        return;
      }

      final chosen = await showDialog<PlaylistSummary>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('Add to Playlist'),
          children: playlists
              .map(
                (pl) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, pl),
                  child: Text('${pl.name} (${pl.trackCount})'),
                ),
              )
              .toList(),
        ),
      );
      if (chosen == null || !mounted) return;

      final shas = <String>[];
      for (final t in selected) {
        if (t.remoteTrack != null) {
          shas.add(t.remoteTrack!.sha256);
        } else if (t.localTrack != null &&
            BackgroundSyncService.isSyncable(t.localTrack!)) {
          final synced = await c.backgroundSync.ensureSynced(t.localTrack!);
          shas.add(synced.sha256);
        }
      }
      if (shas.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No syncable tracks selected.')),
          );
        }
        return;
      }

      final detail = await c.api.getPlaylist(chosen.id);
      await c.api.updatePlaylist(
        chosen.id,
        trackSha256s: [...detail.trackSha256s, ...shas],
      );
      if (mounted) {
        _exitSelectionMode();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Added ${shas.length} ${shas.length == 1 ? 'track' : 'tracks'} to ${chosen.name}',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not add to playlist: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final activeFilter = c.connected ? _filter : LibraryFilter.off;
        final mergedTracks = c.buildLibraryTracks(
          filter: activeFilter,
          showHidden: _showHidden,
        );
        final filteredTracks =
            LocalLibraryService.filterLibraryTracks(mergedTracks, _searchCtrl.text);
        final artists = LocalLibraryService.groupLibraryArtists(filteredTracks);
        final albums = LocalLibraryService.groupLibraryAlbums(filteredTracks);
        final selectedTracks = filteredTracks
            .where((t) => _selectedIds.contains(t.id))
            .toList();

        return PopScope(
          canPop: !_selectionMode,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _selectionMode) {
              _exitSelectionMode();
            }
          },
          child: Column(
            children: [
              if (_selectionMode)
                _buildSelectionBar(
                  context,
                  visibleTracks: filteredTracks,
                  selectedTracks: selectedTracks,
                )
              else
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: SearchBar(
                          controller: _searchCtrl,
                          hintText: 'Search title, artist, album...',
                          leading: const Icon(Icons.search),
                          trailing: [
                            if (_searchCtrl.text.isNotEmpty)
                              IconButton(
                                icon: const Icon(Icons.clear),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() {});
                                },
                              ),
                          ],
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 4),
                      if (kIsWeb && c.connected)
                        IconButton(
                          tooltip: 'Upload tracks',
                          icon: _uploading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.upload_file),
                          onPressed: _uploading ? null : _pickAndUploadFiles,
                        ),
                      IconButton(
                        tooltip: 'Select tracks',
                        icon: const Icon(Icons.checklist),
                        onPressed: () => _enterSelectionMode(),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Filter music',
                        icon: Icon(
                          (_filter == LibraryFilter.myMusic || _showHidden)
                              ? Icons.filter_alt
                              : Icons.filter_alt_outlined,
                          color: (_filter == LibraryFilter.myMusic || _showHidden)
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                        onSelected: (val) {
                          setState(() {
                            if (val == 'off') {
                              _filter = LibraryFilter.off;
                            } else if (val == 'myMusic') {
                              _filter = LibraryFilter.myMusic;
                            } else if (val == 'toggleHidden') {
                              _showHidden = !_showHidden;
                            }
                          });
                        },
                        itemBuilder: (_) => [
                          if (c.connected) ...[
                            CheckedPopupMenuItem<String>(
                              value: 'off',
                              checked: _filter == LibraryFilter.off,
                              child: const Text('Off'),
                            ),
                            CheckedPopupMenuItem<String>(
                              value: 'myMusic',
                              checked: _filter == LibraryFilter.myMusic,
                              child: const Text('My music'),
                            ),
                            const PopupMenuDivider(),
                          ],
                          CheckedPopupMenuItem<String>(
                            value: 'toggleHidden',
                            checked: _showHidden,
                            child: const Text('Show hidden'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              _buildSyncBanner(context),
              _buildDownloadBanner(context),
              TabBar(
                controller: _tabCtrl,
                tabs: const [
                  Tab(text: 'Artists'),
                  Tab(text: 'Albums'),
                  Tab(text: 'Tracks'),
                ],
              ),
              if (c.scanningLocal || (c.connected && c.loadingRemoteLibrary))
                const LinearProgressIndicator(),
              Expanded(
                child: c.localPermissionDenied && !c.connected
                    ? _buildPermissionDenied(context)
                    : TabBarView(
                        controller: _tabCtrl,
                        children: [
                          _buildArtistsList(artists, filteredTracks),
                          _buildAlbumsList(albums),
                          _buildTracksList(filteredTracks),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSelectionBar(
    BuildContext context, {
    required List<LibraryTrack> visibleTracks,
    required List<LibraryTrack> selectedTracks,
  }) {
    final c = widget.controller;
    final allSelected = visibleTracks.isNotEmpty &&
        visibleTracks.every((t) => _selectedIds.contains(t.id));
    final syncableCount = selectedTracks
        .where(
          (t) =>
              c.connected &&
              t.localTrack != null &&
              t.remoteTrack == null &&
              BackgroundSyncService.isSyncable(t.localTrack!) &&
              c.backgroundSync.remoteTrackForPath(t.localTrack!.filePath) == null,
        )
        .length;
    final deletableCount = selectedTracks
        .where(
          (t) => t.localTrack != null || (c.connected && t.remoteTrack != null),
        )
        .length;
    final downloadableCount = c.connected
        ? selectedTracks
            .where(
              (t) =>
                  t.remoteTrack != null &&
                  !t.remoteTrack!.isCdTrack &&
                  !t.remoteTrack!.isRadioTrack &&
                  t.localTrack == null &&
                  !c.isTrackDownloaded(t.remoteTrack!.sha256),
            )
            .length
        : 0;

    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(140),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Cancel selection',
            icon: const Icon(Icons.close),
            onPressed: _exitSelectionMode,
          ),
          Expanded(
            child: Text(
              '${selectedTracks.length} selected',
              style: Theme.of(context).textTheme.titleMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            tooltip: allSelected ? 'Deselect all' : 'Select all',
            icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
            onPressed: visibleTracks.isEmpty
                ? null
                : () => _toggleSelectAll(visibleTracks),
          ),
          if (c.connected && !kIsWeb)
            IconButton(
              tooltip: 'Sync selected ($syncableCount)',
              icon: const Icon(Icons.cloud_upload_outlined),
              onPressed: syncableCount == 0
                  ? null
                  : () => _syncTracks(selectedTracks, exitSelectionOnDone: true),
            ),
          if (c.connected && !kIsWeb)
            IconButton(
              tooltip: 'Download selected ($downloadableCount)',
              icon: const Icon(Icons.download_outlined),
              onPressed: downloadableCount == 0
                  ? null
                  : () => _downloadTracks(selectedTracks, exitSelectionOnDone: true),
            ),
          IconButton(
            tooltip: 'Delete selected ($deletableCount)',
            icon: Icon(
              Icons.delete_outline_rounded,
              color: deletableCount > 0
                  ? Theme.of(context).colorScheme.error
                  : null,
            ),
            onPressed: deletableCount == 0
                ? null
                : () => _batchDeleteTracks(selectedTracks),
          ),
          PopupMenuButton<String>(
            tooltip: 'More selection actions',
            enabled: selectedTracks.isNotEmpty,
            onSelected: (action) {
              if (action == 'queue') {
                _batchAddToQueue(selectedTracks);
              } else if (action == 'playlist') {
                _batchAddToPlaylist(selectedTracks);
              } else if (action == 'hide') {
                _batchHideTracks(selectedTracks);
              } else if (action == 'edit') {
                showBatchEditMetadataDialog(context, c, selectedTracks).then((saved) {
                  if (saved && mounted) _exitSelectionMode();
                });
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem<String>(
                value: 'queue',
                child: Text('Add to Queue'),
              ),
              if (c.connected)
                const PopupMenuItem<String>(
                  value: 'playlist',
                  child: Text('Add to Playlist'),
                ),
              const PopupMenuItem<String>(
                value: 'edit',
                child: Text('Edit info…'),
              ),
              const PopupMenuItem<String>(
                value: 'hide',
                child: Text('Hide selected'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSyncBanner(BuildContext context) {
    if (kIsWeb) {
      return const SizedBox.shrink();
    }
    final c = widget.controller;
    if (!c.connected) {
      return const SizedBox.shrink();
    }

    final sync = c.backgroundSync;
    final active = sync.activeItem;
    if (sync.isSyncing && active != null) {
      final statusWord = switch (active.status) {
        SyncStatus.hashing => 'Hashing',
        SyncStatus.checking => 'Checking',
        SyncStatus.uploading => 'Uploading',
        _ => 'Syncing',
      };
      return Container(
        width: double.infinity,
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(115),
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$statusWord: ${active.localTrack.title}',
                    style: Theme.of(context).textTheme.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: active.progress.clamp(0.0, 1.0),
              minHeight: 2,
            ),
          ],
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildDownloadBanner(BuildContext context) {
    if (kIsWeb) {
      return const SizedBox.shrink();
    }
    final c = widget.controller;
    if (!c.connected) {
      return const SizedBox.shrink();
    }

    final dl = c.downloadService;
    final active = dl.activeItem;
    if (!dl.isDownloading || active == null) {
      return const SizedBox.shrink();
    }

    final completed = dl.completedCount;
    final total = completed + dl.pendingCount;
    final countLabel = total > 1 ? ' (${completed + 1}/$total)' : '';

    return Container(
      width: double.infinity,
      color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(115),
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Downloading$countLabel: ${active.track.title}',
                  style: Theme.of(context).textTheme.bodySmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: 'Cancel downloads',
                icon: const Icon(Icons.close, size: 16),
                visualDensity: VisualDensity.compact,
                onPressed: dl.cancelAll,
              ),
            ],
          ),
          LinearProgressIndicator(
            value: active.progress > 0 ? active.progress.clamp(0.0, 1.0) : null,
            minHeight: 2,
          ),
        ],
      ),
    );
  }

  Widget _buildPermissionDenied(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.folder_off, size: 48, color: Colors.white54),
            const SizedBox(height: 12),
            const Text(
              'Audio storage permission is needed to discover local music files.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: widget.controller.scanLocalLibrary,
              icon: const Icon(Icons.refresh),
              label: const Text('Grant Permission & Scan'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRefreshableEmpty(Widget child) {
    return RefreshIndicator(
      onRefresh: _refreshLibrary,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCoverArt(
    LibraryTrack track, {
    IconData fallbackIcon = Icons.music_note,
  }) {
    final c = widget.controller;
    if (track.localTrack != null) {
      return CoverArtWidget.local(
        filePath: track.localTrack!.filePath,
        api: c.connected ? c.api : null,
        remoteSha256: track.remoteTrack?.sha256,
        fallbackIcon: fallbackIcon,
      );
    }
    return CoverArtWidget.remote(
      api: c.api,
      sha256: track.remoteTrack!.sha256,
      fallbackIcon: fallbackIcon,
    );
  }

  Widget? _buildCloudStatusIcon(LibraryTrack track) {
    final c = widget.controller;
    if (!c.connected) return null;

    if (track.localTrack != null) {
      final syncItem = c.backgroundSync.itemForPath(track.localTrack!.filePath);
      if (syncItem != null) {
        switch (syncItem.status) {
          case SyncStatus.hashing:
          case SyncStatus.checking:
          case SyncStatus.uploading:
            return const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            );
          case SyncStatus.error:
            return const Icon(
              Icons.cloud_off,
              size: 16,
              color: Colors.orangeAccent,
            );
          case SyncStatus.synced:
          case SyncStatus.pending:
            break;
        }
      }
    }

    switch (track.presence) {
      case TrackPresence.localAndRemote:
        return const Icon(
          Icons.cloud_done,
          size: 16,
          color: Colors.greenAccent,
        );
      case TrackPresence.remoteOnly:
        final dlItem = track.remoteTrack != null
            ? c.downloadService.itemForSha(track.remoteTrack!.sha256)
            : null;
        if (dlItem != null) {
          switch (dlItem.status) {
            case DownloadStatus.downloading:
              return SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  value: dlItem.progress > 0 ? dlItem.progress.clamp(0.0, 1.0) : null,
                ),
              );
            case DownloadStatus.pending:
              return const Icon(
                Icons.downloading,
                size: 16,
                color: Colors.lightBlueAccent,
              );
            case DownloadStatus.error:
              return const Icon(
                Icons.error_outline,
                size: 16,
                color: Colors.orangeAccent,
              );
            case DownloadStatus.completed:
            case DownloadStatus.cancelled:
              break;
          }
        }
        return const Icon(
          Icons.cloud_outlined,
          size: 16,
          color: Colors.white60,
        );
      case TrackPresence.localOnly:
        return null;
    }
  }

  Widget _buildArtistsList(
    List<ArtistSummary> artists,
    List<LibraryTrack> allTracks,
  ) {
    if (artists.isEmpty) {
      return _buildRefreshableEmpty(const Text('No artists found.'));
    }
    return RefreshIndicator(
      onRefresh: _refreshLibrary,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: artists.length,
        itemBuilder: (context, index) {
          final a = artists[index];
          final artistTracks = allTracks
              .where((t) => t.artist.toLowerCase() == a.artist.toLowerCase())
              .toList();
          LibraryTrack? latestTrack;
          for (final t in artistTracks) {
            if (latestTrack == null) {
              latestTrack = t;
              continue;
            }
            final tAt = t.remoteTrack?.uploadedAt;
            final lAt = latestTrack.remoteTrack?.uploadedAt;
            if (tAt != null && (lAt == null || tAt.isAfter(lAt))) {
              latestTrack = t;
            }
          }
          latestTrack ??= artistTracks.isNotEmpty ? artistTracks.last : null;
          final canSync = _hasSyncableTracks(artistTracks);
          final canDownload = _hasDownloadableTracks(artistTracks);
          final canDelete = _hasDeletableTracks(artistTracks);
          final isHidden = widget.controller.isArtistHidden(a.artist);
          final artistRule = widget.controller.hiddenRuleForArtist(a.artist);

          return Opacity(
            opacity: (_showHidden && isHidden) ? 0.55 : 1.0,
            child: ListTile(
            leading: latestTrack != null
                ? ClipOval(
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: _buildCoverArt(
                        latestTrack,
                        fallbackIcon: Icons.person,
                      ),
                    ),
                  )
                : const CircleAvatar(child: Icon(Icons.person)),
            title: Text(a.artist),
            subtitle: Text('${a.albumCount} albums • ${a.trackCount} tracks'),
            trailing: (!_selectionMode)
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_showHidden && isHidden)
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Icon(Icons.visibility_off_outlined, size: 16),
                        ),
                      PopupMenuButton<String>(
                        tooltip: 'Artist options',
                        onSelected: (action) async {
                          if (action == 'sync') {
                            _syncTracks(artistTracks);
                          } else if (action == 'download') {
                            _downloadTracks(artistTracks);
                          } else if (action == 'hide') {
                            final rule = await widget.controller.hideArtist(a.artist);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Hid artist "${a.artist}"'),
                                  action: SnackBarAction(
                                    label: 'Undo',
                                    onPressed: () => widget.controller.unhideItem(rule),
                                  ),
                                ),
                              );
                            }
                          } else if (action == 'unhide' && artistRule != null) {
                            await widget.controller.unhideItem(artistRule);
                          } else if (action == 'edit') {
                            if (context.mounted) {
                              await showBatchEditMetadataDialog(
                                context,
                                widget.controller,
                                artistTracks,
                                initialArtist: a.artist,
                                checkArtistByDefault: true,
                              );
                            }
                          } else if (action == 'delete') {
                            confirmAndDeleteTracks(
                              context,
                              widget.controller,
                              title: 'Delete all by "${a.artist}"',
                              tracks: artistTracks,
                            );
                          }
                        },
                        itemBuilder: (_) => [
                          if (isHidden && artistRule != null)
                            const PopupMenuItem<String>(
                              value: 'unhide',
                              child: Text('Unhide artist'),
                            )
                          else
                            const PopupMenuItem<String>(
                              value: 'hide',
                              child: Text('Hide artist'),
                            ),
                          const PopupMenuItem<String>(
                            value: 'edit',
                            child: Text('Edit artist name…'),
                          ),
                          if (canSync)
                            const PopupMenuItem<String>(
                              value: 'sync',
                              child: Text('Sync all tracks'),
                            ),
                          if (canDownload)
                            const PopupMenuItem<String>(
                              value: 'download',
                              child: Text('Download all tracks'),
                            ),
                          if (canDelete)
                            PopupMenuItem<String>(
                              value: 'delete',
                              child: Text(
                                'Delete all tracks…',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  )
                : null,
            onTap: () {
              _searchCtrl.text = a.artist;
              _tabCtrl.animateTo(1);
              setState(() {});
            },
            ),
          );
        },
      ),
    );
  }

  Widget _buildAlbumsList(List<LibraryAlbumSummary> albums) {
    if (albums.isEmpty) {
      return _buildRefreshableEmpty(const Text('No albums found.'));
    }
    return RefreshIndicator(
      onRefresh: _refreshLibrary,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: albums.length,
        itemBuilder: (context, index) {
          final al = albums[index];
          final albumIds = al.tracks.map((t) => t.id).toList();
          final selectedInAlbum =
              albumIds.where(_selectedIds.contains).length;
          final bool? albumCheckValue = selectedInAlbum == 0
              ? false
              : (selectedInAlbum == albumIds.length ? true : null);
          final canSync = _hasSyncableTracks(al.tracks);
          final canDownload = _hasDownloadableTracks(al.tracks);
          final canDelete = _hasDeletableTracks(al.tracks);
          final aa = al.tracks.isNotEmpty ? al.tracks.first.albumArtist : '';
          final isAlbumHid = widget.controller.isAlbumHidden(al);
          final albumRule = widget.controller.hiddenRuleForAlbum(al.album, aa);

          return Opacity(
            opacity: (_showHidden && isAlbumHid) ? 0.55 : 1.0,
            child: ExpansionTile(
            leading: _selectionMode
                ? Checkbox(
                    tristate: true,
                    value: albumCheckValue,
                    onChanged: (_) => _toggleAlbumSelected(al),
                  )
                : (al.tracks.isNotEmpty
                    ? _buildCoverArt(al.tracks.first, fallbackIcon: Icons.album)
                    : const CircleAvatar(child: Icon(Icons.album))),
            title: Text(al.album),
            subtitle: Text('${al.artist} • ${al.trackCount} tracks'),
            trailing: (!_selectionMode)
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_showHidden && isAlbumHid)
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Icon(Icons.visibility_off_outlined, size: 16),
                        ),
                      PopupMenuButton<String>(
                        tooltip: 'Album options',
                        onSelected: (action) async {
                          if (action == 'sync') {
                            _syncTracks(al.tracks);
                          } else if (action == 'download') {
                            _downloadTracks(al.tracks);
                          } else if (action == 'hide') {
                            final rule = await widget.controller.hideAlbum(al);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Hid album "${al.album}"'),
                                  action: SnackBarAction(
                                    label: 'Undo',
                                    onPressed: () => widget.controller.unhideItem(rule),
                                  ),
                                ),
                              );
                            }
                          } else if (action == 'unhide' && albumRule != null) {
                            await widget.controller.unhideItem(albumRule);
                          } else if (action == 'edit') {
                            if (context.mounted) {
                              await showBatchEditMetadataDialog(
                                context,
                                widget.controller,
                                al.tracks,
                                initialArtist: al.artist == 'Various Artists' ? '' : al.artist,
                                initialAlbum: al.album,
                                initialAlbumArtist: aa,
                                checkAlbumByDefault: true,
                              );
                            }
                          } else if (action == 'delete') {
                            confirmAndDeleteTracks(
                              context,
                              widget.controller,
                              title: 'Delete "${al.album}"',
                              tracks: al.tracks,
                              album: al,
                            );
                          }
                        },
                        itemBuilder: (_) => [
                          if (isAlbumHid && albumRule != null)
                            const PopupMenuItem<String>(
                              value: 'unhide',
                              child: Text('Unhide album'),
                            )
                          else
                            const PopupMenuItem<String>(
                              value: 'hide',
                              child: Text('Hide album'),
                            ),
                          const PopupMenuItem<String>(
                            value: 'edit',
                            child: Text('Edit album info…'),
                          ),
                          if (canSync)
                            const PopupMenuItem<String>(
                              value: 'sync',
                              child: Text('Sync album to server'),
                            ),
                          if (canDownload)
                            const PopupMenuItem<String>(
                              value: 'download',
                              child: Text('Download album'),
                            ),
                          if (canDelete)
                            PopupMenuItem<String>(
                              value: 'delete',
                              child: Text(
                                'Delete album…',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const Icon(Icons.expand_more),
                    ],
                  )
                : null,
            children: al.tracks.map((t) {
              final statusIcon = _buildCloudStatusIcon(t);
              final isSelected = _selectedIds.contains(t.id);
              return ListTile(
                contentPadding: const EdgeInsets.only(left: 32, right: 8),
                leading: _selectionMode
                    ? Checkbox(
                        value: isSelected,
                        onChanged: (_) => _toggleSelected(t),
                      )
                    : null,
                selected: _selectionMode && isSelected,
                title: Text(
                  t.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  t.hasMetadata ? t.artist : t.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (statusIcon != null) ...[
                      statusIcon,
                      const SizedBox(width: 6),
                    ],
                    if (t.durationMs > 0)
                      Text(
                        formatDurationMs(t.durationMs),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (!_selectionMode)
                      IconButton(
                        tooltip: 'Track options',
                        icon: const Icon(Icons.more_vert),
                        onPressed: () =>
                            _openTrackMenu(t, contextQueue: al.tracks),
                      ),
                  ],
                ),
                onTap: () => _selectionMode
                    ? _toggleSelected(t)
                    : _playTrack(t, contextQueue: al.tracks),
                onLongPress: _selectionMode
                    ? null
                    : () => _enterSelectionMode(t),
              );
            }).toList(),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTracksList(List<LibraryTrack> tracks) {
    final c = widget.controller;
    if (tracks.isEmpty) {
      if (!c.connected && _searchCtrl.text.trim().isEmpty) {
        return _buildRefreshableEmpty(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'No local audio files found.\nPull down to rescan or manage folders in Settings.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () => showLocalFoldersDialog(context, c),
                icon: const Icon(Icons.folder_open),
                label: const Text('Manage Music Folders'),
              ),
            ],
          ),
        );
      }
      return _buildRefreshableEmpty(const Text('No tracks found.'));
    }

    return RefreshIndicator(
      onRefresh: _refreshLibrary,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: tracks.length,
        itemBuilder: (context, index) {
          final t = tracks[index];
          final subtitle = t.hasMetadata
              ? '${t.artist} • ${t.album}'
              : (t.localTrack != null
                  ? '${p.basename(p.dirname(t.localTrack!.filePath))} • ${t.ext.replaceFirst('.', '').toUpperCase()}'
                  : '${t.artist} • ${t.album}');
          final statusIcon = _buildCloudStatusIcon(t);
          final isSelected = _selectedIds.contains(t.id);
          final isHidden = c.isLibraryTrackHidden(t);

          return Opacity(
            opacity: (_showHidden && isHidden) ? 0.55 : 1.0,
            child: ListTile(
            leading: _selectionMode
                ? Checkbox(
                    value: isSelected,
                    onChanged: (_) => _toggleSelected(t),
                  )
                : _buildCoverArt(t),
            selected: _selectionMode && isSelected,
            title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_showHidden && isHidden) ...[
                  const Icon(Icons.visibility_off_outlined, size: 16),
                  const SizedBox(width: 6),
                ],
                if (statusIcon != null) ...[
                  statusIcon,
                  const SizedBox(width: 6),
                ],
                if (t.durationMs > 0)
                  Text(
                    formatDurationMs(t.durationMs),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (!_selectionMode)
                  IconButton(
                    tooltip: 'Track options',
                    icon: const Icon(Icons.more_vert),
                    onPressed: () => _openTrackMenu(t, contextQueue: tracks),
                  ),
              ],
            ),
            onTap: () => _selectionMode
                ? _toggleSelected(t)
                : _playTrack(t, contextQueue: tracks),
            onLongPress: _selectionMode
                ? null
                : () => _enterSelectionMode(t),
            ),
          );
        },
      ),
    );
  }
}
