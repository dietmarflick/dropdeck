import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';

class CdScreen extends StatefulWidget {
  final DropDeckController controller;

  const CdScreen({super.key, required this.controller});

  @override
  State<CdScreen> createState() => _CdScreenState();
}

class _CdScreenState extends State<CdScreen> {
  final Set<int> _selectedTracks = {};
  String _lastDiscId = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _lastDiscId = widget.controller.cdState.discId;
  }

  @override
  void didUpdateWidget(covariant CdScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final curDiscId = widget.controller.cdState.discId;
    if (curDiscId != _lastDiscId) {
      _lastDiscId = curDiscId;
      _selectedTracks.clear();
    }
  }

  Future<void> _playTrack(int trackNumber) async {
    setState(() => _busy = true);
    try {
      await widget.controller.playCdTrack(trackNumber);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Playback failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshLookup({String? releaseId}) async {
    setState(() => _busy = true);
    try {
      await widget.controller.refreshCdLookup(releaseId: releaseId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Metadata lookup failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetMetadata() async {
    setState(() => _busy = true);
    try {
      await widget.controller.resetCdMetadata();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Reset failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _eject() async {
    setState(() => _busy = true);
    try {
      await widget.controller.ejectCd();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Eject failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showImportDialog(List<int>? trackNumbers) async {
    final cd = widget.controller.cdState;
    final settings = widget.controller.cdSettings;
    final foundOnline = cd.metadataStatus == 'found';

    final artistCtrl = TextEditingController(
      text: foundOnline ? cd.artist : '',
    );
    final albumCtrl = TextEditingController(
      text: foundOnline ? cd.album : '',
    );
    final tagCtrl = TextEditingController(
      text: settings?.tag ?? 'CD-Import',
    );
    final formKey = GlobalKey<FormState>();

    final formatLabel = (settings?.format ?? 'opus').toUpperCase();
    final bitrateLabel = settings?.bitrateKbps ?? 160;
    final count = trackNumbers == null || trackNumbers.isEmpty ? cd.tracks.length : trackNumbers.length;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Import $count Track${count == 1 ? '' : 's'} to Library'),
        content: SingleChildScrollView(
          child: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!foundOnline)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      'Album metadata was not found online. Enter Artist and Album below; tracks will be named Track 1, Track 2, ...',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(color: Colors.amberAccent),
                    ),
                  ),
                TextFormField(
                  controller: artistCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Artist',
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) {
                    if (!foundOnline && (v == null || v.trim().isEmpty)) {
                      return 'Artist is required';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: albumCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Album',
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) {
                    if (!foundOnline && (v == null || v.trim().isEmpty)) {
                      return 'Album is required';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: tagCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Searchable Metadata Tag',
                    helperText: 'Saved in audio metadata so you can search for this tag',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Encoding: $formatLabel • $bitrateLabel kbps',
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.download),
            label: const Text('Start Import'),
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.pop(ctx, true);
              }
            },
          ),
        ],
      ),
    );

    final artistVal = artistCtrl.text.trim();
    final albumVal = albumCtrl.text.trim();
    final tagVal = tagCtrl.text.trim();
    artistCtrl.dispose();
    albumCtrl.dispose();
    tagCtrl.dispose();

    if (confirmed != true || !mounted) return;

    try {
      await widget.controller.importCdTracks(
        trackNumbers: trackNumbers,
        artist: artistVal,
        album: albumVal,
        year: cd.year,
        tag: tagVal,
        releaseId: cd.selectedReleaseId,
      );
      if (mounted) {
        setState(() => _selectedTracks.clear());
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to start import: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cd = widget.controller.cdState;
    if (!cd.discPresent) {
      return const Center(child: Text('No Audio CD inserted.'));
    }

    final job = cd.importJob;
    final importing = job?.active == true;
    final totalMs = cd.tracks.fold<int>(0, (acc, t) => acc + t.durationMs);
    final currentSha = widget.controller.remotePlayerState.currentTrack?.sha256 ?? '';
    final hasCustomTrackNames = cd.tracks.any(
      (t) => t.title != 'Track ${t.number}' || t.artist.isNotEmpty,
    );
    final canResetMetadata = cd.metadataStatus == 'found' ||
        cd.album.isNotEmpty ||
        cd.artist.isNotEmpty ||
        cd.year.isNotEmpty ||
        cd.selectedReleaseId.isNotEmpty ||
        cd.hasCover ||
        hasCustomTrackNames;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (cd.hasCover && cd.discId.isNotEmpty)
                        CoverArtWidget.networkUrl(
                          api: widget.controller.api,
                          url: widget.controller.api.cdCoverUrl(cd.discId),
                          size: 88,
                          borderRadius: 12,
                          fallbackIcon: Icons.album,
                        )
                      else
                        Container(
                          width: 88,
                          height: 88,
                          decoration: BoxDecoration(
                            color: const Color(0xFF1F2233),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(Icons.album, size: 46, color: Colors.white70),
                        ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              cd.album.isNotEmpty ? cd.album : 'Audio CD',
                              style: Theme.of(context).textTheme.titleLarge,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              cd.artist.isNotEmpty ? cd.artist : 'Unknown Artist',
                              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.white70),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              [
                                if (cd.year.isNotEmpty) cd.year,
                                '${cd.tracks.length} tracks',
                                formatDurationMs(totalMs),
                              ].join(' • '),
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Refresh online metadata',
                        icon: const Icon(Icons.refresh),
                        onPressed: _busy || importing ? null : () => _refreshLookup(),
                      ),
                      IconButton(
                        tooltip: 'Eject CD',
                        icon: const Icon(Icons.eject),
                        onPressed: _busy ? null : _eject,
                      ),
                    ],
                  ),
                  if (cd.releases.length > 1) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      value: cd.releases.any((r) => r.id == cd.selectedReleaseId)
                          ? cd.selectedReleaseId
                          : null,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'MusicBrainz Release',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: cd.releases
                          .map((r) => DropdownMenuItem(
                                value: r.id,
                                child: Text(
                                  [
                                    r.title,
                                    if (r.date.isNotEmpty) r.date,
                                    if (r.country.isNotEmpty) r.country,
                                  ].join(' • '),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ))
                          .toList(),
                      onChanged: importing
                          ? null
                          : (val) {
                              if (val != null) _refreshLookup(releaseId: val);
                            },
                    ),
                  ],
                  if (cd.metadataStatus == 'loading') ...[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(),
                    const SizedBox(height: 4),
                    Text(
                      'Looking up track names and cover art...',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54),
                    ),
                  ] else if (cd.metadataStatus == 'error') ...[
                    const SizedBox(height: 10),
                    Text(
                      'Online lookup temporarily failed. Tap Refresh to try again, or enter Artist & Album when importing.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.amberAccent),
                    ),
                  ] else if (cd.metadataStatus == 'not_found') ...[
                    const SizedBox(height: 10),
                    Text(
                      'Album not found online. You can still play directly or enter Artist & Album when importing.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.amberAccent),
                    ),
                  ],
                  if (!cd.ffmpegAvailable) ...[
                    const SizedBox(height: 8),
                    Text(
                      'ffmpeg was not found on the server. Direct CD playback works, but importing is disabled.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.orangeAccent),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (job != null && (job.active || job.error.isNotEmpty || job.phase == 'done'))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            job.active
                                ? 'Importing ${job.completedTracks + 1} of ${job.totalTracks}: ${job.currentTitle}'
                                : (job.error.isNotEmpty
                                    ? 'Import failed: ${job.error}'
                                    : 'Imported ${job.completedTracks} track${job.completedTracks == 1 ? '' : 's'} to library'),
                            style: Theme.of(context).textTheme.titleSmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (job.active)
                          TextButton(
                            onPressed: () => widget.controller.cancelCdImport(),
                            child: const Text('Cancel'),
                          ),
                      ],
                    ),
                    if (job.active) ...[
                      const SizedBox(height: 6),
                      LinearProgressIndicator(value: job.overallProgress.clamp(0.0, 1.0)),
                      const SizedBox(height: 4),
                      Text(
                        'Phase: ${job.phase} (${(job.overallProgress * 100).round()}%)',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: (_busy || importing || cd.tracks.isEmpty)
                    ? null
                    : () => _playTrack(cd.tracks.first.number),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Play CD'),
              ),
              FilledButton.tonalIcon(
                onPressed: (_busy || importing || !cd.ffmpegAvailable || cd.tracks.isEmpty)
                    ? null
                    : () => _showImportDialog(null),
                icon: const Icon(Icons.download),
                label: const Text('Import All'),
              ),
              if (_selectedTracks.isNotEmpty)
                FilledButton.tonalIcon(
                  onPressed: (_busy || importing || !cd.ffmpegAvailable)
                      ? null
                      : () => _showImportDialog(_selectedTracks.toList()..sort()),
                  icon: const Icon(Icons.library_add),
                  label: Text('Import Selected (${_selectedTracks.length})'),
                ),
              if (canResetMetadata)
                OutlinedButton.icon(
                  onPressed: (_busy || importing) ? null : _resetMetadata,
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('Reset Names'),
                ),
              TextButton(
                onPressed: importing || cd.tracks.isEmpty
                    ? null
                    : () {
                        setState(() {
                          if (_selectedTracks.length == cd.tracks.length) {
                            _selectedTracks.clear();
                          } else {
                            _selectedTracks
                              ..clear()
                              ..addAll(cd.tracks.map((t) => t.number));
                          }
                        });
                      },
                child: Text(_selectedTracks.length == cd.tracks.length ? 'Clear' : 'Select All'),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            itemCount: cd.tracks.length,
            itemBuilder: (context, index) {
              final t = cd.tracks[index];
              final expectedSha = 'cd:${cd.discId}:${t.number.toString().padLeft(2, '0')}';
              final isPlaying = currentSha == expectedSha;
              final checked = _selectedTracks.contains(t.number);

              return ListTile(
                leading: Checkbox(
                  value: checked,
                  onChanged: importing
                      ? null
                      : (val) {
                          setState(() {
                            if (val == true) {
                              _selectedTracks.add(t.number);
                            } else {
                              _selectedTracks.remove(t.number);
                            }
                          });
                        },
                ),
                title: Text(
                  '${t.number.toString().padLeft(2, '0')}. ${t.title}',
                  style: isPlaying
                      ? TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        )
                      : null,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  [
                    if (t.artist.isNotEmpty) t.artist,
                    formatDurationMs(t.durationMs),
                  ].join(' • '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (t.imported)
                      const Padding(
                        padding: EdgeInsets.only(right: 6),
                        child: Chip(
                          label: Text('Imported'),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    IconButton(
                      tooltip: 'Play track ${t.number}',
                      icon: Icon(isPlaying ? Icons.equalizer : Icons.play_arrow),
                      onPressed: importing ? null : () => _playTrack(t.number),
                    ),
                  ],
                ),
                onTap: importing ? null : () => _playTrack(t.number),
              );
            },
          ),
        ),
      ],
    );
  }
}
