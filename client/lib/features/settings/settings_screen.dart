import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/discovery_service.dart';
import '../../core/models.dart';
import '../../widgets/local_folders_dialog.dart';
import 'hidden_items_screen.dart';

class SettingsScreen extends StatefulWidget {
  final DropDeckController controller;
  final bool autoScanLan;

  const SettingsScreen({
    super.key,
    required this.controller,
    this.autoScanLan = true,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _userCtrl;
  late final TextEditingController _passCtrl;
  final DiscoveryService _discovery = DiscoveryService();
  late final TextEditingController _tagCtrl;
  late final TextEditingController _deviceCtrl;
  String _cdFormat = 'opus';
  int _cdBitrate = 160;
  bool _cdDirty = false;
  bool _savingCd = false;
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
    final cdSet = widget.controller.cdSettings ?? const CdImportSettings();
    _cdFormat = cdSet.format;
    _cdBitrate = cdSet.bitrateKbps;
    _tagCtrl = TextEditingController(text: cdSet.tag);
    _deviceCtrl = TextEditingController(text: cdSet.device);
    if (!widget.controller.isWeb &&
        !widget.controller.connected &&
        widget.autoScanLan) {
      _scanLan();
    } else if (widget.controller.connected && widget.controller.cdSettings == null) {
      widget.controller.loadCdSettings();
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
    if (!_cdDirty && widget.controller.cdSettings != null) {
      final cdSet = widget.controller.cdSettings!;
      _cdFormat = cdSet.format;
      _cdBitrate = cdSet.bitrateKbps;
      if (_tagCtrl.text != cdSet.tag) _tagCtrl.text = cdSet.tag;
      if (_deviceCtrl.text != cdSet.device) _deviceCtrl.text = cdSet.device;
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _tagCtrl.dispose();
    _deviceCtrl.dispose();
    super.dispose();
  }

  List<int> _bitratesForFormat(String fmt) {
    switch (fmt) {
      case 'opus':
        return const [96, 128, 160, 192, 256];
      case 'mp3':
        return const [128, 192, 256, 320];
      default:
        return const [128, 160, 192, 256];
    }
  }

  Future<void> _saveCdSettings() async {
    setState(() => _savingCd = true);
    try {
      await widget.controller.saveCdSettings(
        CdImportSettings(
          format: _cdFormat,
          bitrateKbps: _cdBitrate,
          tag: _tagCtrl.text.trim(),
          device: _deviceCtrl.text.trim().isEmpty ? 'auto' : _deviceCtrl.text.trim(),
        ),
      );
      if (!mounted) return;
      setState(() => _cdDirty = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('CD import settings saved')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to save CD settings: $e')),
      );
    } finally {
      if (mounted) setState(() => _savingCd = false);
    }
  }

  Future<void> _connect() async {
    setState(() => _saving = true);
    final ok = await widget.controller.connectWithSettings(
      widget.controller.settings.copyWith(
        baseUrl: _urlCtrl.text,
        username: _userCtrl.text,
        password: _passCtrl.text,
        token: '',
        autoConnect: true,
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

  Future<void> _disconnect() async {
    final c = widget.controller;
    var stopPlayback = false;
    if (c.connected && c.remotePlayerState.isPlaying) {
      final choice = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Stop remote playback?'),
          content: const Text(
            'Music is currently playing on the remote server. Do you want to stop it before disconnecting?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep Playing'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Stop & Disconnect'),
            ),
          ],
        ),
      );
      if (choice == null || !mounted) return;
      stopPlayback = choice;
    }

    setState(() => _saving = true);
    await c.disconnect(stopRemotePlayback: stopPlayback);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _dirty = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Disconnected from DropDeck server')),
    );
  }

  Future<void> _logoutWeb() async {
    setState(() => _saving = true);
    await widget.controller.disconnect(
      stopRemotePlayback: false,
      clearCredentials: true,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _dirty = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final defaultDirs = c.localLibrary.defaultMusicDirectories();
        final customDirs = c.settings.customMusicFolders;

        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (c.isWeb) ...[
              Text('Account', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Icon(
                        c.connected ? Icons.account_circle : Icons.sync,
                        color: c.connected ? Colors.greenAccent : Colors.amberAccent,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          c.connected
                              ? 'Signed in as ${c.settings.username}'
                              : (c.reconnecting ? 'Reconnecting...' : 'Signed out'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _saving ? null : _logoutWeb,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.logout),
                  label: const Text('Log out'),
                ),
              ),
            ] else ...[
              Text('Connection Settings', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Icon(
                        c.connected
                            ? Icons.cloud_done
                            : (c.reconnecting ? Icons.sync : Icons.cloud_off),
                        color: c.connected
                            ? Colors.greenAccent
                            : (c.reconnecting ? Colors.amberAccent : Colors.redAccent),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          c.connected
                              ? 'Connected as ${c.settings.username}'
                              : (c.reconnecting ? 'Reconnecting...' : (c.lastError ?? 'Disconnected')),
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
              if (!c.connected && !c.reconnecting)
                FilledButton.icon(
                  onPressed: _saving ? null : _connect,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link),
                  label: const Text('Save & Connect'),
                )
              else
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _saving ? null : _disconnect,
                      icon: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.link_off),
                      label: const Text('Disconnect'),
                    ),
                    if (_dirty)
                      FilledButton.icon(
                        onPressed: _saving ? null : _connect,
                        icon: const Icon(Icons.link),
                        label: const Text('Save & Reconnect'),
                      ),
                  ],
                ),
            ],
        if (!c.isWeb) ...[
          const SizedBox(height: 28),
          const Divider(),
          const SizedBox(height: 16),
          Text('Local Music Library', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 10),
          Card(
            child: Column(
              children: [
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.library_music_outlined),
                  title: Text(
                    c.scanningLocal
                        ? 'Scanning local library...'
                        : '${c.localTracks.length} local tracks',
                  ),
                  subtitle: Text(
                    '${defaultDirs.length} default • ${customDirs.length} custom folders',
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.folder_open),
                  title: const Text('Local Music Folders'),
                  subtitle: Text(
                    customDirs.isEmpty
                        ? 'Using default music folders'
                        : customDirs.join(', '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showLocalFoldersDialog(context, c),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.visibility_off_outlined),
                  title: const Text('Hidden items'),
                  subtitle: Text(
                    c.hiddenItems.isEmpty
                        ? 'None'
                        : '${c.hiddenItems.length} hidden ${c.hiddenItems.length == 1 ? 'rule' : 'rules'}',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => HiddenItemsScreen(controller: c),
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.download_for_offline_outlined),
                  title: const Text('Download Folder'),
                  subtitle: Text(
                    c.effectiveDownloadFolder.isNotEmpty
                        ? (c.settings.downloadFolder.trim().isEmpty
                            ? '${c.effectiveDownloadFolder} (default)'
                            : c.effectiveDownloadFolder)
                        : 'Default app music folder',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (c.settings.downloadFolder.trim().isNotEmpty)
                        IconButton(
                          tooltip: 'Reset download folder',
                          icon: const Icon(Icons.restore, size: 18),
                          onPressed: () => c.setDownloadFolder(''),
                        ),
                      const Icon(Icons.chevron_right),
                    ],
                  ),
                  onTap: () async {
                    final picked = await FilePicker.platform.getDirectoryPath(
                      dialogTitle: 'Select Download Folder',
                    );
                    if (picked != null && picked.trim().isNotEmpty) {
                      await c.setDownloadFolder(picked);
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: () => showLocalFoldersDialog(context, c),
                icon: const Icon(Icons.folder_open),
                label: const Text('Manage Folders'),
              ),
              OutlinedButton.icon(
                onPressed: c.scanningLocal ? null : c.scanLocalLibrary,
                icon: c.scanningLocal
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync),
                label: Text(c.scanningLocal ? 'Scanning...' : 'Rescan Library'),
              ),
            ],
          ),
        ],
        if (c.connected) ...[
          const SizedBox(height: 28),
          const Divider(),
          const SizedBox(height: 16),
          Text('CD Import Settings', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                ListTile(
                  dense: true,
                  leading: Icon(
                    c.cdState.error.isNotEmpty
                        ? Icons.error_outline
                        : (c.cdState.driveAvailable ? Icons.album : Icons.disc_full_outlined),
                    color: c.cdState.error.isNotEmpty
                        ? Colors.redAccent
                        : (c.cdState.driveAvailable ? Colors.greenAccent : Colors.white54),
                  ),
                  title: Text(
                    c.cdState.error.isNotEmpty
                        ? 'CD Drive Error (${c.cdState.device.isNotEmpty ? c.cdState.device : "unknown"})'
                        : (c.cdState.driveAvailable
                            ? 'CD Drive: ${c.cdState.device} (${c.cdState.discPresent ? "disc ready" : c.cdState.status})'
                            : 'No CD drive detected on server'),
                  ),
                  subtitle: c.cdState.error.isNotEmpty ? Text(c.cdState.error) : null,
                ),
                const Divider(height: 1),
                ListTile(
                  dense: true,
                  leading: Icon(
                    (c.cdSettings?.ffmpegAvailable ?? c.cdState.ffmpegAvailable)
                        ? Icons.check_circle
                        : Icons.warning_amber,
                    color: (c.cdSettings?.ffmpegAvailable ?? c.cdState.ffmpegAvailable)
                        ? Colors.greenAccent
                        : Colors.amberAccent,
                  ),
                  title: Text(
                    (c.cdSettings?.ffmpegAvailable ?? c.cdState.ffmpegAvailable)
                        ? 'ffmpeg detected on server'
                        : 'ffmpeg not found on server',
                  ),
                  subtitle: const Text('Required for converting Audio CD tracks during import'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: _cdFormat,
            decoration: const InputDecoration(
              labelText: 'Import Format',
              border: OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(value: 'opus', child: Text('Opus — Best quality/size (Recommended)')),
              DropdownMenuItem(value: 'ogg', child: Text('Ogg Vorbis')),
              DropdownMenuItem(value: 'mp3', child: Text('MP3')),
              DropdownMenuItem(value: 'm4a', child: Text('AAC (M4A)')),
            ],
            onChanged: (val) {
              if (val == null) return;
              final allowed = _bitratesForFormat(val);
              setState(() {
                _cdFormat = val;
                if (!allowed.contains(_cdBitrate)) {
                  _cdBitrate = val == 'opus' ? 160 : 192;
                }
                _cdDirty = true;
              });
            },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            value: _bitratesForFormat(_cdFormat).contains(_cdBitrate)
                ? _cdBitrate
                : _bitratesForFormat(_cdFormat).first,
            decoration: const InputDecoration(
              labelText: 'Audio Quality (Bitrate)',
              border: OutlineInputBorder(),
            ),
            items: _bitratesForFormat(_cdFormat)
                .map((b) => DropdownMenuItem(value: b, child: Text('$b kbps')))
                .toList(),
            onChanged: (val) {
              if (val == null) return;
              setState(() {
                _cdBitrate = val;
                _cdDirty = true;
              });
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _tagCtrl,
            onChanged: (_) => _cdDirty = true,
            decoration: const InputDecoration(
              labelText: 'Default Metadata Tag',
              helperText: 'Written to imported audio files so you can find them in search',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _deviceCtrl,
            onChanged: (_) => _cdDirty = true,
            decoration: const InputDecoration(
              labelText: 'CD Drive Path',
              hintText: 'auto',
              helperText: 'Use "auto" or a specific device (e.g., /dev/sr0 or D:)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _savingCd ? null : _saveCdSettings,
            icon: _savingCd
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.save),
            label: const Text('Save CD Settings'),
          ),
        ],
          ],
        );
      },
    );
  }
}
