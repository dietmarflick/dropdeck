import 'package:flutter/material.dart';

import '../core/settings_service.dart';

class ServerProfileDialogResult {
  final ServerProfile profile;
  final bool connectNow;

  const ServerProfileDialogResult({
    required this.profile,
    required this.connectNow,
  });
}

Future<ServerProfileDialogResult?> showServerProfileDialog(
  BuildContext context, {
  ServerProfile? initial,
  required String Function() generateId,
  bool isActiveConnected = false,
  String? prefillName,
  String? prefillUrl,
}) {
  return showDialog<ServerProfileDialogResult>(
    context: context,
    builder: (ctx) => _ServerProfileDialog(
      initial: initial,
      generateId: generateId,
      isActiveConnected: isActiveConnected,
      prefillName: prefillName,
      prefillUrl: prefillUrl,
    ),
  );
}

class _ServerProfileDialog extends StatefulWidget {
  final ServerProfile? initial;
  final String Function() generateId;
  final bool isActiveConnected;
  final String? prefillName;
  final String? prefillUrl;

  const _ServerProfileDialog({
    required this.initial,
    required this.generateId,
    required this.isActiveConnected,
    this.prefillName,
    this.prefillUrl,
  });

  @override
  State<_ServerProfileDialog> createState() => _ServerProfileDialogState();
}

class _ServerProfileDialogState extends State<_ServerProfileDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _userCtrl;
  late final TextEditingController _passCtrl;
  bool _obscurePassword = true;

  bool get _isEditing => widget.initial != null;

  bool get _credentialsChanged {
    final init = widget.initial;
    if (init == null) return true;
    return ServerProfile.normalizeUrl(_urlCtrl.text) != init.normalizedUrl ||
        _userCtrl.text.trim() != init.username.trim() ||
        _passCtrl.text != init.password;
  }

  @override
  void initState() {
    super.initState();
    final init = widget.initial;
    _nameCtrl = TextEditingController(text: init?.name ?? widget.prefillName ?? '');
    _urlCtrl = TextEditingController(text: init?.baseUrl ?? widget.prefillUrl ?? '');
    _userCtrl = TextEditingController(text: init?.username ?? '');
    _passCtrl = TextEditingController(text: init?.password ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  void _submit({required bool connectNow}) {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final profile = ServerProfile(
      id: widget.initial?.id ?? widget.generateId(),
      name: _nameCtrl.text.trim(),
      baseUrl: ServerProfile.normalizeUrl(_urlCtrl.text),
      username: _userCtrl.text.trim(),
      password: _passCtrl.text,
      token: _credentialsChanged ? '' : (widget.initial?.token ?? ''),
    );
    Navigator.of(context).pop(
      ServerProfileDialogResult(profile: profile, connectNow: connectNow),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showReconnectAction =
        !widget.isActiveConnected || _credentialsChanged;
    final connectLabel = widget.isActiveConnected ? 'Save & Reconnect' : 'Save & Connect';

    return AlertDialog(
      title: Text(_isEditing ? 'Edit Server' : 'Add Server'),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Server Name (optional)',
                    hintText: 'Home Server',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _urlCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Backend URL',
                    hintText: 'http://192.168.1.50:8877',
                    border: OutlineInputBorder(),
                  ),
                  keyboardType: TextInputType.url,
                  validator: (val) {
                    final cleaned = (val ?? '').trim();
                    if (cleaned.isEmpty) return 'Backend URL is required';
                    final uri = Uri.tryParse(cleaned);
                    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
                      return 'Enter a valid URL (e.g. http://192.168.1.50:8877)';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _userCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Username',
                    border: OutlineInputBorder(),
                  ),
                  validator: (val) {
                    if ((val ?? '').trim().isEmpty) {
                      return 'Username is required';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _passCtrl,
                  obscureText: _obscurePassword,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Password (optional)',
                    helperText: 'Leave blank for passwordless user accounts',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (showReconnectAction)
          OutlinedButton(
            onPressed: () => _submit(connectNow: false),
            child: const Text('Save'),
          )
        else
          FilledButton(
            onPressed: () => _submit(connectNow: false),
            child: const Text('Save'),
          ),
        if (showReconnectAction)
          FilledButton.icon(
            onPressed: () => _submit(connectNow: true),
            icon: const Icon(Icons.link, size: 18),
            label: Text(connectLabel),
          ),
      ],
    );
  }
}
