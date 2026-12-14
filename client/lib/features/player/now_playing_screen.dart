import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';
import 'lyrics_view.dart';

class NowPlayingScreen extends StatefulWidget {
  final DropDeckController controller;

  const NowPlayingScreen({super.key, required this.controller});

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  double? _draggingPositionMs;
  double? _draggingVolume;

  bool _showLyrics = false;
  String? _loadedTrackKey;
  TrackLyrics? _lyrics;
  bool _loadingLyrics = false;

  int _anchorPosMs = 0;
  DateTime _anchorTime = DateTime.now();
  String? _anchorTrackKey;
  Timer? _syncTimer;

  @override
  void initState() {
    super.initState();
    _syncAnchorFromController();
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant NowPlayingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _syncAnchorFromController();
      widget.controller.addListener(_onControllerChanged);
      _updateSyncTimer();
    }
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _syncAnchorFromController() {
    final st = widget.controller.playerState;
    _anchorPosMs = st.positionMs;
    _anchorTime = DateTime.now();
    _anchorTrackKey = st.currentTrack?.sha256;
  }

  void _onControllerChanged() {
    _syncAnchorFromController();
    _updateSyncTimer();
    final track = widget.controller.playerState.currentTrack;
    if (_showLyrics && track != null && track.sha256 != _loadedTrackKey) {
      _loadLyrics(track);
    } else if (_showLyrics && track == null && _loadedTrackKey != null) {
      if (mounted) {
        setState(() {
          _loadedTrackKey = null;
          _lyrics = null;
          _loadingLyrics = false;
        });
      }
    }
  }

  void _updateSyncTimer() {
    final st = widget.controller.playerState;
    final shouldTick = _showLyrics && st.isPlaying && !widget.controller.isLocalActive;
    if (shouldTick) {
      _syncTimer ??= Timer.periodic(const Duration(milliseconds: 150), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _syncTimer?.cancel();
      _syncTimer = null;
    }
  }

  void _toggleLyrics() {
    setState(() => _showLyrics = !_showLyrics);
    _updateSyncTimer();
    final track = widget.controller.playerState.currentTrack;
    if (_showLyrics && track != null && track.sha256 != _loadedTrackKey) {
      _loadLyrics(track);
    }
  }

  Future<void> _loadLyrics(Track track, {bool refresh = false}) async {
    final key = track.sha256;
    if (mounted) {
      setState(() {
        _loadedTrackKey = key;
        _loadingLyrics = true;
      });
    }
    final res = await widget.controller.fetchLyricsForTrack(track, refresh: refresh);
    if (!mounted) return;
    if (widget.controller.playerState.currentTrack?.sha256 != key) return;
    setState(() {
      _lyrics = res;
      _loadingLyrics = false;
    });
  }

  int _effectivePositionMs(PlayerState st) {
    if (_draggingPositionMs != null) {
      return _draggingPositionMs!.toInt();
    }
    final trackKey = st.currentTrack?.sha256;
    if (!widget.controller.isLocalActive && st.isPlaying && trackKey == _anchorTrackKey) {
      final elapsed = DateTime.now().difference(_anchorTime).inMilliseconds;
      final raw = _anchorPosMs + (elapsed > 0 ? elapsed : 0);
      if (st.durationMs > 0) {
        return raw.clamp(0, st.durationMs);
      }
      return raw;
    }
    return st.positionMs;
  }

  String _nextRepeat(String current) {
    switch (current) {
      case 'off':
        return 'all';
      case 'all':
        return 'one';
      default:
        return 'off';
    }
  }

  IconData _repeatIcon(String mode) {
    if (mode == 'one') return Icons.repeat_one;
    return Icons.repeat;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final st = widget.controller.playerState;
        final track = st.currentTrack;
        final maxMs = st.durationMs > 0 ? st.durationMs.toDouble() : 1.0;
        final effectivePos = _effectivePositionMs(st);
        final posMs = (_draggingPositionMs ?? effectivePos.toDouble()).clamp(0.0, maxMs);
        final vol = (_draggingVolume ?? st.volume).clamp(0.0, 1.0);

        return Scaffold(
          appBar: AppBar(
            title: Text(
              widget.controller.isLocalActive
                  ? 'Now Playing (Local)'
                  : (track?.isCdTrack == true ? 'Now Playing (CD)' : 'Now Playing (Remote)'),
            ),
            actions: [
              if (track != null)
                IconButton(
                  tooltip: _showLyrics ? 'Show cover art' : 'Show lyrics',
                  icon: Icon(
                    _showLyrics ? Icons.lyrics : Icons.lyrics_outlined,
                    color: _showLyrics ? Theme.of(context).colorScheme.primary : Colors.white70,
                  ),
                  onPressed: _toggleLyrics,
                ),
              if (track != null && !track.isCdTrack)
                IconButton(
                  tooltip: widget.controller.isTrackStarred(track) ? 'Unstar song' : 'Star song',
                  icon: Icon(
                    widget.controller.isTrackStarred(track) ? Icons.star : Icons.star_border,
                    color: widget.controller.isTrackStarred(track) ? Colors.amber : Colors.white70,
                  ),
                  onPressed: () => widget.controller.toggleTrackStar(track),
                ),
              IconButton(
                tooltip: widget.controller.gapless ? 'Gapless: On' : 'Gapless: Off',
                icon: Icon(
                  Icons.all_inclusive,
                  color: widget.controller.gapless
                      ? Theme.of(context).colorScheme.primary
                      : Colors.white54,
                ),
                onPressed: () => widget.controller.setGapless(!widget.controller.gapless),
              ),
              IconButton(
                icon: const Icon(Icons.queue_music),
                onPressed: () => _showQueueSheet(context),
              ),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
            child: Column(
              children: [
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    child: _showLyrics && track != null
                        ? LyricsView(
                            key: ValueKey('lyrics:${track.sha256}'),
                            lyrics: _lyrics,
                            loading: _loadingLyrics,
                            positionMs: effectivePos,
                            onSeek: (ms) {
                              _anchorPosMs = ms;
                              _anchorTime = DateTime.now();
                              widget.controller.seek(ms);
                            },
                            onRefresh: () => _loadLyrics(track, refresh: true),
                          )
                        : Center(
                            key: ValueKey('cover:${track?.sha256 ?? ''}'),
                            child: GestureDetector(
                              onTap: track != null ? _toggleLyrics : null,
                              child: track != null
                                  ? (widget.controller.isLocalActive
                                      ? CoverArtWidget.local(
                                          filePath: track.sha256,
                                          size: 220,
                                          borderRadius: 24,
                                          fallbackIcon: Icons.album,
                                        )
                                      : CoverArtWidget.remote(
                                          api: widget.controller.api,
                                          sha256: track.sha256,
                                          size: 220,
                                          borderRadius: 24,
                                          fallbackIcon: Icons.album,
                                        ))
                                  : Container(
                                      width: 220,
                                      height: 220,
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1F2233),
                                        borderRadius: BorderRadius.circular(24),
                                      ),
                                      child: const Icon(Icons.album, size: 110),
                                    ),
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  track?.title ?? 'Nothing Playing',
                  style: Theme.of(context).textTheme.headlineSmall,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(
                  track != null ? '${track.artist} • ${track.album}' : '',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.white70),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (track != null && track.uploadedBy.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'by ${track.uploadedBy}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54),
                  ),
                ],
                const SizedBox(height: 16),
                Slider(
                  value: posMs,
                  min: 0,
                  max: maxMs,
                  onChanged: (v) => setState(() => _draggingPositionMs = v),
                  onChangeEnd: (v) {
                    final ms = v.toInt();
                    setState(() {
                      _draggingPositionMs = null;
                      _anchorPosMs = ms;
                      _anchorTime = DateTime.now();
                    });
                    widget.controller.seek(ms);
                  },
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(formatDurationMs(posMs.toInt()), style: Theme.of(context).textTheme.bodySmall),
                      Text(formatDurationMs(st.durationMs), style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton(
                      icon: Icon(
                        Icons.shuffle,
                        color: st.shuffle ? Theme.of(context).colorScheme.primary : Colors.white54,
                      ),
                      onPressed: () => widget.controller.setMode(shuffle: !st.shuffle),
                    ),
                    IconButton(
                      iconSize: 36,
                      icon: const Icon(Icons.skip_previous),
                      onPressed: () => widget.controller.previous(),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        shape: const CircleBorder(),
                        padding: const EdgeInsets.all(18),
                      ),
                      onPressed: () => st.isPlaying ? widget.controller.pause() : widget.controller.resume(),
                      child: Icon(st.isPlaying ? Icons.pause : Icons.play_arrow, size: 36),
                    ),
                    IconButton(
                      iconSize: 36,
                      icon: const Icon(Icons.skip_next),
                      onPressed: () => widget.controller.next(),
                    ),
                    IconButton(
                      icon: Icon(
                        _repeatIcon(st.repeat),
                        color: st.repeat != 'off' ? Theme.of(context).colorScheme.primary : Colors.white54,
                      ),
                      onPressed: () => widget.controller.setMode(repeat: _nextRepeat(st.repeat)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Icon(Icons.volume_down),
                    Expanded(
                      child: Slider(
                        value: vol,
                        onChanged: (v) => setState(() => _draggingVolume = v),
                        onChangeEnd: (v) {
                          setState(() => _draggingVolume = null);
                          widget.controller.setVolume(v);
                        },
                      ),
                    ),
                    const Icon(Icons.volume_up),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showQueueSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => AnimatedBuilder(
        animation: widget.controller,
        builder: (ctx, _) {
          final st = widget.controller.playerState;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Row(
                  children: [
                    Text('Playback Queue (${st.queue.length})', style: Theme.of(ctx).textTheme.titleMedium),
                    const Spacer(),
                    TextButton(
                      onPressed: () {
                        widget.controller.queueClear();
                        Navigator.pop(ctx);
                      },
                      child: const Text('Clear'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: st.queue.isEmpty
                    ? const Center(child: Text('Queue is empty'))
                    : ListView.builder(
                        itemCount: st.queue.length,
                        itemBuilder: (_, idx) {
                          final t = st.queue[idx];
                          final isCurrent = idx == st.queueIndex;
                          return ListTile(
                            leading: Icon(isCurrent ? Icons.equalizer : Icons.music_note),
                            title: Text(
                              t.title,
                              style: isCurrent ? TextStyle(color: Theme.of(ctx).colorScheme.primary) : null,
                            ),
                            subtitle: Text('${t.artist} • ${t.album}'),
                            trailing: IconButton(
                              icon: const Icon(Icons.close),
                              onPressed: () => widget.controller.queueRemove(idx),
                            ),
                            onTap: () => widget.controller.playQueueIndex(idx),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}
