import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../core/api_client.dart';
import '../core/local_tag_reader.dart';

class _CoverCache {
  static const int _maxEntries = 120;
  static final LinkedHashMap<String, Uint8List?> _cache = LinkedHashMap();

  static bool contains(String key) => _cache.containsKey(key);

  static Uint8List? get(String key) {
    final val = _cache.remove(key);
    if (val != null || _cache.containsKey(key)) {
      _cache[key] = val;
    }
    return val;
  }

  static void put(String key, Uint8List? bytes) {
    _cache.remove(key);
    _cache[key] = bytes;
    while (_cache.length > _maxEntries) {
      _cache.remove(_cache.keys.first);
    }
  }
}

/// Displays embedded song/album cover art from either a local audio file or a
/// remote DropDeck server (`/api/tracks/{sha256}/cover`), falling back to [fallbackIcon].
class CoverArtWidget extends StatefulWidget {
  final String? localFilePath;
  final ApiClient? api;
  final String? remoteSha256;
  final String? networkUrl;
  final double size;
  final double borderRadius;
  final IconData fallbackIcon;
  final bool expand;

  const CoverArtWidget.local({
    super.key,
    required String filePath,
    this.size = 44,
    this.borderRadius = 8,
    this.fallbackIcon = Icons.music_note,
    this.expand = false,
  })  : localFilePath = filePath,
        api = null,
        remoteSha256 = null,
        networkUrl = null;

  const CoverArtWidget.remote({
    super.key,
    required ApiClient this.api,
    required String sha256,
    this.size = 44,
    this.borderRadius = 8,
    this.fallbackIcon = Icons.music_note,
    this.expand = false,
  })  : localFilePath = null,
        remoteSha256 = sha256,
        networkUrl = null;

  const CoverArtWidget.networkUrl({
    super.key,
    required ApiClient this.api,
    required String url,
    this.size = 44,
    this.borderRadius = 8,
    this.fallbackIcon = Icons.album,
    this.expand = false,
  })  : localFilePath = null,
        remoteSha256 = null,
        networkUrl = url;

  @override
  State<CoverArtWidget> createState() => _CoverArtWidgetState();
}

class _CoverArtWidgetState extends State<CoverArtWidget> {
  Uint8List? _localBytes;
  bool _loadedLocal = false;

  @override
  void initState() {
    super.initState();
    _loadLocalIfNeeded();
  }

  @override
  void didUpdateWidget(covariant CoverArtWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.localFilePath != widget.localFilePath) {
      _localBytes = null;
      _loadedLocal = false;
      _loadLocalIfNeeded();
    }
  }

  Future<void> _loadLocalIfNeeded() async {
    final path = widget.localFilePath;
    if (path == null || path.isEmpty) return;

    if (_CoverCache.contains(path)) {
      _localBytes = _CoverCache.get(path);
      _loadedLocal = true;
      return;
    }

    final bytes = await LocalTagReader.readCoverArt(File(path));
    _CoverCache.put(path, bytes);
    if (mounted && widget.localFilePath == path) {
      setState(() {
        _localBytes = bytes;
        _loadedLocal = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget child;
    final imgDim = widget.expand ? double.infinity : widget.size;

    if (widget.localFilePath != null) {
      if (_loadedLocal && _localBytes != null && _localBytes!.isNotEmpty) {
        child = Image.memory(
          _localBytes!,
          width: imgDim,
          height: imgDim,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _placeholder(context),
        );
      } else {
        child = _placeholder(context);
      }
    } else if (widget.api != null &&
        widget.networkUrl != null &&
        widget.networkUrl!.isNotEmpty) {
      child = Image.network(
        widget.networkUrl!,
        headers: widget.api!.authHeaders,
        width: imgDim,
        height: imgDim,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _placeholder(context),
      );
    } else if (widget.api != null &&
        widget.remoteSha256 != null &&
        widget.remoteSha256!.isNotEmpty) {
      final sha = widget.remoteSha256!;
      var resolvedUrl = widget.api!.coverUrl(sha);
      if (sha.startsWith('cd:')) {
        final rest = sha.substring(3);
        final sep = rest.indexOf(':');
        if (sep > 0) {
          resolvedUrl = widget.api!.cdCoverUrl(rest.substring(0, sep));
        }
      } else if (sha.startsWith('radio:')) {
        resolvedUrl = widget.api!.radioFaviconUrl(sha.substring(6));
      }
      child = Image.network(
        resolvedUrl,
        headers: widget.api!.authHeaders,
        width: imgDim,
        height: imgDim,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _placeholder(context),
      );
    } else {
      child = _placeholder(context);
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: widget.expand
          ? SizedBox.expand(child: child)
          : SizedBox(
              width: widget.size,
              height: widget.size,
              child: child,
            ),
    );
  }

  Widget _placeholder(BuildContext context) {
    if (widget.expand) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final minSide = math.min(constraints.maxWidth, constraints.maxHeight);
          final iconSize = minSide.isFinite && minSide > 0
              ? (minSide * 0.48).clamp(16.0, 120.0)
              : widget.size * 0.52;
          return Container(
            width: double.infinity,
            height: double.infinity,
            color: const Color(0xFF1F2233),
            alignment: Alignment.center,
            child: Icon(
              widget.fallbackIcon,
              size: iconSize,
              color: Colors.white70,
            ),
          );
        },
      );
    }
    return Container(
      width: widget.size,
      height: widget.size,
      color: const Color(0xFF1F2233),
      alignment: Alignment.center,
      child: Icon(
        widget.fallbackIcon,
        size: widget.size * 0.52,
        color: Colors.white70,
      ),
    );
  }
}

/// Renders an ambient blurred cover-art backdrop behind the Now Playing screen.
class AmbientCoverBackdrop extends StatefulWidget {
  final String? localFilePath;
  final ApiClient? api;
  final String? remoteSha256;

  const AmbientCoverBackdrop.local({
    super.key,
    required String filePath,
  })  : localFilePath = filePath,
        api = null,
        remoteSha256 = null;

  const AmbientCoverBackdrop.remote({
    super.key,
    required ApiClient this.api,
    required String sha256,
  })  : localFilePath = null,
        remoteSha256 = sha256;

  const AmbientCoverBackdrop.empty({super.key})
      : localFilePath = null,
        api = null,
        remoteSha256 = null;

  @override
  State<AmbientCoverBackdrop> createState() => _AmbientCoverBackdropState();
}

class _AmbientCoverBackdropState extends State<AmbientCoverBackdrop> {
  Uint8List? _localBytes;
  bool _loadedLocal = false;

  @override
  void initState() {
    super.initState();
    _loadLocalIfNeeded();
  }

  @override
  void didUpdateWidget(covariant AmbientCoverBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.localFilePath != widget.localFilePath) {
      _localBytes = null;
      _loadedLocal = false;
      _loadLocalIfNeeded();
    }
  }

  Future<void> _loadLocalIfNeeded() async {
    final path = widget.localFilePath;
    if (path == null || path.isEmpty) return;

    if (_CoverCache.contains(path)) {
      _localBytes = _CoverCache.get(path);
      _loadedLocal = true;
      return;
    }

    final bytes = await LocalTagReader.readCoverArt(File(path));
    _CoverCache.put(path, bytes);
    if (mounted && widget.localFilePath == path) {
      setState(() {
        _localBytes = bytes;
        _loadedLocal = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    Widget? artLayer;
    String artKey = 'empty';

    if (widget.localFilePath != null &&
        _loadedLocal &&
        _localBytes != null &&
        _localBytes!.isNotEmpty) {
      artKey = 'local:${widget.localFilePath}';
      artLayer = Image.memory(
        _localBytes!,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
      );
    } else if (widget.api != null &&
        widget.remoteSha256 != null &&
        widget.remoteSha256!.isNotEmpty) {
      final sha = widget.remoteSha256!;
      var resolvedUrl = widget.api!.coverUrl(sha);
      if (sha.startsWith('cd:')) {
        final rest = sha.substring(3);
        final sep = rest.indexOf(':');
        if (sep > 0) {
          resolvedUrl = widget.api!.cdCoverUrl(rest.substring(0, sep));
        }
      } else if (sha.startsWith('radio:')) {
        resolvedUrl = widget.api!.radioFaviconUrl(sha.substring(6));
      }
      artKey = 'remote:$sha';
      artLayer = Image.network(
        resolvedUrl,
        headers: widget.api!.authHeaders,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(0, -0.35),
              radius: 1.15,
              colors: [
                accent.withAlpha(55),
                const Color(0xFF0E0F14),
              ],
            ),
          ),
        ),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 450),
          child: artLayer == null
              ? const SizedBox.shrink(key: ValueKey('empty'))
              : ClipRect(
                  key: ValueKey(artKey),
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(
                      sigmaX: 48,
                      sigmaY: 48,
                      tileMode: TileMode.clamp,
                    ),
                    child: Transform.scale(
                      scale: 1.25,
                      child: Opacity(
                        opacity: 0.55,
                        child: artLayer,
                      ),
                    ),
                  ),
                ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0.0, 0.55, 1.0],
              colors: [
                Color(0x880E0F14),
                Color(0xCC0E0F14),
                Color(0xF50E0F14),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
