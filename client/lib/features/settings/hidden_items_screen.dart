import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/models.dart';

class HiddenItemsScreen extends StatelessWidget {
  final DropDeckController controller;

  const HiddenItemsScreen({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Hidden items')),
      body: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final items = controller.hiddenItems;
          if (items.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.visibility_outlined, size: 48, color: Colors.white38),
                    SizedBox(height: 12),
                    Text(
                      'No hidden tracks, albums, or artists.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70),
                    ),
                  ],
                ),
              ),
            );
          }

          final artists = items.where((e) => e.kind == HiddenItemKind.artist).toList();
          final albums = items.where((e) => e.kind == HiddenItemKind.album).toList();
          final tracks = items.where((e) => e.kind == HiddenItemKind.track).toList();

          return ListView(
            children: [
              if (artists.isNotEmpty) ...[
                _SectionHeader(title: 'Artists (${artists.length})'),
                ...artists.map((it) => _HiddenItemTile(controller: controller, item: it)),
              ],
              if (albums.isNotEmpty) ...[
                _SectionHeader(title: 'Albums (${albums.length})'),
                ...albums.map((it) => _HiddenItemTile(controller: controller, item: it)),
              ],
              if (tracks.isNotEmpty) ...[
                _SectionHeader(title: 'Tracks (${tracks.length})'),
                ...tracks.map((it) => _HiddenItemTile(controller: controller, item: it)),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;

  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }
}

class _HiddenItemTile extends StatelessWidget {
  final DropDeckController controller;
  final HiddenItem item;

  const _HiddenItemTile({
    required this.controller,
    required this.item,
  });

  @override
  Widget build(BuildContext context) {
    final icon = switch (item.kind) {
      HiddenItemKind.artist => Icons.person_outline,
      HiddenItemKind.album => Icons.album_outlined,
      HiddenItemKind.track => Icons.music_note_outlined,
    };
    final title = item.label.isNotEmpty
        ? item.label
        : (item.artist.isNotEmpty
            ? item.artist
            : (item.album.isNotEmpty ? item.album : item.key));
    final subtitleParts = <String>[
      if (item.subLabel.isNotEmpty) item.subLabel,
      if (item.isLocalOnly) 'Local only',
      if (!item.isLocalOnly && item.pendingSync) 'Pending sync',
    ];

    return ListTile(
      leading: CircleAvatar(child: Icon(icon)),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: subtitleParts.isNotEmpty
          ? Text(
              subtitleParts.join(' • '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            )
          : null,
      trailing: TextButton(
        onPressed: () => controller.unhideItem(item),
        child: const Text('Unhide'),
      ),
    );
  }
}
