import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/settings_service.dart';

class SettingsScreen extends StatefulWidget {
  final DropDeckController controller;

  const SettingsScreen({super.key, required this.controller});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _userCtrl;
  late final TextEditingController _passCtrl;
  bool _saving = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.controller.settings.baseUrl);
    _userCtrl = TextEditingController(text: widget.controller.settings.username);
    _passCtrl = TextEditingController(text: widget.controller.settings.password);
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dirty) {
      final s = widget.controller.settings;
      if (_urlCtrl.text != s.baseUrl) _urlCtrl.text = s.baseUrl;
      if (_userCtrl.text != s.username) _userCtrl.text = s.username;
      if (_passCtrl.text != s.password) _passCtrl.text = s.password;
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() => _saving = true);
    final ok = await widget.controller.connectWithSettings(
      ConnectionSettings(
        baseUrl: _urlCtrl.text,
        username: _userCtrl.text,
        password: _passCtrl.text,
      ),
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _dirty = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? 'Connected to DropDeck server' : 'Connection failed: ${widget.controller.lastError ?? "unknown"}'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('Connection Settings', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(
                  c.connected ? Icons.cloud_done : Icons.cloud_off,
                  color: c.connected ? Colors.greenAccent : Colors.redAccent,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    c.connected
                        ? 'Connected as ${c.settings.username}'
                        : (c.lastError ?? 'Disconnected'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _urlCtrl,
          onChanged: (_) => _dirty = true,
          decoration: const InputDecoration(
            labelText: 'Backend URL',
            hintText: 'http://192.168.1.50:8080',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _userCtrl,
          onChanged: (_) => _dirty = true,
          decoration: const InputDecoration(
            labelText: 'Username',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _passCtrl,
          obscureText: true,
          onChanged: (_) => _dirty = true,
          decoration: const InputDecoration(
            labelText: 'Password (optional)',
            helperText: 'Leave blank for passwordless user accounts',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: _saving ? null : _connect,
          icon: _saving
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.link),
          label: const Text('Save & Connect'),
        ),
      ],
    );
  }
}
