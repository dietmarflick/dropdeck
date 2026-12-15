import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/controller.dart';

/// Opens a dialog to inspect default local music folders and add or remove
/// custom scanned folders.
Future<void> showLocalFoldersDialog(
  BuildContext context,
  DropDeckController controller,
) async {
  final defaultDirs = controller.localLibrary.defaultMusicDirectories();

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final customDirs = controller.settings.customMusicFolders;
        return AlertDialog(
          title: const Text('Local Music Folders'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                Text('Default Folders', style: Theme.of(ctx).textTheme.labelMedium),
                const SizedBox(height: 4),
                for (final dir in defaultDirs)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.folder, size: 20),
                    title: Text(dir, style: Theme.of(ctx).textTheme.bodySmall),
                  ),
                const SizedBox(height: 12),
                Text('Custom Folders', style: Theme.of(ctx).textTheme.labelMedium),
                const SizedBox(height: 4),
                if (customDirs.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'No custom folders added yet.',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(color: Colors.white54),
                    ),
                  )
                else
                  for (final dir in customDirs)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.create_new_folder_outlined, size: 20),
                      title: Text(dir, style: Theme.of(ctx).textTheme.bodySmall),
                      trailing: IconButton(
                        tooltip: 'Remove folder',
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () async {
                          await controller.removeCustomMusicFolder(dir);
                          if (ctx.mounted) setDialogState(() {});
                        },
                      ),
                    ),
              ],
            ),
          ),
          actions: [
            TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Add Folder'),
              onPressed: () async {
                final picked = await FilePicker.platform.getDirectoryPath(
                  dialogTitle: 'Select Music Folder',
                );
                if (picked != null && picked.isNotEmpty) {
                  await controller.addCustomMusicFolder(picked);
                  if (ctx.mounted) setDialogState(() {});
                }
              },
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done'),
            ),
          ],
        );
      },
    ),
  );
}
