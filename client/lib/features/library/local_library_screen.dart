import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/controller.dart';
import '../../core/local_library_service.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';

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

  Future<void> _addToRemotePlaylist(LocalTrack track) async {
    final c = widget.controller;
    if (!c.connected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Connect to a DropDeck server in Settings first.')),
      );
      return;
    }
    try {
      final remoteTrack = await c.backgroundSync.ensureSynced(track);
      final playlists = await c.api.listPlaylists();
      if (!mounted) return;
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
      final detail = await c.api.getPlaylist(chosen.id);
      final nextIds = [...detail.trackSha256s, remoteTrack.sha256];
      await c.api.updatePlaylist(chosen.id, trackSha256s: nextIds);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Added "${track.title}" to ${chosen.name}')),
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

  Future<void> _showFoldersDialog() async {
    final c = widget.controller;
    final defaultDirs = c.localLibrary.defaultMusicDirectories();

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final customDirs = c.settings.customMusicFolders;
          return AlertDialog(
            title: const Text('Local Music Folders'),
            content: SizedBox(
              width: double.maxFinite,
              child: ListView(
                shrinkWrap: true,
                children: [
                  Text('Default Folders', style: Theme.of(ctx).textTheme.labelMedium),
                  const SizedBox(height: 4),
                  for (final dir in defaultDirs)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.folder, size: 20),
                      title: Text(dir, style: Theme.of(ctx).textTheme.bodySmall),
                    ),
                  const SizedBox(height: 12),
                  Text('Custom Folders', style: Theme.of(ctx).textTheme.labelMedium),
                  const SizedBox(height: 4),
                  if (customDirs.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'No custom folders added yet.',
                        style: Theme.of(ctx).textTheme.bodySmall?.copyWith(color: Colors.white54),
                      ),
                    )
                  else
                    for (final dir in customDirs)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.create_new_folder_outlined, size: 20),
                        title: Text(dir, style: Theme.of(ctx).textTheme.bodySmall),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () async {
                            await c.removeCustomMusicFolder(dir);
                            setDialogState(() {});
                          },
                        ),
                      ),
                ],
              ),
            ),
            actions: [
              TextButton.icon(
                icon: const Icon(Icons.add),
                label: const Text('Add Folder'),
                onPressed: () async {
                  final picked = await FilePicker.platform.getDirectoryPath(
                    dialogTitle: 'Select Music Folder',
                  );
                  if (picked != null && picked.isNotEmpty) {
                    await c.addCustomMusicFolder(picked);
                    setDialogState(() {});
                  }
                },
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Done'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final filteredTracks = LocalLibraryService.filterTracks(c.localTracks, _searchCtrl.text);
    final artists = LocalLibraryService.groupArtists(filteredTracks);
    final albums = LocalLibraryService.groupAlbums(filteredTracks);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              SegmentedButton<PlaybackTarget>(
                showSelectedIcon: false,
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
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilterChip(
                    avatar: const Icon(Icons.all_inclusive, size: 16),
                    label: const Text('Gapless'),
                    selected: c.gapless,
                    onSelected: (v) => c.setGapless(v),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'Music folders',
                    icon: const Icon(Icons.folder_open),
                    onPressed: _showFoldersDialog,
                  ),
                  IconButton(
                    tooltip: 'Rescan local files',
                    icon: const Icon(Icons.refresh),
                    onPressed: c.scanningLocal ? null : c.scanLocalLibrary,
                  ),
                ],
              ),
            ],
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
    if (sync.totalCount == 0) return const SizedBox.shrink();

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
                    '$statusWord (${sync.syncedCount}/${sync.totalCount}): ${active.localTrack.title}',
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

    if (sync.syncedCount == sync.totalCount) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
        child: Row(
          children: [
            const Icon(Icons.cloud_done, size: 15, color: Colors.greenAccent),
            const SizedBox(width: 6),
            Text(
              'All ${sync.totalCount} local files synced to remote',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white70),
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

  Widget _buildTracksList(List<LocalTrack> tracks) {
    final c = widget.controller;
    if (tracks.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('No local audio files found.'),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: _showFoldersDialog,
                icon: const Icon(Icons.folder_open),
                label: const Text('Choose Music Folders'),
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: c.scanLocalLibrary,
      child: ListView.builder(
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
                if (syncItem != null) ...[
                  _buildSyncIcon(syncItem),
                  const SizedBox(width: 6),
                ],
                if (t.durationMs > 0)
                  Text(formatDurationMs(t.durationMs), style: Theme.of(context).textTheme.bodySmall),
                PopupMenuButton<String>(
                  onSelected: (action) async {
                    if (action == 'play_next') {
                      await _queueTrack(t, playNext: true);
                    } else if (action == 'add_queue') {
                      await _queueTrack(t, playNext: false);
                    } else if (action == 'add_playlist') {
                      await _addToRemotePlaylist(t);
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'play_next', child: Text('Play Next')),
                    const PopupMenuItem(value: 'add_queue', child: Text('Add to Queue')),
                    if (c.connected)
                      const PopupMenuItem(value: 'add_playlist', child: Text('Add to Playlist')),
                  ],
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
    if (artists.isEmpty) return const Center(child: Text('No artists found.'));
    return ListView.builder(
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
    );
  }

  Widget _buildAlbumsList(List<LocalAlbumSummary> albums) {
    if (albums.isEmpty) return const Center(child: Text('No albums found.'));
    return ListView.builder(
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
                    contentPadding: const EdgeInsets.only(left: 32, right: 16),
                    title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      t.hasMetadata ? t.artist : t.filename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: t.durationMs > 0 ? Text(formatDurationMs(t.durationMs)) : null,
                    onTap: () => _playTrack(t, contextQueue: al.tracks),
                  ))
              .toList(),
        );
      },
    );
  }
}
