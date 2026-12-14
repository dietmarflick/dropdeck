import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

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

  const CoverArtWidget.local({
    super.key,
    required String filePath,
    this.size = 44,
    this.borderRadius = 8,
    this.fallbackIcon = Icons.music_note,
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

    if (widget.localFilePath != null) {
      if (_loadedLocal && _localBytes != null && _localBytes!.isNotEmpty) {
        child = Image.memory(
          _localBytes!,
          width: widget.size,
          height: widget.size,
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
        width: widget.size,
        height: widget.size,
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
      }
      child = Image.network(
        resolvedUrl,
        headers: widget.api!.authHeaders,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _placeholder(context),
      );
    } else {
      child = _placeholder(context);
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: child,
      ),
    );
  }

  Widget _placeholder(BuildContext context) {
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
