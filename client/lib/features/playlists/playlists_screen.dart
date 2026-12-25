import 'package:flutter/material.dart';

import '../../core/background_sync_service.dart';
import '../../core/controller.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/track_context_sheet.dart';
import '../player/mini_player.dart';
import '../radio/radio_screen.dart';

class PlaylistsScreen extends StatefulWidget {
  final DropDeckController controller;

  const PlaylistsScreen({super.key, required this.controller});

  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen> {
  List<PlaylistSummary> _playlists = [];
  bool _loading = false;
  bool _initialLoaded = false;
  bool _wasConnected = false;

  @override
  void initState() {
    super.initState();
    _wasConnected = widget.controller.connected;
    widget.controller.addListener(_onControllerChanged);
    _load();
  }

  @override
  void didUpdateWidget(covariant PlaylistsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    _onControllerChanged();
  }

  void _onControllerChanged() {
    final nowConnected = widget.controller.connected;
    if (nowConnected && !_wasConnected) {
      _load(silent: _playlists.isNotEmpty);
    }
    _wasConnected = nowConnected;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    await Future.wait([
      widget.controller.refreshStarredTracks(),
      widget.controller.refreshNewAddedTracks(),
      widget.controller.refreshMostPlayedTracks(),
      widget.controller.refreshRadioFavorites(),
    ]);
    if (!mounted || !widget.controller.connected) {
      if (mounted) setState(() => _initialLoaded = true);
      return;
    }
    if (!silent) {
      setState(() => _loading = true);
    }
    try {
      final list = await widget.controller.api.listPlaylists();
      if (mounted) setState(() => _playlists = list);
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _initialLoaded = true;
        });
      }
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
        builder: (_) => _DynamicPlaylistDetailPage(
          controller: widget.controller,
          title: 'Starred',
          emptyMessage: 'No starred songs yet. Tap the star icon during playback!',
          downloadTooltip: 'Download starred',
          downloadNoun: 'starred',
          tracksBuilder: (c) => c.starredPlaylistTracks,
          onPlayAt: (c, index) => c.playStarredPlaylist(startIndex: index),
          showUnstarButton: true,
        ),
      ),
    );
  }

  void _openNewAddedPlaylist() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _DynamicPlaylistDetailPage(
          controller: widget.controller,
          title: 'New added',
          emptyMessage: 'No recently added tracks yet.',
          downloadTooltip: 'Download new added',
          downloadNoun: 'new added',
          tracksBuilder: (c) => c.newAddedPlaylistTracks,
          onPlayAt: (c, index) => c.playNewAddedPlaylist(startIndex: index),
        ),
      ),
    );
  }

  void _openMostPlayedPlaylist() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _DynamicPlaylistDetailPage(
          controller: widget.controller,
          title: 'Most played',
          emptyMessage: 'No played tracks yet. Play some songs to build this list!',
          downloadTooltip: 'Download most played',
          downloadNoun: 'most played',
          tracksBuilder: (c) => c.mostPlayedPlaylistTracks,
          onPlayAt: (c, index) => c.playMostPlayedPlaylist(startIndex: index),
          showPlayCount: true,
        ),
      ),
    );
  }

  void _openFavouriteRadioPlaylist() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _FavouriteRadioDetailPage(
          controller: widget.controller,
          onPlayAt: _playFavoriteRadio,
          onSearchRadio: _openRadioSearch,
        ),
      ),
    );
  }

  void _openRadioSearch() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AnimatedBuilder(
          animation: widget.controller,
          builder: (context, _) {
            final hasPlayer = widget.controller.playerState.currentTrack != null ||
                widget.controller.playerState.queue.isNotEmpty;
            return Scaffold(
              appBar: AppBar(title: const Text('Internet Radio')),
              body: RadioScreen(controller: widget.controller),
              bottomNavigationBar: hasPlayer
                  ? SafeArea(
                      top: false,
                      child: MiniPlayerBar(controller: widget.controller),
                    )
                  : null,
            );
          },
        ),
      ),
    );
  }

  Future<void> _downloadPlaylist(PlaylistSummary summary) async {
    final c = widget.controller;
    if (!c.connected) return;
    try {
      final detail = await c.api.getPlaylist(summary.id);
      if (!mounted) return;
      final res = await c.downloadTracks(detail.tracks);
      if (!mounted) return;
      final String msg;
      if (res.error != null && res.error!.isNotEmpty) {
        msg = res.error!;
      } else if (res.queued == 0 && res.alreadyLocal > 0) {
        msg = 'All tracks in "${summary.name}" are already on this device.';
      } else if (res.queued == 0) {
        msg = 'Playlist "${summary.name}" has no downloadable tracks.';
      } else {
        final noun = res.queued == 1 ? 'track' : 'tracks';
        final skipped = res.alreadyLocal > 0
            ? ' (${res.alreadyLocal} already on device)'
            : '';
        msg = 'Downloading ${res.queued} $noun from "${summary.name}"$skipped';
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Download failed: $e')),
        );
      }
    }
  }

  Future<void> _playFavoriteRadio(int index) async {
    try {
      await widget.controller.playRadioFavoriteAt(index);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to play radio: $e')),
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
        final starred = c.starredPlaylistTracks;
        final newAdded = c.newAddedPlaylistTracks;
        final mostPlayed = c.mostPlayedPlaylistTracks;
        final radioFavs = c.radioFavorites;

        return Scaffold(
          appBar: AppBar(
            title: const Text('My Playlists'),
          ),
          body: _loading && !_initialLoaded
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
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
                      if (c.connected) ...[
                        ListTile(
                          leading: CircleAvatar(
                            backgroundColor: Colors.tealAccent.withAlpha(40),
                            child: const Icon(Icons.schedule, color: Colors.tealAccent),
                          ),
                          title: const Text('New added'),
                          subtitle: Text('Dynamic • ${newAdded.length} tracks'),
                          trailing: IconButton(
                            icon: const Icon(Icons.play_arrow),
                            onPressed: newAdded.isEmpty ? null : () => c.playNewAddedPlaylist(),
                          ),
                          onTap: _openNewAddedPlaylist,
                        ),
                        ListTile(
                          leading: CircleAvatar(
                            backgroundColor: Colors.deepOrangeAccent.withAlpha(45),
                            child: const Icon(Icons.trending_up, color: Colors.deepOrangeAccent),
                          ),
                          title: const Text('Most played'),
                          subtitle: Text('Dynamic • ${mostPlayed.length} tracks'),
                          trailing: IconButton(
                            icon: const Icon(Icons.play_arrow),
                            onPressed: mostPlayed.isEmpty ? null : () => c.playMostPlayedPlaylist(),
                          ),
                          onTap: _openMostPlayedPlaylist,
                        ),
                      ],
                      if (c.hasRemoteConnection || radioFavs.isNotEmpty)
                        ListTile(
                          leading: CircleAvatar(
                            backgroundColor: Colors.pinkAccent.withAlpha(45),
                            child: const Icon(Icons.radio, color: Colors.pinkAccent),
                          ),
                          title: const Text('Favourite Radio'),
                          subtitle: Text(
                            'Dynamic • ${radioFavs.length} ${radioFavs.length == 1 ? 'station' : 'stations'}',
                          ),
                          trailing: IconButton(
                            tooltip: 'Play favourite radio',
                            icon: const Icon(Icons.play_arrow),
                            onPressed: radioFavs.isEmpty ? null : () => _playFavoriteRadio(0),
                          ),
                          onTap: _openFavouriteRadioPlaylist,
                        ),
                      const Divider(height: 1),
                      if (!c.hasRemoteConnection && _playlists.isEmpty)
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
                                  tooltip: 'Download playlist',
                                  icon: const Icon(Icons.download_outlined),
                                  onPressed: () => _downloadPlaylist(pl),
                                ),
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
                ),
          floatingActionButton: c.connected
              ? FloatingActionButton(
                  onPressed: _createPlaylist,
                  child: const Icon(Icons.add),
                )
              : null,
        );
      },
    );
  }
}

Widget _buildPlaylistTrackCover(
  BuildContext context,
  DropDeckController controller,
  Track t, {
  required bool isCurrent,
  required VoidCallback onPlay,
}) {
  final localMatch = controller.localTrackForSha(t.sha256) ??
      (!controller.connected
          ? controller.localTracks.where((lt) => lt.filePath == t.sha256).firstOrNull
          : null);
  final art = localMatch != null
      ? CoverArtWidget.local(
          filePath: localMatch.filePath,
          api: controller.connected ? controller.api : null,
          remoteSha256: controller.connected ? t.sha256 : null,
          size: 44,
          borderRadius: 6,
          fallbackIcon: Icons.music_note,
        )
      : CoverArtWidget.remote(
          api: controller.api,
          sha256: t.sha256,
          size: 44,
          borderRadius: 6,
          fallbackIcon: Icons.music_note,
        );
  return Tooltip(
    message: 'Play from here',
    child: InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onPlay,
      child: Stack(
        alignment: Alignment.center,
        children: [
          art,
          if (isCurrent)
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Icon(
                Icons.play_arrow,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
        ],
      ),
    ),
  );
}

class _DynamicPlaylistDetailPage extends StatelessWidget {
  final DropDeckController controller;
  final String title;
  final String emptyMessage;
  final String downloadTooltip;
  final String downloadNoun;
  final List<Track> Function(DropDeckController) tracksBuilder;
  final Future<void> Function(DropDeckController, int index) onPlayAt;
  final bool showUnstarButton;
  final bool showPlayCount;

  const _DynamicPlaylistDetailPage({
    required this.controller,
    required this.title,
    required this.emptyMessage,
    required this.downloadTooltip,
    required this.downloadNoun,
    required this.tracksBuilder,
    required this.onPlayAt,
    this.showUnstarButton = false,
    this.showPlayCount = false,
  });

  Future<void> _queueTrack(
    BuildContext context,
    Track track,
    LocalTrack? localMatch, {
    required bool playNext,
  }) async {
    try {
      if (localMatch != null) {
        await controller.queueLocalTrack(localMatch, playNext: playNext);
      } else {
        await controller.queueRemoteTrack(track, playNext: playNext);
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              playNext ? 'Queued "${track.title}" next' : 'Added "${track.title}" to queue',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Queue failed: $e')),
        );
      }
    }
  }

  Future<void> _openTrackMenu(BuildContext context, Track t, int index) async {
    final localMatch = !controller.connected
        ? controller.localTracks.where((lt) => lt.filePath == t.sha256).firstOrNull
        : null;
    final canQueue = localMatch != null || controller.connected;
    final canAddPlaylist = controller.connected &&
        (localMatch != null ? BackgroundSyncService.isSyncable(localMatch) : !t.isCdTrack);

    await showTrackContextSheet(
      context,
      controller: controller,
      localTrack: localMatch,
      remoteTrack: localMatch == null ? t : null,
      onPlay: () => onPlayAt(controller, index),
      onPlayNext: canQueue
          ? () => _queueTrack(context, t, localMatch, playNext: true)
          : null,
      onAddToQueue: canQueue
          ? () => _queueTrack(context, t, localMatch, playNext: false)
          : null,
      onAddToPlaylist: canAddPlaylist
          ? () => showAddToPlaylistDialog(
                context,
                controller,
                localTrack: localMatch,
                remoteTrack: localMatch == null ? t : null,
              )
          : null,
    );
  }

  Future<void> _downloadTracks(
    BuildContext context,
    List<Track> tracks,
  ) async {
    final res = await controller.downloadTracks(tracks);
    if (!context.mounted) return;
    final String msg;
    if (res.error != null && res.error!.isNotEmpty) {
      msg = res.error!;
    } else if (res.queued == 0 && res.alreadyLocal > 0) {
      msg = 'All $downloadNoun tracks are already on this device.';
    } else if (res.queued == 0) {
      msg = 'No $downloadNoun tracks to download.';
    } else {
      final noun = res.queued == 1 ? 'track' : 'tracks';
      final skipped = res.alreadyLocal > 0
          ? ' (${res.alreadyLocal} already on device)'
          : '';
      msg = 'Downloading ${res.queued} $downloadNoun $noun$skipped';
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _subtitleFor(Track t) {
    final base = '${t.artist} • ${t.album}';
    if (!showPlayCount || t.playCount <= 0) return base;
    final label = t.playCount == 1 ? '1 play' : '${t.playCount} plays';
    return '$base • $label';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final tracks = tracksBuilder(controller);
        final hasPlayer = controller.playerState.currentTrack != null ||
            controller.playerState.queue.isNotEmpty;
        final canDownload = controller.connected &&
            tracks.any(
              (t) =>
                  !t.isCdTrack &&
                  !t.isRadioTrack &&
                  !controller.isTrackDownloaded(t.sha256),
            );
        return Scaffold(
          appBar: AppBar(
            title: Text(title),
            actions: [
              if (controller.connected)
                IconButton(
                  tooltip: downloadTooltip,
                  icon: const Icon(Icons.download_outlined),
                  onPressed:
                      canDownload ? () => _downloadTracks(context, tracks) : null,
                ),
              FilledButton.icon(
                onPressed: tracks.isEmpty ? null : () => onPlayAt(controller, 0),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Play All'),
              ),
              const SizedBox(width: 12),
            ],
          ),
          body: tracks.isEmpty
              ? Center(child: Text(emptyMessage))
              : ListView.builder(
                  itemCount: tracks.length,
                  itemBuilder: (context, index) {
                    final t = tracks[index];
                    final current = controller.playerState.currentTrack;
                    final isCurrent = current != null && current.sha256 == t.sha256;
                    return ListTile(
                      leading: _buildPlaylistTrackCover(
                        context,
                        controller,
                        t,
                        isCurrent: isCurrent,
                        onPlay: () => onPlayAt(controller, index),
                      ),
                      title: Text(
                        t.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: isCurrent
                            ? TextStyle(
                                color: Theme.of(context).colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              )
                            : null,
                      ),
                      subtitle: Text(_subtitleFor(t), maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (showUnstarButton)
                            IconButton(
                              tooltip: 'Unstar song',
                              icon: const Icon(Icons.star, color: Colors.amber),
                              onPressed: () => controller.toggleTrackStar(t),
                            ),
                          IconButton(
                            tooltip: 'Track options',
                            icon: const Icon(Icons.more_vert),
                            onPressed: () => _openTrackMenu(context, t, index),
                          ),
                        ],
                      ),
                      onTap: () => onPlayAt(controller, index),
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

class _FavouriteRadioDetailPage extends StatelessWidget {
  final DropDeckController controller;
  final Future<void> Function(int index) onPlayAt;
  final VoidCallback onSearchRadio;

  const _FavouriteRadioDetailPage({
    required this.controller,
    required this.onPlayAt,
    required this.onSearchRadio,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final radioFavs = controller.radioFavorites;
        final current = controller.playerState.currentTrack;
        final hasPlayer = current != null || controller.playerState.queue.isNotEmpty;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Favourite Radio'),
            actions: [
              IconButton(
                tooltip: 'Search Radio',
                icon: const Icon(Icons.search),
                onPressed: onSearchRadio,
              ),
              FilledButton.icon(
                onPressed: radioFavs.isEmpty ? null : () => onPlayAt(0),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Play All'),
              ),
              const SizedBox(width: 12),
            ],
          ),
          body: radioFavs.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('No favourite radio stations yet'),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: onSearchRadio,
                        icon: const Icon(Icons.search),
                        label: const Text('Search Radio'),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  itemCount: radioFavs.length,
                  itemBuilder: (context, i) {
                    final station = radioFavs[i];
                    final isCurrent = !controller.isLocalActive &&
                        current != null &&
                        current.sha256 == 'radio:${station.stationUuid}';

                    return ListTile(
                      leading: CoverArtWidget.remote(
                        api: controller.api,
                        sha256: station.favicon.isNotEmpty
                            ? 'radio:${station.stationUuid}'
                            : '',
                        size: 40,
                        borderRadius: 8,
                        fallbackIcon: Icons.radio,
                      ),
                      title: Text(
                        station.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: isCurrent
                            ? TextStyle(
                                color: Theme.of(context).colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              )
                            : null,
                      ),
                      subtitle: Text(
                        station.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Play radio station',
                            icon: Icon(
                              isCurrent ? Icons.play_circle_filled : Icons.play_arrow,
                              color: isCurrent
                                  ? Theme.of(context).colorScheme.primary
                                  : null,
                            ),
                            onPressed: () => onPlayAt(i),
                          ),
                          IconButton(
                            tooltip: 'Remove from favourite radio',
                            icon: const Icon(Icons.favorite, color: Colors.pinkAccent),
                            onPressed: () => controller.toggleRadioFavorite(station),
                          ),
                        ],
                      ),
                      onTap: () => onPlayAt(i),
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

  Future<void> _queueTrack(Track t, {required bool playNext}) async {
    try {
      await widget.controller.queueRemoteTrack(t, playNext: playNext);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(playNext ? 'Queued "${t.title}" next' : 'Added "${t.title}" to queue'),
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

  Future<void> _downloadPlaylist() async {
    final res = await widget.controller.downloadTracks(_detail.tracks);
    if (!mounted) return;
    final String msg;
    if (res.error != null && res.error!.isNotEmpty) {
      msg = res.error!;
    } else if (res.queued == 0 && res.alreadyLocal > 0) {
      msg = 'All tracks in "${_detail.name}" are already on this device.';
    } else if (res.queued == 0) {
      msg = 'No tracks to download.';
    } else {
      final noun = res.queued == 1 ? 'track' : 'tracks';
      final skipped = res.alreadyLocal > 0
          ? ' (${res.alreadyLocal} already on device)'
          : '';
      msg = 'Downloading ${res.queued} $noun$skipped';
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openTrackMenu(Track t, int index) async {
    await showTrackContextSheet(
      context,
      controller: widget.controller,
      localTrack: widget.controller.localTrackForSha(t.sha256),
      remoteTrack: t,
      onPlay: () => widget.controller.playRemotePlaylist(
        _detail.id,
        startIndex: index,
      ),
      onPlayNext: () => _queueTrack(t, playNext: true),
      onAddToQueue: () => _queueTrack(t, playNext: false),
      onAddToPlaylist: () => showAddToPlaylistDialog(
        context,
        widget.controller,
        remoteTrack: t,
      ),
      onRemoveFromPlaylist: () => _removeTrackAt(index),
    );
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
        final dl = widget.controller.downloadService;
        final activeDl = dl.activeItem;
        final canDownload = widget.controller.connected &&
            _detail.tracks.any(
              (t) =>
                  !t.isCdTrack &&
                  !t.isRadioTrack &&
                  !widget.controller.isTrackDownloaded(t.sha256),
            );
        return Scaffold(
          appBar: AppBar(
            title: Text(_detail.name),
            actions: [
              if (widget.controller.connected)
                IconButton(
                  tooltip: 'Download playlist',
                  icon: const Icon(Icons.download_outlined),
                  onPressed: canDownload ? _downloadPlaylist : null,
                ),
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
          body: Column(
            children: [
              if (dl.isDownloading && activeDl != null) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 8, 4),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Downloading: ${activeDl.track.title}',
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
                ),
                LinearProgressIndicator(
                  value: activeDl.progress > 0
                      ? activeDl.progress.clamp(0.0, 1.0)
                      : null,
                  minHeight: 2,
                ),
              ],
              Expanded(
                child: _detail.tracks.isEmpty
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
                            leading: _buildPlaylistTrackCover(
                              context,
                              widget.controller,
                              t,
                              isCurrent: isCurrent,
                              onPlay: () => widget.controller.playRemotePlaylist(
                                _detail.id,
                                startIndex: index,
                              ),
                            ),
                            title: Text(
                              t.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: isCurrent
                                  ? TextStyle(
                                      color: Theme.of(context).colorScheme.primary,
                                      fontWeight: FontWeight.w600,
                                    )
                                  : null,
                            ),
                            subtitle: Text('${t.artist} • ${t.album}'),
                            onTap: () => widget.controller.playRemotePlaylist(
                              _detail.id,
                              startIndex: index,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Track options',
                                  icon: const Icon(Icons.more_vert),
                                  onPressed: () => _openTrackMenu(t, index),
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
              ),
            ],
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
