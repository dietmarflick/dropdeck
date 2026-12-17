import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/background_sync_service.dart';
import '../../core/controller.dart';
import '../../core/local_library_service.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/delete_scope_dialog.dart';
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
  bool _selectionMode = false;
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
        final mergedTracks = c.buildLibraryTracks(filter: activeFilter);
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
                      IconButton(
                        tooltip: 'Select tracks',
                        icon: const Icon(Icons.checklist),
                        onPressed: () => _enterSelectionMode(),
                      ),
                      if (c.connected)
                        PopupMenuButton<LibraryFilter>(
                          tooltip: 'Filter music',
                          initialValue: _filter,
                          icon: Icon(
                            _filter == LibraryFilter.myMusic
                                ? Icons.filter_alt
                                : Icons.filter_alt_outlined,
                            color: _filter == LibraryFilter.myMusic
                                ? Theme.of(context).colorScheme.primary
                                : null,
                          ),
                          onSelected: (val) => setState(() => _filter = val),
                          itemBuilder: (_) => [
                            CheckedPopupMenuItem<LibraryFilter>(
                              value: LibraryFilter.off,
                              checked: _filter == LibraryFilter.off,
                              child: const Text('Off'),
                            ),
                            CheckedPopupMenuItem<LibraryFilter>(
                              value: LibraryFilter.myMusic,
                              checked: _filter == LibraryFilter.myMusic,
                              child: const Text('My music'),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              _buildSyncBanner(context),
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
          if (c.connected)
            IconButton(
              tooltip: 'Sync selected ($syncableCount)',
              icon: const Icon(Icons.cloud_upload_outlined),
              onPressed: syncableCount == 0
                  ? null
                  : () => _syncTracks(selectedTracks, exitSelectionOnDone: true),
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
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSyncBanner(BuildContext context) {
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
          final canSync = _hasSyncableTracks(artistTracks);
          final canDelete = _hasDeletableTracks(artistTracks);

          return ListTile(
            leading: const CircleAvatar(child: Icon(Icons.person)),
            title: Text(a.artist),
            subtitle: Text('${a.albumCount} albums • ${a.trackCount} tracks'),
            trailing: (!_selectionMode && (canSync || canDelete))
                ? PopupMenuButton<String>(
                    tooltip: 'Artist options',
                    onSelected: (action) {
                      if (action == 'sync') {
                        _syncTracks(artistTracks);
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
                      if (canSync)
                        const PopupMenuItem<String>(
                          value: 'sync',
                          child: Text('Sync all tracks'),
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
                  )
                : null,
            onTap: () {
              _searchCtrl.text = a.artist;
              _tabCtrl.animateTo(2);
              setState(() {});
            },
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
          final canDelete = _hasDeletableTracks(al.tracks);

          return ExpansionTile(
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
            trailing: (!_selectionMode && (canSync || canDelete))
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PopupMenuButton<String>(
                        tooltip: 'Album options',
                        onSelected: (action) {
                          if (action == 'sync') {
                            _syncTracks(al.tracks);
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
                          if (canSync)
                            const PopupMenuItem<String>(
                              value: 'sync',
                              child: Text('Sync album to server'),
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

          return ListTile(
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
          );
        },
      ),
    );
  }
}
