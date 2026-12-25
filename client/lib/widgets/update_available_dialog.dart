import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/update_service.dart';

typedef UrlOpener = Future<bool> Function(Uri uri);

Future<bool> _defaultOpenUrl(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

Future<void> showUpdateAvailableDialog(
  BuildContext context, {
  required String currentVersion,
  required ReleaseInfo release,
  UrlOpener? onOpenUrl,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => UpdateAvailableDialog(
      currentVersion: currentVersion,
      release: release,
      onOpenUrl: onOpenUrl ?? _defaultOpenUrl,
    ),
  );
}

class UpdateAvailableDialog extends StatelessWidget {
  final String currentVersion;
  final ReleaseInfo release;
  final UrlOpener onOpenUrl;

  const UpdateAvailableDialog({
    super.key,
    required this.currentVersion,
    required this.release,
    required this.onOpenUrl,
  });

  Future<void> _handleOpenLink(BuildContext context) async {
    final uri = Uri.tryParse(release.htmlUrl);
    if (uri == null) return;
    final opened = await onOpenUrl(uri);
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open browser for release link.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentLabel = formatVersionLabel(currentVersion);
    final latestLabel = formatVersionLabel(release.tagName);
    final hasNotes = release.body.trim().isNotEmpty;

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.system_update_alt),
          SizedBox(width: 10),
          Expanded(child: Text('Update available')),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'A new version of DropDeck is available: $currentLabel → $latestLabel',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: () => _handleOpenLink(context),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        Icons.link,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          release.htmlUrl,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.primary,
                            decoration: TextDecoration.underline,
                            decorationColor: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Theme(
                data: theme.copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  initiallyExpanded: false,
                  title: Text(
                    'Release notes',
                    style: theme.textTheme.titleSmall,
                  ),
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 220),
                      child: SingleChildScrollView(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SelectableText(
                            hasNotes
                                ? release.body
                                : 'No release notes provided.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: Colors.white70,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Later'),
        ),
        FilledButton.icon(
          onPressed: () => _handleOpenLink(context),
          icon: const Icon(Icons.open_in_new, size: 18),
          label: const Text('Open in Browser'),
        ),
      ],
    );
  }
}
