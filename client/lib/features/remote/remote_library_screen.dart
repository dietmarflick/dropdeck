import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/remote_volume_sheet.dart';
import '../playlists/playlists_screen.dart';

class RemoteLibraryScreen extends StatefulWidget {
  final DropDeckController controller;

  const RemoteLibraryScreen({super.key, required this.controller});

  @override
  State<RemoteLibraryScreen> createState() => _RemoteLibraryScreenState();
}

class _RemoteLibraryScreenState extends State<RemoteLibraryScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final TextEditingController _searchCtrl = TextEditingController();

  bool _myUploadsOnly = false;
  bool _loading = false;
  bool _wasConnected = false;
  int _lastRevision = -1;

  List<Track> _tracks = [];
  List<ArtistSummary> _artists = [];
  List<AlbumSummary> _albums = [];
  List<PlaylistSummary> _playlists = [];

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 4, vsync: this);
    _wasConnected = widget.controller.connected;
    _refresh();
  }

  @override
  void didUpdateWidget(covariant RemoteLibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nowConnected = widget.controller.connected;
    if ((nowConnected && !_wasConnected) || _lastRevision != widget.controller.libraryRevision) {
      _refresh();
    }
    _wasConnected = nowConnected;
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  static List<AlbumSummary> _filterAlbums(List<AlbumSummary> albums) {
    final out = <AlbumSummary>[];
    for (final al in albums) {
      final nonWav = al.tracks.where((t) => t.ext.toLowerCase() != '.wav').toList();
      if (al.tracks.isEmpty || nonWav.isNotEmpty) {
        out.add(AlbumSummary(
          album: al.album,
          artist: al.artist,
          trackCount: al.tracks.isEmpty ? al.trackCount : nonWav.length,
          tracks: nonWav,
        ));
      }
    }
    return out;
  }

  Future<void> _refresh() async {
    if (!widget.controller.connected) return;
    _lastRevision = widget.controller.libraryRevision;
    setState(() => _loading = true);
    try {
      final api = widget.controller.api;
      final q = _searchCtrl.text.trim();
      final uploadedBy = _myUploadsOnly ? widget.controller.settings.username : null;

      if (q.isNotEmpty) {
        final sr = await api.search(q: q, uploadedBy: uploadedBy);
        if (!mounted) return;
        setState(() {
          _tracks = sr.tracks.where((t) => t.ext.toLowerCase() != '.wav').toList();
          _artists = sr.artists;
          _albums = _filterAlbums(sr.albums);
          _playlists = sr.playlists;
        });
      } else {
        final results = await Future.wait([
          api.listTracks(uploadedBy: uploadedBy),
          api.listArtists(),
          api.listAlbums(),
          api.listPlaylists(),
        ]);
        if (!mounted) return;
        setState(() {
          _tracks = (results[0] as List<Track>).where((t) => t.ext.toLowerCase() != '.wav').toList();
          _artists = results[1] as List<ArtistSummary>;
          _albums = _filterAlbums(results[2] as List<AlbumSummary>);
          _playlists = results[3] as List<PlaylistSummary>;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _addToPlaylist(Track track) async {
    final playlists = await widget.controller.api.listPlaylists();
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
            .map((p) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, p),
                  child: Text('${p.name} (${p.trackCount})'),
                ))
            .toList(),
      ),
    );
    if (chosen == null) return;
    final detail = await widget.controller.api.getPlaylist(chosen.id);
    final nextIds = [...detail.trackSha256s, track.sha256];
    await widget.controller.api.updatePlaylist(chosen.id, trackSha256s: nextIds);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Added "${track.title}" to ${chosen.name}')),
      );
    }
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
            onChanged: _refresh,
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

  @override
  Widget build(BuildContext context) {
    if (!widget.controller.connected) {
      return const Center(child: Text('Connect to a DropDeck server in Settings.'));
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: SearchBar(
                  controller: _searchCtrl,
                  hintText: 'Search title, artist, album, tags, playlists...',
                  leading: const Icon(Icons.search),
                  trailing: [
                    if (_searchCtrl.text.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchCtrl.clear();
                          _refresh();
                        },
                      ),
                  ],
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _refresh(),
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: const Text('My Uploads'),
                selected: _myUploadsOnly,
                onSelected: (v) {
                  setState(() => _myUploadsOnly = v);
                  _refresh();
                },
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Backend volume',
                icon: const Icon(Icons.volume_up),
                onPressed: () => showVolumeControlSheet(
                  context,
                  widget.controller,
                  forceRemote: true,
                ),
              ),
            ],
          ),
        ),
        TabBar(
          controller: _tabCtrl,
          tabs: const [
            Tab(text: 'Tracks'),
            Tab(text: 'Artists'),
            Tab(text: 'Albums'),
            Tab(text: 'Playlists'),
          ],
        ),
        if (_loading) const LinearProgressIndicator(),
        Expanded(
          child: TabBarView(
            controller: _tabCtrl,
            children: [
              _buildTracksList(),
              _buildArtistsList(),
              _buildAlbumsList(),
              _buildPlaylistsList(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTracksList() {
    if (_tracks.isEmpty) return const Center(child: Text('No remote tracks found.'));
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        itemCount: _tracks.length,
        itemBuilder: (context, index) {
          final t = _tracks[index];
          return ListTile(
            leading: CoverArtWidget.remote(
              api: widget.controller.api,
              sha256: t.sha256,
            ),
            title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              '${t.artist} • ${t.album}  •  by ${t.uploadedBy}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(formatDurationMs(t.durationMs), style: Theme.of(context).textTheme.bodySmall),
                PopupMenuButton<String>(
                  onSelected: (action) async {
                    if (action == 'play_next') {
                      await widget.controller.api.queueAction('play_next', sha256: t.sha256);
                    } else if (action == 'add_queue') {
                      await widget.controller.api.queueAction('add', sha256: t.sha256);
                    } else if (action == 'add_playlist') {
                      await _addToPlaylist(t);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'play_next', child: Text('Play Next')),
                    PopupMenuItem(value: 'add_queue', child: Text('Add to Queue')),
                    PopupMenuItem(value: 'add_playlist', child: Text('Add to Playlist')),
                  ],
                ),
              ],
            ),
            onTap: () => widget.controller.playRemoteTrack(t, contextQueue: _tracks),
          );
        },
      ),
    );
  }

  Widget _buildArtistsList() {
    if (_artists.isEmpty) return const Center(child: Text('No artists found.'));
    return ListView.builder(
      itemCount: _artists.length,
      itemBuilder: (context, index) {
        final a = _artists[index];
        return ListTile(
          leading: const CircleAvatar(child: Icon(Icons.person)),
          title: Text(a.artist),
          subtitle: Text('${a.albumCount} albums • ${a.trackCount} tracks'),
          onTap: () {
            _searchCtrl.text = a.artist;
            _tabCtrl.animateTo(0);
            _refresh();
          },
        );
      },
    );
  }

  Widget _buildAlbumsList() {
    if (_albums.isEmpty) return const Center(child: Text('No albums found.'));
    return ListView.builder(
      itemCount: _albums.length,
      itemBuilder: (context, index) {
        final al = _albums[index];
        return ExpansionTile(
          leading: al.tracks.isNotEmpty
              ? CoverArtWidget.remote(
                  api: widget.controller.api,
                  sha256: al.tracks.first.sha256,
                  fallbackIcon: Icons.album,
                )
              : const CircleAvatar(child: Icon(Icons.album)),
          title: Text(al.album),
          subtitle: Text('${al.artist} • ${al.trackCount} tracks'),
          children: al.tracks
              .map((t) => ListTile(
                    contentPadding: const EdgeInsets.only(left: 32, right: 16),
                    title: Text(
                      t.trackNumber > 0
                          ? '${t.trackNumber.toString().padLeft(2, '0')}. ${t.title}'
                          : t.title,
                    ),
                    subtitle: Text('by ${t.uploadedBy}'),
                    trailing: Text(formatDurationMs(t.durationMs)),
                    onTap: () => widget.controller.playRemoteTrack(t, contextQueue: al.tracks),
                  ))
              .toList(),
        );
      },
    );
  }

  Widget _buildPlaylistsList() {
    if (_playlists.isEmpty) return const Center(child: Text('No matching playlists.'));
    return ListView.builder(
      itemCount: _playlists.length,
      itemBuilder: (context, index) {
        final p = _playlists[index];
        return ListTile(
          leading: const CircleAvatar(child: Icon(Icons.playlist_play)),
          title: Text(p.name),
          subtitle: Text('${p.trackCount} tracks'),
          trailing: IconButton(
            icon: const Icon(Icons.play_arrow),
            onPressed: () => widget.controller.playRemotePlaylist(p.id),
          ),
          onTap: () => _openPlaylist(p),
        );
      },
    );
  }
}
