import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';
import 'lyrics_view.dart';

class NowPlayingScreen extends StatefulWidget {
  static const String defaultCoverHeroTag = 'now-playing-cover';

  final DropDeckController controller;
  final String coverHeroTag;

  const NowPlayingScreen({
    super.key,
    required this.controller,
    this.coverHeroTag = defaultCoverHeroTag,
  });

  static Route<void> route(
    DropDeckController controller, {
    String? coverHeroTag,
  }) {
    return PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 340),
      reverseTransitionDuration: const Duration(milliseconds: 280),
      pageBuilder: (_, __, ___) => NowPlayingScreen(
        controller: controller,
        coverHeroTag: coverHeroTag ?? defaultCoverHeroTag,
      ),
      transitionsBuilder: (_, animation, __, child) {
        final slide = Tween<Offset>(
          begin: const Offset(0, 1),
          end: Offset.zero,
        ).animate(CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        ));
        return SlideTransition(position: slide, child: child);
      },
    );
  }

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
        final isRadio = !widget.controller.isLocalActive && (track?.isRadioTrack == true);
        final maxMs = st.durationMs > 0 ? st.durationMs.toDouble() : 1.0;
        final effectivePos = _effectivePositionMs(st);
        final posMs = (_draggingPositionMs ?? effectivePos.toDouble()).clamp(0.0, maxMs);
        final vol = (_draggingVolume ?? st.volume).clamp(0.0, 1.0);

        final sourceIcon = widget.controller.isLocalActive
            ? Icons.smartphone
            : (track?.isCdTrack == true
                ? Icons.album
                : (isRadio ? Icons.radio : Icons.speaker));
        final sourceLabel = widget.controller.isLocalActive
            ? 'Local'
            : (track?.isCdTrack == true ? 'CD' : (isRadio ? 'Radio' : 'Remote'));

        final localRemoteSha = (track != null && widget.controller.isLocalActive && widget.controller.connected)
            ? widget.controller.localShaByPath[track.sha256]
            : null;
        final backdrop = track == null
            ? const AmbientCoverBackdrop.empty()
            : (widget.controller.isLocalActive
                ? AmbientCoverBackdrop.local(
                    filePath: track.sha256,
                    api: widget.controller.connected ? widget.controller.api : null,
                    remoteSha256: localRemoteSha,
                  )
                : AmbientCoverBackdrop.remote(
                    api: widget.controller.api,
                    sha256: track.sha256,
                  ));

        return Scaffold(
          extendBodyBehindAppBar: true,
          backgroundColor: const Color(0xFF0E0F14),
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            surfaceTintColor: Colors.transparent,
            leading: IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.keyboard_arrow_down, size: 30),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            actions: [
              if (track != null && !isRadio)
                IconButton(
                  tooltip: _showLyrics ? 'Show cover art' : 'Show lyrics',
                  icon: Icon(
                    _showLyrics ? Icons.lyrics : Icons.lyrics_outlined,
                    color: _showLyrics ? Theme.of(context).colorScheme.primary : Colors.white70,
                  ),
                  onPressed: _toggleLyrics,
                ),
              if (track != null && isRadio)
                IconButton(
                  tooltip: widget.controller.isRadioStationFavorite(track.radioStationUuid)
                      ? 'Remove from favourite radio'
                      : 'Add to favourite radio',
                  icon: Icon(
                    widget.controller.isRadioStationFavorite(track.radioStationUuid)
                        ? Icons.favorite
                        : Icons.favorite_border,
                    color: widget.controller.isRadioStationFavorite(track.radioStationUuid)
                        ? Colors.pinkAccent
                        : Colors.white70,
                  ),
                  onPressed: () async {
                    try {
                      await widget.controller.togglePlayingRadioFavorite(track);
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('$e')),
                        );
                      }
                    }
                  },
                )
              else if (track != null && !track.isCdTrack)
                IconButton(
                  tooltip: widget.controller.isTrackStarred(track) ? 'Unstar song' : 'Star song',
                  icon: Icon(
                    widget.controller.isTrackStarred(track) ? Icons.star : Icons.star_border,
                    color: widget.controller.isTrackStarred(track) ? Colors.amber : Colors.white70,
                  ),
                  onPressed: () => widget.controller.toggleTrackStar(track),
                ),
              IconButton(
                tooltip: !widget.controller.connected
                    ? 'Audio Optimize (Server playback only)'
                    : widget.controller.remotePlayerState.optimize
                        ? 'Audio Optimize: On (${widget.controller.remotePlayerState.eqPreset})'
                        : 'Audio Optimize: Off (Bit-perfect)',
                icon: Icon(
                  Icons.auto_fix_high,
                  color: widget.controller.connected && widget.controller.remotePlayerState.optimize
                      ? Theme.of(context).colorScheme.primary
                      : Colors.white54,
                ),
                onPressed: widget.controller.connected
                    ? () => widget.controller.setOptimize(
                          !widget.controller.remotePlayerState.optimize,
                        )
                    : null,
              ),
              IconButton(
                tooltip: widget.controller.connected
                    ? 'Equalizer preset: ${widget.controller.remotePlayerState.eqPreset}'
                    : 'Equalizer (Server playback only)',
                icon: Icon(
                  Icons.equalizer,
                  color: widget.controller.connected && widget.controller.remotePlayerState.optimize
                      ? Theme.of(context).colorScheme.primary
                      : Colors.white54,
                ),
                onPressed: widget.controller.connected
                    ? () => _showEQPresetSheet(context)
                    : null,
              ),
              IconButton(
                tooltip: widget.controller.gapless ? 'Gapless: On' : 'Gapless: Off',
                icon: Icon(
                  Icons.waves,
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
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(child: backdrop),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, kToolbarHeight + 4, 20, 16),
                  child: Column(
                    children: [
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 250),
                          child: _showLyrics && track != null && !isRadio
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
                              : LayoutBuilder(
                                  key: ValueKey('cover:${track?.sha256 ?? ''}'),
                                  builder: (context, constraints) {
                                    final available = math.min(
                                      constraints.maxWidth,
                                      constraints.maxHeight,
                                    );
                                    final artSize = available.clamp(0.0, 480.0);
                                    return Center(
                                      child: GestureDetector(
                                        onTap: track != null && !isRadio ? _toggleLyrics : null,
                                        onVerticalDragEnd: (details) {
                                          if ((details.primaryVelocity ?? 0) > 450) {
                                            Navigator.of(context).maybePop();
                                          }
                                        },
                                        child: Container(
                                          width: artSize,
                                          height: artSize,
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(24),
                                            boxShadow: [
                                              BoxShadow(
                                                color: Colors.black.withAlpha(115),
                                                blurRadius: 28,
                                                offset: const Offset(0, 12),
                                              ),
                                            ],
                                          ),
                                          child: track != null
                                              ? Hero(
                                                  tag: widget.coverHeroTag,
                                                  child: widget.controller.isLocalActive
                                                      ? CoverArtWidget.local(
                                                          filePath: track.sha256,
                                                          api: widget.controller.connected
                                                              ? widget.controller.api
                                                              : null,
                                                          remoteSha256: localRemoteSha,
                                                          size: artSize,
                                                          borderRadius: 24,
                                                          fallbackIcon: Icons.album,
                                                          expand: true,
                                                        )
                                                      : CoverArtWidget.remote(
                                                          api: widget.controller.api,
                                                          sha256: track.sha256,
                                                          size: artSize,
                                                          borderRadius: 24,
                                                          fallbackIcon: isRadio ? Icons.radio : Icons.album,
                                                          expand: true,
                                                        ),
                                                )
                                              : Container(
                                                  decoration: BoxDecoration(
                                                    color: const Color(0xFF1F2233),
                                                    borderRadius: BorderRadius.circular(24),
                                                  ),
                                                  alignment: Alignment.center,
                                                  child: Icon(
                                                    Icons.album,
                                                    size: (artSize * 0.45).clamp(24.0, 140.0),
                                                    color: Colors.white70,
                                                  ),
                                                ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.white.withAlpha(20),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(sourceIcon, size: 13, color: Colors.white70),
                            const SizedBox(width: 5),
                            Text(
                              sourceLabel,
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(color: Colors.white70),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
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
                      const SizedBox(height: 12),
                      if (isRadio)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                                decoration: BoxDecoration(
                                  color: Colors.redAccent.withAlpha(45),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: Colors.redAccent.withAlpha(160)),
                                ),
                                child: Text(
                                  st.isPlaying ? 'LIVE' : st.status.toUpperCase(),
                                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                        color: Colors.redAccent,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 1.0,
                                      ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Text(
                                formatDurationMs(effectivePos),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        )
                      else ...[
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
                      ],
                      const SizedBox(height: 10),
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
                      const SizedBox(height: 10),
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
              ),
            ],
          ),
        );
      },
    );
  }

  void _showEQPresetSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetCtx) => _EQModalSheet(controller: widget.controller),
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
                            leading: Icon(
                              isCurrent
                                  ? Icons.equalizer
                                  : (t.isRadioTrack ? Icons.radio : Icons.music_note),
                            ),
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

class _EQModalSheet extends StatefulWidget {
  final DropDeckController controller;

  const _EQModalSheet({required this.controller});

  @override
  State<_EQModalSheet> createState() => _EQModalSheetState();
}

class _EQModalSheetState extends State<_EQModalSheet> {
  static const _presets = <(String, String)>[
    ('auto', 'Auto'),
    ('rock', 'Rock'),
    ('bass', 'Bass'),
    ('vocal', 'Vocal'),
    ('jazz', 'Jazz'),
    ('flat', 'Flat'),
    ('custom', 'Custom'),
  ];

  late EQBands _bands;
  late String _preset;
  late bool _optimizeOn;

  @override
  void initState() {
    super.initState();
    final st = widget.controller.remotePlayerState;
    _optimizeOn = st.optimize;
    _preset = st.eqPreset;
    _bands = EQBands.forPreset(st.eqPreset, custom: st.eqBands);
  }

  String _formatDb(double val) {
    final rounded = (val * 2).round() / 2;
    if (rounded == 0) return '0.0 dB';
    final sign = rounded > 0 ? '+' : '';
    return '$sign${rounded.toStringAsFixed(1)} dB';
  }

  void _selectOff() {
    setState(() => _optimizeOn = false);
    widget.controller.setOptimize(false);
  }

  void _selectPreset(String id) {
    setState(() {
      _optimizeOn = true;
      _preset = id;
      _bands = EQBands.forPreset(id, custom: widget.controller.remotePlayerState.eqBands);
    });
    if (id == 'custom') {
      widget.controller.setEQBands(_bands, enableOptimize: true);
    } else {
      widget.controller.setEQPreset(id, enableOptimize: true);
    }
  }

  void _updateBand(EQBands next, {bool commit = false}) {
    setState(() {
      _optimizeOn = true;
      _preset = 'custom';
      _bands = next;
    });
    if (commit) {
      widget.controller.setEQBands(next, enableOptimize: true);
    }
  }

  Widget _buildSlider({
    required String label,
    required String freq,
    required double value,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 82,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.bodyMedium),
                Text(
                  freq,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.white60,
                      ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Slider(
              min: -6.0,
              max: 6.0,
              divisions: 24,
              value: value.clamp(-6.0, 6.0),
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
          SizedBox(
            width: 62,
            child: Text(
              _formatDb(value),
              textAlign: TextAlign.right,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: _optimizeOn ? Colors.white : Colors.white54,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.equalizer, size: 22),
                const SizedBox(width: 10),
                Text('Equalizer', style: theme.textTheme.titleMedium),
                const Spacer(),
                if (_optimizeOn && _preset == 'custom')
                  TextButton(
                    onPressed: () => _updateBand(const EQBands(), commit: true),
                    child: const Text('Reset'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('Off'),
                  selected: !_optimizeOn,
                  onSelected: (_) => _selectOff(),
                ),
                for (final (id, label) in _presets)
                  ChoiceChip(
                    label: Text(label),
                    selected: _optimizeOn && _preset == id,
                    onSelected: (_) => _selectPreset(id),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            _buildSlider(
              label: 'Bass',
              freq: '95 Hz',
              value: _bands.lowDb,
              onChanged: (v) => _updateBand(_bands.copyWith(lowDb: v)),
              onChangeEnd: (v) => _updateBand(_bands.copyWith(lowDb: v), commit: true),
            ),
            _buildSlider(
              label: 'Low-Mid',
              freq: '350 Hz',
              value: _bands.mudDb,
              onChanged: (v) => _updateBand(_bands.copyWith(mudDb: v)),
              onChangeEnd: (v) => _updateBand(_bands.copyWith(mudDb: v), commit: true),
            ),
            _buildSlider(
              label: 'Presence',
              freq: '3.2 kHz',
              value: _bands.presenceDb,
              onChanged: (v) => _updateBand(_bands.copyWith(presenceDb: v)),
              onChangeEnd: (v) => _updateBand(_bands.copyWith(presenceDb: v), commit: true),
            ),
            _buildSlider(
              label: 'Air',
              freq: '9.5 kHz',
              value: _bands.highDb,
              onChanged: (v) => _updateBand(_bands.copyWith(highDb: v)),
              onChangeEnd: (v) => _updateBand(_bands.copyWith(highDb: v), commit: true),
            ),
          ],
        ),
      ),
    );
  }
}
