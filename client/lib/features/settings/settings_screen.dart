import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/discovery_service.dart';
import '../../core/models.dart';
import '../../core/settings_service.dart';
import '../../widgets/local_folders_dialog.dart';
import '../../widgets/server_profile_dialog.dart';
import '../../widgets/sync_options_dialog.dart';
import '../../widgets/transfer_playback_dialog.dart';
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
  final DiscoveryService _discovery = DiscoveryService();
  late final TextEditingController _tagCtrl;
  late final TextEditingController _deviceCtrl;
  String _cdFormat = 'opus';
  int _cdBitrate = 160;
  bool _cdDirty = false;
  bool _savingCd = false;
  bool _saving = false;
  bool _scanningLan = false;
  List<DiscoveredServer> _discovered = const [];
  LibraryStats? _serverStats;
  bool _loadingStats = false;
  bool _lastConnected = false;

  @override
  void initState() {
    super.initState();
    final cdSet = widget.controller.cdSettings ?? const CdImportSettings();
    _cdFormat = cdSet.format;
    _cdBitrate = cdSet.bitrateKbps;
    _tagCtrl = TextEditingController(text: cdSet.tag);
    _deviceCtrl = TextEditingController(text: cdSet.device);
    _lastConnected = widget.controller.connected;
    if (!widget.controller.isWeb &&
        !widget.controller.connected &&
        widget.autoScanLan) {
      _scanLan();
    } else if (widget.controller.connected) {
      if (widget.controller.cdSettings == null) {
        widget.controller.loadCdSettings();
      }
      _loadServerStats();
    }
  }

  Future<void> _loadServerStats() async {
    if (!widget.controller.connected || _loadingStats) return;
    setState(() => _loadingStats = true);
    try {
      final stats = await widget.controller.api.getLibraryStats();
      if (mounted) {
        setState(() {
          _serverStats = stats;
          _loadingStats = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingStats = false);
      }
    }
  }

  Widget _buildServerStatsSection(BuildContext context, DropDeckController c) {
    final stats = _serverStats;
    final metaParts = <String>[];
    if (stats != null && stats.version.isNotEmpty) {
      metaParts.add('v${stats.version}');
    }
    if (stats != null && stats.audioMode.isNotEmpty) {
      metaParts.add('Audio: ${stats.audioMode}');
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(height: 1),
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(Icons.auto_fix_high, size: 18, color: Colors.white70),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      stats != null
                          ? '${stats.totalTracks} audio files • ${stats.analyzedTracks} optimized (${stats.percent}%)'
                          : (_loadingStats
                              ? 'Loading server library info...'
                              : 'Server library info unavailable'),
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    if (metaParts.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        metaParts.join(' • '),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Colors.white60,
                            ),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh server info',
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                onPressed: _loadingStats ? null : _loadServerStats,
                icon: _loadingStats
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
              ),
            ],
          ),
          if (stats != null && stats.totalTracks > 0) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: stats.progress,
                minHeight: 4,
              ),
            ),
          ],
        ],
      ),
    );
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

  Future<bool?> _confirmStopPlayback({required String confirmLabel}) {
    return showDialog<bool>(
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
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  Future<void> _connectToProfile(ServerProfile profile) async {
    final c = widget.controller;
    var stopPlayback = false;
    final switchingFromOther =
        c.connected && c.settings.activeServerId != profile.id;
    final hasLoadedTrack = c.remotePlayerState.currentTrack != null &&
        (c.remotePlayerState.isPlaying || c.remotePlayerState.isPaused);

    if (switchingFromOther && hasLoadedTrack) {
      final choice = await showTransferPlaybackDialog(
        context,
        targetName: profile.displayName,
        currentState: c.remotePlayerState,
      );
      if (choice == null || choice == TransferPlaybackChoice.cancel || !mounted) {
        return;
      }
      if (choice == TransferPlaybackChoice.transferAndResume ||
          choice == TransferPlaybackChoice.playOnBoth) {
        final keepSource = choice == TransferPlaybackChoice.playOnBoth;
        setState(() => _saving = true);
        final res = await c.switchAndTransferPlayback(
          profile,
          resumeOnTarget: true,
          keepPlayingSource: keepSource,
        );
        if (!mounted) return;
        setState(() => _saving = false);
        final msg = !c.connected
            ? 'Connection failed: ${c.lastError ?? "unknown"}'
            : (res != null && res.skippedTracks > 0
                ? 'Transferred playback to ${profile.displayName} (skipped ${res.skippedTracks} unsynced track(s))'
                : 'Transferred playback to ${profile.displayName}');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
        return;
      }
      // Switch only: ask nothing further, leave source as-is.
      stopPlayback = false;
    } else if (switchingFromOther && c.remotePlayerState.isPlaying) {
      final choice = await _confirmStopPlayback(confirmLabel: 'Stop & Switch');
      if (choice == null || !mounted) return;
      stopPlayback = choice;
    }

    setState(() => _saving = true);
    final ok = await c.connectToServer(
      profile.id,
      stopRemotePlayback: stopPlayback,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Connected to ${profile.displayName}'
              : 'Connection failed: ${c.lastError ?? "unknown"}',
        ),
      ),
    );
  }

  Future<void> _syncToProfile(ServerProfile profile) async {
    final c = widget.controller;
    if (!c.connected) return;
    final sourceName = c.settings.activeServer?.displayName ?? c.settings.baseUrl;
    final options = await showSyncOptionsDialog(
      context,
      sourceName: sourceName,
      target: profile,
    );
    if (options == null || !mounted) return;

    try {
      await c.startSyncToProfile(profile, options: options);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Syncing library to ${profile.displayName}...')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Sync failed to start: $e')),
      );
    }
  }

  Future<void> _openAddServerDialog({String? prefillName, String? prefillUrl}) async {
    final c = widget.controller;
    final result = await showServerProfileDialog(
      context,
      generateId: c.generateServerId,
      prefillName: prefillName,
      prefillUrl: prefillUrl,
    );
    if (result == null || !mounted) return;
    await c.saveServerProfile(result.profile);
    if (result.connectNow && mounted) {
      await _connectToProfile(result.profile);
    }
  }

  Future<void> _openEditServerDialog(ServerProfile profile) async {
    final c = widget.controller;
    final isActiveConnected =
        c.connected && c.settings.activeServerId == profile.id;
    final result = await showServerProfileDialog(
      context,
      initial: profile,
      generateId: c.generateServerId,
      isActiveConnected: isActiveConnected,
    );
    if (result == null || !mounted) return;
    await c.saveServerProfile(result.profile);
    if (result.connectNow && mounted) {
      await _connectToProfile(result.profile);
    }
  }

  Future<void> _deleteProfile(ServerProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove server?'),
        content: Text('Remove "${profile.displayName}" from saved servers?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _saving = true);
    await widget.controller.deleteServerProfile(profile.id);
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Removed ${profile.displayName}')),
    );
  }

  Future<void> _disconnect() async {
    final c = widget.controller;
    var stopPlayback = false;
    if (c.connected && c.remotePlayerState.isPlaying) {
      final choice = await _confirmStopPlayback(confirmLabel: 'Stop & Disconnect');
      if (choice == null || !mounted) return;
      stopPlayback = choice;
    }

    setState(() => _saving = true);
    await c.disconnect(stopRemotePlayback: stopPlayback);
    if (!mounted) return;
    setState(() => _saving = false);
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
    setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final defaultDirs = c.localLibrary.defaultMusicDirectories();
        final customDirs = c.settings.customMusicFolders;
        final servers = c.settings.servers;
        final active = c.settings.activeServer;
        final savedUrls = servers.map((s) => s.normalizedUrl).toSet();
        if (c.connected && !_lastConnected) {
          _lastConnected = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _loadServerStats();
          });
        } else if (!c.connected && _lastConnected) {
          _lastConnected = false;
          _serverStats = null;
        }

        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (c.isWeb) ...[
              Text('Account', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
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
                      if (c.connected) _buildServerStatsSection(context, c),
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
              Text('Servers', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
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
                                  ? 'Connected to ${active?.displayName ?? c.settings.baseUrl} as ${c.settings.username}'
                                  : (c.reconnecting
                                      ? 'Reconnecting to ${active?.displayName ?? c.settings.baseUrl}...'
                                      : (c.lastError ?? 'Disconnected (local playback active)')),
                            ),
                          ),
                          if (c.connected || c.reconnecting)
                            OutlinedButton.icon(
                              onPressed: _saving ? null : _disconnect,
                              icon: _saving
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.link_off, size: 18),
                              label: const Text('Disconnect'),
                            ),
                        ],
                      ),
                      if (c.connected) _buildServerStatsSection(context, c),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Text('Saved Servers', style: Theme.of(context).textTheme.titleSmall),
                  const Spacer(),
                  FilledButton.tonalIcon(
                    onPressed: _saving ? null : () => _openAddServerDialog(),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add Server'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (servers.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'No servers saved yet. Tap Add Server or select a discovered server below.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54),
                    ),
                  ),
                )
              else
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < servers.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _buildServerTile(c, servers[i]),
                      ],
                    ],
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
                    children: _discovered.map((srv) {
                      final isSaved = savedUrls.contains(
                        ServerProfile.normalizeUrl(srv.baseUrl),
                      );
                      return ListTile(
                        dense: true,
                        leading: const Icon(Icons.dns),
                        title: Row(
                          children: [
                            Flexible(child: Text(srv.name)),
                            if (isSaved) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.white12,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  'Saved',
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                              ),
                            ],
                          ],
                        ),
                        subtitle: Text('${srv.baseUrl} • audio: ${srv.audioMode}'),
                        trailing: const Icon(Icons.add_circle_outline, size: 18),
                        onTap: () => _openAddServerDialog(
                          prefillName: srv.name,
                          prefillUrl: srv.baseUrl,
                        ),
                      );
                    }).toList(),
                  ),
                )
              else if (!_scanningLan)
                Text(
                  'No DropDeck servers discovered yet. Tap Scan LAN or tap Add Server to enter a URL manually.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54),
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

  Widget _buildServerTile(DropDeckController c, ServerProfile profile) {
    final isActive = c.settings.activeServerId == profile.id;
    final isConnected = isActive && c.connected;
    final isReconnecting = isActive && c.reconnecting;
    final statusSuffix = isConnected
        ? ' • Connected'
        : (isReconnecting ? ' • Reconnecting...' : '');

    final peer = c.connected && !isActive ? c.syncPeerForProfile(profile) : null;
    final job = c.syncState.job;
    final isSyncingThis = !isActive &&
        job.isActive &&
        (job.peerId == profile.id ||
            job.peerUrl.replaceAll(RegExp(r'/+$'), '') == profile.normalizedUrl);
    final isSynced = peer != null && peer.isCompleted;
    final mrEnabled = peer?.multiRoomEnabled ?? false;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: Icon(
            isConnected
                ? Icons.cloud_done
                : (isReconnecting ? Icons.sync : Icons.dns),
            color: isConnected
                ? Colors.greenAccent
                : (isReconnecting ? Colors.amberAccent : null),
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  profile.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (isSynced) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.greenAccent.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    'Synced',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: Colors.greenAccent,
                        ),
                  ),
                ),
              ],
            ],
          ),
          subtitle: Text(
            '${profile.username} • ${profile.normalizedUrl}$statusSuffix',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: PopupMenuButton<String>(
            enabled: !_saving,
            onSelected: (action) {
              if (action == 'edit') {
                _openEditServerDialog(profile);
              } else if (action == 'delete') {
                _deleteProfile(profile);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('Edit')),
              PopupMenuItem(value: 'delete', child: Text('Remove')),
            ],
          ),
        ),
        if (!isConnected && !isReconnecting)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (c.connected && !isActive && !isSyncingThis) ...[
                  OutlinedButton.icon(
                    onPressed: _saving ? null : () => _syncToProfile(profile),
                    icon: const Icon(Icons.sync, size: 16),
                    label: const Text('Sync'),
                  ),
                  const SizedBox(width: 8),
                ],
                FilledButton.tonal(
                  onPressed: _saving ? null : () => _connectToProfile(profile),
                  child: const Text('Connect'),
                ),
              ],
            ),
          ),
        if (isSyncingThis)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(
                  value: job.totalTracks > 0 || job.totalBytes > 0
                      ? job.progress
                      : null,
                  minHeight: 4,
                ),
                const SizedBox(height: 4),
                Text(
                  job.currentTrack.isNotEmpty
                      ? 'Syncing ${job.syncedTracks}/${job.totalTracks}: ${job.currentTrack}'
                      : 'Syncing (${job.status})...',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Colors.white70,
                      ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        if (isSynced && !isSyncingThis)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
            child: Row(
              children: [
                const Icon(Icons.speaker_group_outlined, size: 18, color: Colors.white70),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Play on both (multi-room sync)',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Colors.white70,
                        ),
                  ),
                ),
                Switch(
                  value: mrEnabled,
                  onChanged: _saving
                      ? null
                      : (v) async {
                          try {
                            await c.toggleMultiRoomPeer(peer.id, v);
                          } catch (e) {
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Multi-room toggle failed: $e')),
                            );
                          }
                        },
                ),
              ],
            ),
          ),
      ],
    );
  }
}
