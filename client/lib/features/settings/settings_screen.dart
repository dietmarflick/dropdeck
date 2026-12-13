import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/discovery_service.dart';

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
  final DiscoveryService _discovery = DiscoveryService();
  bool _saving = false;
  bool _dirty = false;
  bool _scanningLan = false;
  List<DiscoveredServer> _discovered = const [];

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.controller.settings.baseUrl);
    _userCtrl = TextEditingController(text: widget.controller.settings.username);
    _passCtrl = TextEditingController(text: widget.controller.settings.password);
    if (!widget.controller.connected) {
      _scanLan();
    }
  }

  Future<void> _scanLan() async {
    if (_scanningLan) return;
    setState(() => _scanningLan = true);
    try {
      final found = await _discovery.scan();
      if (mounted) {
        setState(() => _discovered = found);
      }
    } finally {
      if (mounted) setState(() => _scanningLan = false);
    }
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
      widget.controller.settings.copyWith(
        baseUrl: _urlCtrl.text,
        username: _userCtrl.text,
        password: _passCtrl.text,
        token: '',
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
        Row(
          children: [
            Text('Local Network Servers', style: Theme.of(context).textTheme.titleSmall),
            const Spacer(),
            TextButton.icon(
              onPressed: _scanningLan ? null : _scanLan,
              icon: _scanningLan
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.radar, size: 18),
              label: Text(_scanningLan ? 'Scanning...' : 'Scan LAN'),
            ),
          ],
        ),
        if (_discovered.isNotEmpty)
          Card(
            child: Column(
              children: _discovered
                  .map(
                    (srv) => ListTile(
                      dense: true,
                      leading: const Icon(Icons.dns),
                      title: Text(srv.name),
                      subtitle: Text('${srv.baseUrl} • audio: ${srv.audioMode}'),
                      trailing: const Icon(Icons.arrow_forward_ios, size: 14),
                      onTap: () {
                        setState(() {
                          _urlCtrl.text = srv.baseUrl;
                          _dirty = true;
                        });
                      },
                    ),
                  )
                  .toList(),
            ),
          )
        else if (!_scanningLan)
          Text(
            'No DropDeck servers discovered yet. Tap Scan LAN or enter URL manually.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54),
          ),
        const SizedBox(height: 16),
        TextField(
          controller: _urlCtrl,
          onChanged: (_) => _dirty = true,
          decoration: const InputDecoration(
            labelText: 'Backend URL',
            hintText: 'http://192.168.1.50:8877',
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
