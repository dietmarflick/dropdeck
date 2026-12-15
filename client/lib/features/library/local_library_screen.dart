import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/background_sync_service.dart';
import '../../core/controller.dart';
import '../../core/local_library_service.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/local_folders_dialog.dart';
import '../../widgets/track_context_sheet.dart';

class LocalLibraryScreen extends StatefulWidget {
  final DropDeckController controller;

  const LocalLibraryScreen({super.key, required this.controller});

  @override
  State<LocalLibraryScreen> createState() => _LocalLibraryScreenState();
}

class _LocalLibraryScreenState extends State<LocalLibraryScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final TextEditingController _searchCtrl = TextEditingController();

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

  Future<void> _playTrack(LocalTrack track, {List<LocalTrack>? contextQueue}) async {
    final c = widget.controller;
    if (c.playbackTarget == PlaybackTarget.remote && !c.connected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Not connected to DropDeck server. Connect in Settings or switch to Local.'),
        ),
      );
      return;
    }

    final needsSync = c.playbackTarget == PlaybackTarget.remote &&
        c.backgroundSync.remoteTrackForPath(track.filePath) == null;
    if (needsSync && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Syncing "${track.title}" to server...'),
          duration: const Duration(seconds: 2),
        ),
      );
    }

    try {
      await c.playLocalTrack(track, contextQueue: contextQueue);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Playback failed: $e')),
        );
      }
    }
  }

  Future<void> _queueTrack(LocalTrack track, {bool playNext = false}) async {
    try {
      await widget.controller.queueLocalTrack(track, playNext: playNext);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(playNext ? 'Queued "${track.title}" next' : 'Added "${track.title}" to queue'),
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
    LocalTrack track, {
    required List<LocalTrack> contextQueue,
  }) async {
    final c = widget.controller;
    await showTrackContextSheet(
      context,
      controller: c,
      localTrack: track,
      onPlay: () => _playTrack(track, contextQueue: contextQueue),
      onPlayNext: () => _queueTrack(track, playNext: true),
      onAddToQueue: () => _queueTrack(track, playNext: false),
      onAddToPlaylist: c.connected && BackgroundSyncService.isSyncable(track)
          ? () => showAddToPlaylistDialog(context, c, localTrack: track)
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final visibleTracks = c.playbackTarget == PlaybackTarget.remote
            ? c.localTracks.where(BackgroundSyncService.isSyncable).toList()
            : c.localTracks;
        final filteredTracks = LocalLibraryService.filterTracks(visibleTracks, _searchCtrl.text);
        final artists = LocalLibraryService.groupArtists(filteredTracks);
        final albums = LocalLibraryService.groupAlbums(filteredTracks);

        return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: SizedBox(
                width: double.infinity,
                child: SegmentedButton<PlaybackTarget>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                  ),
                  segments: const [
                    ButtonSegment(
                      value: PlaybackTarget.local,
                      icon: Icon(Icons.smartphone, size: 18),
                      label: Text('Local'),
                    ),
                    ButtonSegment(
                      value: PlaybackTarget.remote,
                      icon: Icon(Icons.speaker, size: 18),
                      label: Text('Remote'),
                    ),
                  ],
                  selected: {c.playbackTarget},
                  onSelectionChanged: (selection) {
                    if (selection.isNotEmpty) {
                      c.setPlaybackTarget(selection.first);
                    }
                  },
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: SearchBar(
            controller: _searchCtrl,
            hintText: 'Search local title, filename, artist, album...',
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
        _buildSyncBanner(context),
        TabBar(
          controller: _tabCtrl,
          tabs: const [
            Tab(text: 'Tracks'),
            Tab(text: 'Artists'),
            Tab(text: 'Albums'),
          ],
        ),
        if (c.scanningLocal) const LinearProgressIndicator(),
        Expanded(
          child: c.localPermissionDenied
              ? _buildPermissionDenied(context)
              : TabBarView(
                  controller: _tabCtrl,
                  children: [
                    _buildTracksList(filteredTracks),
                    _buildArtistsList(artists),
                    _buildAlbumsList(albums),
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
    if (c.playbackTarget != PlaybackTarget.remote) {
      return const SizedBox.shrink();
    }

    if (!c.connected) {
      return Container(
        width: double.infinity,
        color: Theme.of(context).colorScheme.errorContainer.withAlpha(102),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: const Row(
          children: [
            Icon(Icons.cloud_off, size: 18),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Remote mode selected, but server is disconnected. Connect in Settings.',
                maxLines: 2,
              ),
            ),
          ],
        ),
      );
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
            LinearProgressIndicator(value: active.progress.clamp(0.0, 1.0), minHeight: 2),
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
      onRefresh: widget.controller.scanLocalLibrary,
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

  Widget _buildTracksList(List<LocalTrack> tracks) {
    final c = widget.controller;
    if (tracks.isEmpty) {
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

    return RefreshIndicator(
      onRefresh: c.scanLocalLibrary,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: tracks.length,
        itemBuilder: (context, index) {
          final t = tracks[index];
          final subtitle = t.hasMetadata
              ? '${t.artist} • ${t.album}'
              : '${p.basename(p.dirname(t.filePath))} • ${t.ext.replaceFirst('.', '').toUpperCase()}';
          final syncItem = c.playbackTarget == PlaybackTarget.remote
              ? c.backgroundSync.itemForPath(t.filePath)
              : null;

          return ListTile(
            leading: CoverArtWidget.local(filePath: t.filePath),
            title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (syncItem != null && syncItem.status != SyncStatus.pending) ...[
                  _buildSyncIcon(syncItem),
                  const SizedBox(width: 6),
                ],
                if (t.durationMs > 0)
                  Text(formatDurationMs(t.durationMs), style: Theme.of(context).textTheme.bodySmall),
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

  Widget _buildSyncIcon(LocalSyncItem item) {
    switch (item.status) {
      case SyncStatus.synced:
        return const Icon(Icons.cloud_done, size: 16, color: Colors.greenAccent);
      case SyncStatus.hashing:
      case SyncStatus.checking:
      case SyncStatus.uploading:
        return const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case SyncStatus.error:
        return const Icon(Icons.cloud_off, size: 16, color: Colors.orangeAccent);
      case SyncStatus.pending:
        return const Icon(Icons.cloud_queue, size: 16, color: Colors.white38);
    }
  }

  Widget _buildArtistsList(List<ArtistSummary> artists) {
    if (artists.isEmpty) {
      return _buildRefreshableEmpty(const Text('No artists found.'));
    }
    return RefreshIndicator(
      onRefresh: widget.controller.scanLocalLibrary,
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
              _tabCtrl.animateTo(0);
              setState(() {});
            },
          );
        },
      ),
    );
  }

  Widget _buildAlbumsList(List<LocalAlbumSummary> albums) {
    if (albums.isEmpty) {
      return _buildRefreshableEmpty(const Text('No albums found.'));
    }
    return RefreshIndicator(
      onRefresh: widget.controller.scanLocalLibrary,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: albums.length,
        itemBuilder: (context, index) {
          final al = albums[index];
          return ExpansionTile(
            leading: CoverArtWidget.local(
              filePath: al.tracks.first.filePath,
              fallbackIcon: Icons.album,
            ),
            title: Text(al.album),
            subtitle: Text('${al.artist} • ${al.trackCount} tracks'),
            children: al.tracks
                .map((t) => ListTile(
                      contentPadding: const EdgeInsets.only(left: 32, right: 8),
                      title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        t.hasMetadata ? t.artist : t.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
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
                    ))
                .toList(),
          );
        },
      ),
    );
  }
}
