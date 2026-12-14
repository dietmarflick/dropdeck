import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/lyrics_parser.dart';
import '../../core/models.dart';

class LyricsView extends StatefulWidget {
  final TrackLyrics? lyrics;
  final bool loading;
  final int positionMs;
  final ValueChanged<int>? onSeek;
  final VoidCallback? onRefresh;

  const LyricsView({
    super.key,
    required this.lyrics,
    required this.loading,
    required this.positionMs,
    this.onSeek,
    this.onRefresh,
  });

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  final ScrollController _scrollController = ScrollController();
  List<LyricLine> _lines = const [];
  List<GlobalKey> _lineKeys = const [];
  int _lastScrolledIndex = -1;
  bool _userScrolling = false;
  Timer? _resumeTimer;

  @override
  void initState() {
    super.initState();
    _parseLyrics();
  }

  @override
  void didUpdateWidget(covariant LyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lyrics?.sha256 != widget.lyrics?.sha256 ||
        oldWidget.lyrics?.syncedLyrics != widget.lyrics?.syncedLyrics) {
      _parseLyrics();
      _lastScrolledIndex = -1;
      _userScrolling = false;
      _resumeTimer?.cancel();
    }

    if (_lines.isNotEmpty && !_userScrolling) {
      final active = LrcParser.activeLineIndex(_lines, widget.positionMs);
      if (active >= 0 && active != _lastScrolledIndex) {
        _lastScrolledIndex = active;
        _scrollToLine(active);
      }
    }
  }

  void _parseLyrics() {
    final synced = widget.lyrics?.syncedLyrics ?? '';
    _lines = LrcParser.parse(synced);
    _lineKeys = List<GlobalKey>.generate(_lines.length, (_) => GlobalKey());
  }

  void _scrollToLine(int index) {
    if (index < 0 || index >= _lineKeys.length) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _userScrolling) return;
      final ctx = _lineKeys[index].currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.42,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _handleUserScroll(UserScrollNotification notification) {
    if (notification.direction == ScrollDirection.idle) return;
    if (!_userScrolling) {
      setState(() => _userScrolling = true);
    }
    _resumeTimer?.cancel();
    _resumeTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      setState(() => _userScrolling = false);
      final active = LrcParser.activeLineIndex(_lines, widget.positionMs);
      if (active >= 0) {
        _lastScrolledIndex = active;
        _scrollToLine(active);
      }
    });
  }

  void _resyncNow() {
    _resumeTimer?.cancel();
    setState(() => _userScrolling = false);
    final active = LrcParser.activeLineIndex(_lines, widget.positionMs);
    if (active >= 0) {
      _lastScrolledIndex = active;
      _scrollToLine(active);
    }
  }

  @override
  void dispose() {
    _resumeTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.loading) {
      return const Center(child: CircularProgressIndicator());
    }

    final lyrics = widget.lyrics;
    if (lyrics == null) {
      return _buildEmptyState(context, 'No lyrics loaded');
    }

    if (_lines.isNotEmpty) {
      return _buildSyncedLyrics(context);
    }

    if (lyrics.hasPlain) {
      return _buildPlainLyrics(context, lyrics.plainLyrics);
    }

    if (lyrics.instrumental) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.music_note, size: 48, color: Colors.white54),
            const SizedBox(height: 12),
            Text(
              'Instrumental track',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white70),
            ),
          ],
        ),
      );
    }

    final msg = lyrics.status == 'error'
        ? 'Could not reach lyrics service'
        : 'No lyrics found for this track';
    return _buildEmptyState(context, msg);
  }

  Widget _buildSyncedLyrics(BuildContext context) {
    final activeIndex = LrcParser.activeLineIndex(_lines, widget.positionMs);
    final primary = Theme.of(context).colorScheme.primary;

    return Stack(
      children: [
        NotificationListener<UserScrollNotification>(
          onNotification: (n) {
            _handleUserScroll(n);
            return false;
          },
          child: SingleChildScrollView(
            controller: _scrollController,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 72),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < _lines.length; i++)
                  _buildSyncedLine(
                    context,
                    index: i,
                    line: _lines[i],
                    isActive: i == activeIndex,
                    isPast: activeIndex >= 0 && i < activeIndex,
                    accentColor: primary,
                  ),
              ],
            ),
          ),
        ),
        if (_userScrolling && activeIndex >= 0)
          Positioned(
            right: 8,
            bottom: 8,
            child: FilledButton.tonalIcon(
              onPressed: _resyncNow,
              icon: const Icon(Icons.my_location, size: 16),
              label: const Text('Sync'),
            ),
          ),
      ],
    );
  }

  Widget _buildSyncedLine(
    BuildContext context, {
    required int index,
    required LyricLine line,
    required bool isActive,
    required bool isPast,
    required Color accentColor,
  }) {
    final style = TextStyle(
      fontSize: isActive ? 20 : 16,
      height: 1.4,
      fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
      color: isActive
          ? Colors.white
          : (isPast ? Colors.white38 : Colors.white60),
    );

    return Container(
      key: _lineKeys[index],
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: isActive
          ? BoxDecoration(
              color: accentColor.withAlpha(32),
              borderRadius: BorderRadius.circular(10),
            )
          : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: widget.onSeek != null ? () => widget.onSeek!(line.timestampMs) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 200),
            style: style,
            textAlign: TextAlign.center,
            child: Text(line.text),
          ),
        ),
      ),
    );
  }

  Widget _buildPlainLyrics(BuildContext context, String text) {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.white10,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              'Unsynced lyrics',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Colors.white60),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            text,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  height: 1.6,
                  color: Colors.white.withAlpha(220),
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, String message) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.lyrics_outlined, size: 48, color: Colors.white38),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.white60),
          ),
          if (widget.onRefresh != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: widget.onRefresh,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ],
      ),
    );
  }
}
