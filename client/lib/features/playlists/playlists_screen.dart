import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/models.dart';
import '../player/mini_player.dart';

class PlaylistsScreen extends StatefulWidget {
  final DropDeckController controller;

  const PlaylistsScreen({super.key, required this.controller});

  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen> {
  List<PlaylistSummary> _playlists = [];
  bool _loading = false;
  bool _wasConnected = false;

  @override
  void initState() {
    super.initState();
    _wasConnected = widget.controller.connected;
    _load();
  }

  @override
  void didUpdateWidget(covariant PlaylistsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nowConnected = widget.controller.connected;
    if (nowConnected && !_wasConnected) {
      _load();
    }
    _wasConnected = nowConnected;
  }

  Future<void> _load() async {
    await widget.controller.refreshStarredTracks();
    if (!mounted || !widget.controller.connected) return;
    setState(() => _loading = true);
    try {
      final list = await widget.controller.api.listPlaylists();
      if (mounted) setState(() => _playlists = list);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _createPlaylist() async {
    final nameCtrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Playlist'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Playlist name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, nameCtrl.text.trim()), child: const Text('Create')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    await widget.controller.api.createPlaylist(name, []);
    _load();
  }

  Future<void> _openPlaylist(PlaylistSummary summary) async {
    try {
      final detail = await widget.controller.api.getPlaylist(summary.id);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PlaylistDetailPage(
            controller: widget.controller,
            detail: detail,
            onChanged: _load,
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to open playlist: $e')),
      );
    }
  }

  void _openStarredPlaylist() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _StarredPlaylistDetailPage(controller: widget.controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final starred = c.starredPlaylistTracks;

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Playlists'),
        actions: [
          if (c.connected)
            IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                ListTile(
                  leading: CircleAvatar(
                    backgroundColor: Colors.amber.withAlpha(45),
                    child: const Icon(Icons.star, color: Colors.amber),
                  ),
                  title: const Text('Starred'),
                  subtitle: Text('Dynamic • ${starred.length} tracks'),
                  trailing: IconButton(
                    icon: const Icon(Icons.play_arrow),
                    onPressed: starred.isEmpty ? null : () => c.playStarredPlaylist(),
                  ),
                  onTap: _openStarredPlaylist,
                ),
                const Divider(height: 1),
                if (!c.connected)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(
                      child: Text('Connect to a DropDeck server in Settings to view server playlists.'),
                    ),
                  )
                else if (_playlists.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('No server playlists yet. Tap + to create one.')),
                  )
                else
                  for (final pl in _playlists)
                    ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.queue_music)),
                      title: Text(pl.name),
                      subtitle: Text('${pl.trackCount} tracks'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.play_arrow),
                            onPressed: () => c.playRemotePlaylist(pl.id),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () async {
                              await c.api.deletePlaylist(pl.id);
                              _load();
                            },
                          ),
                        ],
                      ),
                      onTap: () => _openPlaylist(pl),
                    ),
              ],
            ),
      floatingActionButton: c.connected
          ? FloatingActionButton(
              onPressed: _createPlaylist,
              child: const Icon(Icons.add),
            )
          : null,
    );
  }
}

class _StarredPlaylistDetailPage extends StatelessWidget {
  final DropDeckController controller;

  const _StarredPlaylistDetailPage({required this.controller});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final tracks = controller.starredPlaylistTracks;
        final hasPlayer = controller.playerState.currentTrack != null ||
            controller.playerState.queue.isNotEmpty;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Starred'),
            actions: [
              FilledButton.icon(
                onPressed: tracks.isEmpty ? null : () => controller.playStarredPlaylist(),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Play All'),
              ),
              const SizedBox(width: 12),
            ],
          ),
          body: tracks.isEmpty
              ? const Center(
                  child: Text('No starred songs yet. Tap the star icon during playback!'),
                )
              : ListView.builder(
                  itemCount: tracks.length,
                  itemBuilder: (context, index) {
                    final t = tracks[index];
                    final current = controller.playerState.currentTrack;
                    final isCurrent = current != null && current.sha256 == t.sha256;
                    return ListTile(
                      leading: IconButton(
                        tooltip: 'Play from here',
                        icon: Icon(
                          isCurrent ? Icons.play_circle_filled : Icons.play_arrow,
                          color: isCurrent ? Theme.of(context).colorScheme.primary : null,
                        ),
                        onPressed: () => controller.playStarredPlaylist(startIndex: index),
                      ),
                      title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${t.artist} • ${t.album}', maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: IconButton(
                        tooltip: 'Unstar song',
                        icon: const Icon(Icons.star, color: Colors.amber),
                        onPressed: () => controller.toggleTrackStar(t),
                      ),
                      onTap: () => controller.playStarredPlaylist(startIndex: index),
                    );
                  },
                ),
          bottomNavigationBar: hasPlayer
              ? SafeArea(
                  top: false,
                  child: MiniPlayerBar(controller: controller),
                )
              : null,
        );
      },
    );
  }
}

class PlaylistDetailPage extends StatefulWidget {
  final DropDeckController controller;
  final PlaylistDetail detail;
  final VoidCallback onChanged;

  const PlaylistDetailPage({
    super.key,
    required this.controller,
    required this.detail,
    required this.onChanged,
  });

  @override
  State<PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends State<PlaylistDetailPage> {
  late PlaylistDetail _detail;
  late PlaylistDetail _lastSyncedDetail;
  int _mutationVersion = 0;
  int _lastSyncedVersion = 0;

  @override
  void initState() {
    super.initState();
    _detail = widget.detail;
    _lastSyncedDetail = widget.detail;
  }

  Future<void> _persistTrackOrder(List<Track> tracks, {required String errorPrefix}) async {
    final ids = tracks.map((t) => t.sha256).toList();
    final version = ++_mutationVersion;

    setState(() {
      _detail = PlaylistDetail(
        id: _detail.id,
        username: _detail.username,
        name: _detail.name,
        trackSha256s: ids,
        tracks: tracks,
      );
    });

    try {
      final updated = await widget.controller.api.updatePlaylist(_detail.id, trackSha256s: ids);
      if (!mounted) return;
      if (version >= _lastSyncedVersion) {
        _lastSyncedVersion = version;
        _lastSyncedDetail = updated;
      }
      if (version == _mutationVersion) {
        setState(() => _detail = updated);
      }
      widget.onChanged();
    } catch (e) {
      if (!mounted) return;
      if (version == _mutationVersion) {
        setState(() => _detail = _lastSyncedDetail);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$errorPrefix: $e')),
        );
      }
    }
  }

  Future<void> _removeTrackAt(int idx) async {
    final tracks = [..._detail.tracks]..removeAt(idx);
    await _persistTrackOrder(tracks, errorPrefix: 'Failed to remove track');
  }

  Future<void> _reorderTracks(int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) {
      newIndex -= 1;
    }
    if (oldIndex == newIndex) return;

    final tracks = [..._detail.tracks];
    final moved = tracks.removeAt(oldIndex);
    tracks.insert(newIndex, moved);
    await _persistTrackOrder(tracks, errorPrefix: 'Failed to reorder playlist');
  }

  Key _itemKeyForIndex(int index) {
    final sha = _detail.tracks[index].sha256;
    var occurrence = 0;
    for (var i = 0; i < index; i++) {
      if (_detail.tracks[i].sha256 == sha) {
        occurrence++;
      }
    }
    return ValueKey('$sha#$occurrence');
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final current = widget.controller.playerState.currentTrack;
        final hasPlayer = current != null || widget.controller.playerState.queue.isNotEmpty;
        return Scaffold(
          appBar: AppBar(
            title: Text(_detail.name),
            actions: [
              FilledButton.icon(
                onPressed: _detail.tracks.isEmpty
                    ? null
                    : () => widget.controller.playRemotePlaylist(_detail.id),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Play All'),
              ),
              const SizedBox(width: 12),
            ],
          ),
          body: _detail.tracks.isEmpty
              ? const Center(child: Text('This playlist is empty. Add tracks from the Library tab.'))
              : ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: _detail.tracks.length,
                  onReorder: _reorderTracks,
                  itemBuilder: (context, index) {
                    final t = _detail.tracks[index];
                    final isCurrent = !widget.controller.isLocalActive &&
                        current != null &&
                        current.sha256 == t.sha256;
                    return ListTile(
                      key: _itemKeyForIndex(index),
                      leading: IconButton(
                        tooltip: 'Play from here',
                        icon: Icon(
                          isCurrent ? Icons.play_circle_filled : Icons.play_arrow,
                          color: isCurrent ? Theme.of(context).colorScheme.primary : null,
                        ),
                        onPressed: () => widget.controller.playRemotePlaylist(
                          _detail.id,
                          startIndex: index,
                        ),
                      ),
                      title: Text(t.title),
                      subtitle: Text('${t.artist} • ${t.album}'),
                      onTap: () => widget.controller.playRemotePlaylist(
                        _detail.id,
                        startIndex: index,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Remove from playlist',
                            icon: const Icon(Icons.remove_circle_outline),
                            onPressed: () => _removeTrackAt(index),
                          ),
                          ReorderableDragStartListener(
                            index: index,
                            child: const Padding(
                              padding: EdgeInsets.all(8),
                              child: Icon(Icons.drag_handle),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
          bottomNavigationBar: hasPlayer
              ? SafeArea(
                  top: false,
                  child: MiniPlayerBar(controller: widget.controller),
                )
              : null,
        );
      },
    );
  }
}
