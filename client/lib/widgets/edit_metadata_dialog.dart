import 'package:flutter/material.dart';

import '../core/controller.dart';
import '../core/models.dart';

/// Opens a Material 3 dialog to edit a single track's Title, Artist, Album,
/// and optional Album Artist.
Future<void> showEditTrackMetadataDialog(
  BuildContext context,
  DropDeckController controller,
  LibraryTrack track,
) async {
  final titleCtrl = TextEditingController(text: track.title);
  final artistCtrl = TextEditingController(text: track.artist);
  final albumCtrl = TextEditingController(text: track.album);
  final albumArtistCtrl = TextEditingController(text: track.albumArtist);
  final isRemote = track.remoteTrack != null && controller.connected;

  await showDialog<void>(
    context: context,
    builder: (ctx) {
      var saving = false;
      String? errorText;

      return StatefulBuilder(
        builder: (ctx, setState) {
          Future<void> save() async {
            final title = titleCtrl.text.trim();
            if (title.isEmpty) {
              setState(() => errorText = 'Title is required.');
              return;
            }
            setState(() {
              saving = true;
              errorText = null;
            });
            try {
              await controller.editTrackMetadata(
                track,
                title: title,
                artist: artistCtrl.text.trim(),
                album: albumCtrl.text.trim(),
                albumArtist: albumArtistCtrl.text.trim(),
              );
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Updated "$title"')),
                );
              }
            } catch (e) {
              setState(() {
                saving = false;
                errorText = e.toString();
              });
            }
          }

          return AlertDialog(
            title: const Text('Edit track info'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: titleCtrl,
                    enabled: !saving,
                    decoration: const InputDecoration(labelText: 'Title'),
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: artistCtrl,
                    enabled: !saving,
                    decoration: const InputDecoration(
                      labelText: 'Artist',
                      hintText: 'Unknown Artist',
                    ),
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: albumCtrl,
                    enabled: !saving,
                    decoration: const InputDecoration(
                      labelText: 'Album',
                      hintText: 'Unknown Album',
                    ),
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: albumArtistCtrl,
                    enabled: !saving,
                    decoration: const InputDecoration(
                      labelText: 'Album Artist (optional)',
                    ),
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => saving ? null : save(),
                  ),
                  if (isRemote) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Updates embedded audio tags on the server for all users.',
                      style: Theme.of(ctx)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: Colors.white60),
                    ),
                  ],
                  if (errorText != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorText!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: saving ? null : save,
                child: saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Save'),
              ),
            ],
          );
        },
      );
    },
  );

  titleCtrl.dispose();
  artistCtrl.dispose();
  albumCtrl.dispose();
  albumArtistCtrl.dispose();
}

/// Opens a Material 3 dialog to batch-edit Artist, Album, and/or Album Artist
/// across [tracks]. Only fields with their checkbox enabled are modified.
Future<bool> showBatchEditMetadataDialog(
  BuildContext context,
  DropDeckController controller,
  List<LibraryTrack> tracks, {
  String? initialArtist,
  String? initialAlbum,
  String? initialAlbumArtist,
  bool checkArtistByDefault = false,
  bool checkAlbumByDefault = false,
}) async {
  if (tracks.isEmpty) return false;
  final artistCtrl = TextEditingController(text: initialArtist ?? '');
  final albumCtrl = TextEditingController(text: initialAlbum ?? '');
  final albumArtistCtrl = TextEditingController(text: initialAlbumArtist ?? '');
  var editArtist = checkArtistByDefault;
  var editAlbum = checkAlbumByDefault;
  var editAlbumArtist = false;
  var didSave = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) {
      var saving = false;
      String? errorText;

      return StatefulBuilder(
        builder: (ctx, setState) {
          final canSave = !saving && (editArtist || editAlbum || editAlbumArtist);

          Future<void> save() async {
            setState(() {
              saving = true;
              errorText = null;
            });
            try {
              final res = await controller.batchEditTrackMetadata(
                tracks,
                artist: editArtist ? artistCtrl.text.trim() : null,
                album: editAlbum ? albumCtrl.text.trim() : null,
                albumArtist: editAlbumArtist ? albumArtistCtrl.text.trim() : null,
              );
              didSave = true;
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) {
                final msg = res.failed == 0
                    ? 'Updated ${res.updated} ${res.updated == 1 ? 'track' : 'tracks'}'
                    : 'Updated ${res.updated}, ${res.failed} failed${res.firstError != null ? ': ${res.firstError}' : ''}';
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(msg)),
                );
              }
            } catch (e) {
              setState(() {
                saving = false;
                errorText = e.toString();
              });
            }
          }

          return AlertDialog(
            title: Text(
              'Edit ${tracks.length} ${tracks.length == 1 ? 'track' : 'tracks'}',
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: editArtist,
                    title: const Text('Change Artist'),
                    onChanged: saving
                        ? null
                        : (v) => setState(() => editArtist = v ?? false),
                  ),
                  if (editArtist)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: TextField(
                        controller: artistCtrl,
                        enabled: !saving,
                        decoration: const InputDecoration(
                          labelText: 'Artist',
                          hintText: 'Unknown Artist',
                        ),
                      ),
                    ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: editAlbum,
                    title: const Text('Change Album'),
                    onChanged: saving
                        ? null
                        : (v) => setState(() => editAlbum = v ?? false),
                  ),
                  if (editAlbum)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: TextField(
                        controller: albumCtrl,
                        enabled: !saving,
                        decoration: const InputDecoration(
                          labelText: 'Album',
                          hintText: 'Unknown Album',
                        ),
                      ),
                    ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: editAlbumArtist,
                    title: const Text('Change Album Artist'),
                    onChanged: saving
                        ? null
                        : (v) => setState(() => editAlbumArtist = v ?? false),
                  ),
                  if (editAlbumArtist)
                    TextField(
                      controller: albumArtistCtrl,
                      enabled: !saving,
                      decoration: const InputDecoration(
                        labelText: 'Album Artist (blank clears)',
                      ),
                    ),
                  if (errorText != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorText!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: canSave ? save : null,
                child: saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Save'),
              ),
            ],
          );
        },
      );
    },
  );

  artistCtrl.dispose();
  albumCtrl.dispose();
  albumArtistCtrl.dispose();
  return didSave;
}
