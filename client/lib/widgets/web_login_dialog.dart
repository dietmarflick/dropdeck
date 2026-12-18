import 'package:flutter/material.dart';

import '../core/controller.dart';

class WebLoginDialog extends StatefulWidget {
  final DropDeckController controller;

  const WebLoginDialog({super.key, required this.controller});

  @override
  State<WebLoginDialog> createState() => _WebLoginDialogState();
}

class _WebLoginDialogState extends State<WebLoginDialog> {
  static final RegExp _apiExceptionPrefix = RegExp(r'^ApiException\(\d+\):\s*');

  late final TextEditingController _userCtrl;
  final TextEditingController _passCtrl = TextEditingController();
  bool _obscurePassword = true;
  bool _submitting = false;
  String? _localError;

  @override
  void initState() {
    super.initState();
    _userCtrl = TextEditingController(text: widget.controller.settings.username);
  }

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  String? _formatError(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim().replaceFirst(_apiExceptionPrefix, '').trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final username = _userCtrl.text.trim();
    if (username.isEmpty) {
      setState(() {
        _localError = 'Please enter a username';
      });
      return;
    }

    setState(() {
      _submitting = true;
      _localError = null;
    });

    final ok = await widget.controller.loginWeb(
      username: username,
      password: _passCtrl.text,
    );
    if (!mounted) return;
    setState(() {
      _submitting = false;
      if (!ok) {
        _localError = _formatError(widget.controller.lastError) ?? 'Login failed';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final effectiveError = _localError ?? _formatError(widget.controller.lastError);
    final theme = Theme.of(context);

    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SingleChildScrollView(
            child: AutofillGroup(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.album,
                        color: theme.colorScheme.primary,
                        size: 28,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Log in to DropDeck',
                          style: theme.textTheme.headlineSmall,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Enter your username to continue.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: Colors.white70),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _userCtrl,
                    autofocus: true,
                    enabled: !_submitting,
                    autofillHints: const [AutofillHints.username],
                    textInputAction: TextInputAction.next,
                    onChanged: (_) {
                      if (_localError != null) {
                        setState(() => _localError = null);
                      }
                    },
                    decoration: const InputDecoration(
                      labelText: 'Username',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _passCtrl,
                    obscureText: _obscurePassword,
                    enabled: !_submitting,
                    autofillHints: const [AutofillHints.password],
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      labelText: 'Password (optional)',
                      helperText: 'Leave blank for passwordless user accounts',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                        icon: Icon(
                          _obscurePassword ? Icons.visibility : Icons.visibility_off,
                        ),
                        onPressed: _submitting
                            ? null
                            : () {
                                setState(() {
                                  _obscurePassword = !_obscurePassword;
                                });
                              },
                      ),
                    ),
                  ),
                  if (effectiveError != null && effectiveError.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      effectiveError,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _submitting ? null : _submit,
                      icon: _submitting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.login),
                      label: const Text('Log in'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
