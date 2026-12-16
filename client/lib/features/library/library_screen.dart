import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/background_sync_service.dart';
import '../../core/controller.dart';
import '../../core/local_library_service.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';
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

        return Column(
          children: [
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
                  if (c.connected) ...[
                    const SizedBox(width: 8),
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
                        _buildArtistsList(artists),
                        _buildAlbumsList(albums),
                        _buildTracksList(filteredTracks),
                      ],
                    ),
            ),
          ],
        );
      },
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

  Widget _buildArtistsList(List<ArtistSummary> artists) {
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
          return ListTile(
            leading: const CircleAvatar(child: Icon(Icons.person)),
            title: Text(a.artist),
            subtitle: Text('${a.albumCount} albums • ${a.trackCount} tracks'),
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
          return ExpansionTile(
            leading: al.tracks.isNotEmpty
                ? _buildCoverArt(al.tracks.first, fallbackIcon: Icons.album)
                : const CircleAvatar(child: Icon(Icons.album)),
            title: Text(al.album),
            subtitle: Text('${al.artist} • ${al.trackCount} tracks'),
            children: al.tracks.map((t) {
              final statusIcon = _buildCloudStatusIcon(t);
              return ListTile(
                contentPadding: const EdgeInsets.only(left: 32, right: 8),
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
                    IconButton(
                      tooltip: 'Track options',
                      icon: const Icon(Icons.more_vert),
                      onPressed: () => _openTrackMenu(t, contextQueue: al.tracks),
                    ),
                  ],
                ),
                onTap: () => _playTrack(t, contextQueue: al.tracks),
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

          return ListTile(
            leading: _buildCoverArt(t),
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
                IconButton(
                  tooltip: 'Track options',
                  icon: const Icon(Icons.more_vert),
                  onPressed: () => _openTrackMenu(t, contextQueue: tracks),
                ),
              ],
            ),
            onTap: () => _playTrack(t, contextQueue: tracks),
          );
        },
      ),
    );
  }
}
