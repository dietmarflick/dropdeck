import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/controller.dart';
import '../../core/models.dart';

class _UploadCandidate {
  final File file;
  final String name;
  double progress = 0;
  String status = 'Ready';
  Track? uploadedTrack;

  _UploadCandidate(this.file) : name = p.basename(file.path);
}

class UploadScreen extends StatefulWidget {
  final DropDeckController controller;

  const UploadScreen({super.key, required this.controller});

  @override
  State<UploadScreen> createState() => _UploadScreenState();
}

class _UploadScreenState extends State<UploadScreen> {
  final List<_UploadCandidate> _items = [];
  bool _busy = false;

  Future<void> _pickFiles() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['flac', 'mp3', 'wav', 'ogg'],
    );
    if (result == null) return;

    setState(() {
      for (final f in result.files) {
        if (f.path != null) {
          _items.add(_UploadCandidate(File(f.path!)));
        }
      }
    });
  }

  Future<void> _uploadAll({bool playFirst = false}) async {
    if (_busy || _items.isEmpty) return;
    setState(() => _busy = true);
    Track? firstTrack;

    for (final item in _items) {
      if (item.uploadedTrack != null) {
        firstTrack ??= item.uploadedTrack;
        continue;
      }
      try {
        setState(() => item.status = 'Hashing...');
        final sha = await widget.controller.api.computeFileSha256(item.file);

        setState(() => item.status = 'Checking server...');
        final check = await widget.controller.api.checkTrack(sha, item.name);
        if (check.exists && check.track != null) {
          setState(() {
            item.progress = 1.0;
            item.status = 'Deduplicated (already on server)';
            item.uploadedTrack = check.track;
          });
          firstTrack ??= check.track;
          continue;
        }

        setState(() => item.status = 'Uploading...');
        final track = await widget.controller.api.uploadFile(
          item.file,
          onProgress: (prog) {
            if (mounted) setState(() => item.progress = prog);
          },
        );
        setState(() {
          item.progress = 1.0;
          item.status = 'Uploaded';
          item.uploadedTrack = track;
        });
        firstTrack ??= track;
      } catch (e) {
        setState(() => item.status = 'Error: $e');
      }
    }

    if (playFirst && firstTrack != null) {
      await widget.controller.api.playTrack(firstTrack.sha256);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('Local Music Upload', style: Theme.of(context).textTheme.headlineSmall),
              const Spacer(),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _pickFiles,
                icon: const Icon(Icons.folder_open),
                label: const Text('Select Files'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _items.isEmpty
                ? const Center(child: Text('Pick local FLAC, MP3, WAV, or OGG files to upload.'))
                : ListView.separated(
                    itemCount: _items.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.audio_file),
                                  const SizedBox(width: 8),
                                  Expanded(child: Text(item.name, overflow: TextOverflow.ellipsis)),
                                  if (!_busy)
                                    IconButton(
                                      icon: const Icon(Icons.close, size: 18),
                                      onPressed: () => setState(() => _items.removeAt(index)),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              LinearProgressIndicator(value: item.progress),
                              const SizedBox(height: 4),
                              Text(item.status, style: Theme.of(context).textTheme.bodySmall),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: (_busy || _items.isEmpty) ? null : () => _uploadAll(playFirst: false),
                  icon: const Icon(Icons.cloud_upload),
                  label: const Text('Upload'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: (_busy || _items.isEmpty) ? null : () => _uploadAll(playFirst: true),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Upload & Play'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
