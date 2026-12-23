import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/settings_service.dart';

Future<SyncOptions?> showSyncOptionsDialog(
  BuildContext context, {
  required String sourceName,
  required ServerProfile target,
}) {
  return showDialog<SyncOptions>(
    context: context,
    builder: (ctx) => _SyncOptionsDialog(
      sourceName: sourceName,
      target: target,
    ),
  );
}

class _SyncOptionsDialog extends StatefulWidget {
  final String sourceName;
  final ServerProfile target;

  const _SyncOptionsDialog({
    required this.sourceName,
    required this.target,
  });

  @override
  State<_SyncOptionsDialog> createState() => _SyncOptionsDialogState();
}

class _SyncOptionsDialogState extends State<_SyncOptionsDialog> {
  bool _includePlaylists = true;
  bool _includeStars = true;
  bool _includeHidden = true;
  bool _includeRadio = false;
  bool _includeAnalysis = false;
  SyncDeletionMode _deletionMode = SyncDeletionMode.hide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text('Sync to ${widget.target.displayName}'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${widget.sourceName}  →  ${widget.target.displayName}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '${widget.target.normalizedUrl} (${widget.target.username})',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: Colors.white60,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Tracks and cover art are always synced without duplicating files.',
                style: TextStyle(fontSize: 12, color: Colors.white70),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Playlists'),
                value: _includePlaylists,
                onChanged: (v) => setState(() => _includePlaylists = v ?? true),
              ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Starred tracks'),
                value: _includeStars,
                onChanged: (v) => setState(() => _includeStars = v ?? true),
              ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Hidden items'),
                value: _includeHidden,
                onChanged: (v) => setState(() => _includeHidden = v ?? true),
              ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Radio favorites'),
                value: _includeRadio,
                onChanged: (v) => setState(() => _includeRadio = v ?? false),
              ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Audio analysis cache'),
                subtitle: const Text('Skips re-analyzing loudness/EQ on target'),
                value: _includeAnalysis,
                onChanged: (v) => setState(() => _includeAnalysis = v ?? false),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<SyncDeletionMode>(
                initialValue: _deletionMode,
                decoration: const InputDecoration(
                  labelText: 'Deleted tracks on target',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: SyncDeletionMode.values
                    .map(
                      (m) => DropdownMenuItem(
                        value: m,
                        child: Text(m.label),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _deletionMode = v);
                },
              ),
              const SizedBox(height: 6),
              Text(
                switch (_deletionMode) {
                  SyncDeletionMode.hide =>
                    'Keeps files safely on target disk, hides them in your library view, and never re-syncs them back.',
                  SyncDeletionMode.skip =>
                    'Never re-syncs deleted tracks back, while keeping them visible on the target server.',
                  SyncDeletionMode.delete =>
                    'Permanently removes tracks on the target server when deleted more recently on the source.',
                },
                style: theme.textTheme.bodySmall?.copyWith(
                  color: Colors.white60,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).pop(
            SyncOptions(
              includePlaylists: _includePlaylists,
              includeStars: _includeStars,
              includeHidden: _includeHidden,
              includeRadio: _includeRadio,
              includeAnalysis: _includeAnalysis,
              deletionMode: _deletionMode,
            ),
          ),
          icon: const Icon(Icons.sync, size: 18),
          label: const Text('Start Sync'),
        ),
      ],
    );
  }
}
