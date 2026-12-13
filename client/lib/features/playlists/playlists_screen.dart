import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/models.dart';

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
    if (!widget.controller.connected) return;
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
    final detail = await widget.controller.api.getPlaylist(summary.id);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _PlaylistDetailPage(
          controller: widget.controller,
          detail: detail,
          onChanged: _load,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.controller.connected) {
      return const Center(child: Text('Connect to a DropDeck server in Settings.'));
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Playlists'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _playlists.isEmpty
              ? const Center(child: Text('No playlists yet. Tap + to create one.'))
              : ListView.builder(
                  itemCount: _playlists.length,
                  itemBuilder: (context, index) {
                    final pl = _playlists[index];
                    return ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.queue_music)),
                      title: Text(pl.name),
                      subtitle: Text('${pl.trackCount} tracks'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.play_arrow),
                            onPressed: () => widget.controller.playRemotePlaylist(pl.id),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () async {
                              await widget.controller.api.deletePlaylist(pl.id);
                              _load();
                            },
                          ),
                        ],
                      ),
                      onTap: () => _openPlaylist(pl),
                    );
                  },
                ),
      floatingActionButton: FloatingActionButton(
        onPressed: _createPlaylist,
        child: const Icon(Icons.add),
      ),
    );
  }
}

class _PlaylistDetailPage extends StatefulWidget {
  final DropDeckController controller;
  final PlaylistDetail detail;
  final VoidCallback onChanged;

  const _PlaylistDetailPage({
    required this.controller,
    required this.detail,
    required this.onChanged,
  });

  @override
  State<_PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends State<_PlaylistDetailPage> {
  late PlaylistDetail _detail;

  @override
  void initState() {
    super.initState();
    _detail = widget.detail;
  }

  Future<void> _removeTrackAt(int idx) async {
    final ids = [..._detail.trackSha256s]..removeAt(idx);
    final updated = await widget.controller.api.updatePlaylist(_detail.id, trackSha256s: ids);
    setState(() => _detail = updated);
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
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
          : ListView.builder(
              itemCount: _detail.tracks.length,
              itemBuilder: (context, index) {
                final t = _detail.tracks[index];
                return ListTile(
                  leading: Text('${index + 1}'),
                  title: Text(t.title),
                  subtitle: Text('${t.artist} • ${t.album}'),
                  trailing: IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () => _removeTrackAt(index),
                  ),
                );
              },
            ),
    );
  }
}
