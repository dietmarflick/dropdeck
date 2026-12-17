import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'models.dart';

/// Abstraction over local audio playback so production uses [JustAudioPlaybackEngine]
/// (with native ExoPlayer/AVPlayer gapless support) while tests use [NoopLocalPlaybackEngine].
abstract class LocalPlaybackEngine {
  Stream<Duration> get positionStream;
  Stream<Duration?> get durationStream;
  Stream<bool> get playingStream;
  Stream<int?> get currentIndexStream;
  Stream<void> get trackCompletedStream;

  Future<void> setGaplessQueue(List<String> filePaths, {required int initialIndex});
  Future<void> setSingleFile(String filePath);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position, {int? index});
  Future<void> seekToNext();
  Future<void> seekToPrevious();
  Future<void> setVolume(double volume);
  Future<void> setShuffleMode(bool enabled);
  Future<void> setRepeatMode(String repeat); // off | one | all
  Future<void> dispose();
}

class JustAudioPlaybackEngine implements LocalPlaybackEngine {
  final ja.AudioPlayer _player = ja.AudioPlayer();
  final StreamController<void> _completedCtrl = StreamController<void>.broadcast();
  StreamSubscription<ja.PlayerState>? _stateSub;

  JustAudioPlaybackEngine() {
    _stateSub = _player.playerStateStream.listen((st) {
      if (st.processingState == ja.ProcessingState.completed) {
        _completedCtrl.add(null);
      }
    });
  }

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<Duration?> get durationStream => _player.durationStream;

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  Stream<int?> get currentIndexStream => _player.currentIndexStream;

  @override
  Stream<void> get trackCompletedStream => _completedCtrl.stream;

  @override
  Future<void> setGaplessQueue(List<String> filePaths, {required int initialIndex}) async {
    final source = ja.ConcatenatingAudioSource(
      useLazyPreparation: true,
      children: filePaths.map((path) => ja.AudioSource.file(path)).toList(),
    );
    await _player.setAudioSource(source, initialIndex: initialIndex);
  }

  @override
  Future<void> setSingleFile(String filePath) async {
    await _player.setFilePath(filePath);
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position, {int? index}) =>
      _player.seek(position, index: index);

  @override
  Future<void> seekToNext() => _player.seekToNext();

  @override
  Future<void> seekToPrevious() => _player.seekToPrevious();

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume.clamp(0.0, 1.0));

  @override
  Future<void> setShuffleMode(bool enabled) => _player.setShuffleModeEnabled(enabled);

  @override
  Future<void> setRepeatMode(String repeat) {
    switch (repeat) {
      case 'one':
        return _player.setLoopMode(ja.LoopMode.one);
      case 'all':
        return _player.setLoopMode(ja.LoopMode.all);
      default:
        return _player.setLoopMode(ja.LoopMode.off);
    }
  }

  @override
  Future<void> dispose() async {
    await _stateSub?.cancel();
    await _completedCtrl.close();
    await _player.dispose();
  }
}

class NoopLocalPlaybackEngine implements LocalPlaybackEngine {
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration?>.broadcast();
  final _playCtrl = StreamController<bool>.broadcast();
  final _idxCtrl = StreamController<int?>.broadcast();
  final _doneCtrl = StreamController<void>.broadcast();

  List<String> lastGaplessPaths = const [];
  String? lastSinglePath;
  int currentIndex = 0;
  bool playing = false;
  double volume = 0.85;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;
  @override
  Stream<Duration?> get durationStream => _durCtrl.stream;
  @override
  Stream<bool> get playingStream => _playCtrl.stream;
  @override
  Stream<int?> get currentIndexStream => _idxCtrl.stream;
  @override
  Stream<void> get trackCompletedStream => _doneCtrl.stream;

  @override
  Future<void> setGaplessQueue(List<String> filePaths, {required int initialIndex}) async {
    lastGaplessPaths = List<String>.from(filePaths);
    lastSinglePath = null;
    currentIndex = initialIndex;
    _idxCtrl.add(initialIndex);
  }

  @override
  Future<void> setSingleFile(String filePath) async {
    lastSinglePath = filePath;
    lastGaplessPaths = const [];
  }

  @override
  Future<void> play() async {
    playing = true;
    _playCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    playing = false;
    _playCtrl.add(false);
  }

  @override
  Future<void> stop() async {
    playing = false;
    _playCtrl.add(false);
  }

  @override
  Future<void> seek(Duration position, {int? index}) async {
    if (index != null) {
      currentIndex = index;
      _idxCtrl.add(index);
    }
    _posCtrl.add(position);
  }

  @override
  Future<void> seekToNext() async {
    if (lastGaplessPaths.isNotEmpty && currentIndex + 1 < lastGaplessPaths.length) {
      currentIndex++;
      _idxCtrl.add(currentIndex);
    }
  }

  @override
  Future<void> seekToPrevious() async {
    if (lastGaplessPaths.isNotEmpty && currentIndex > 0) {
      currentIndex--;
      _idxCtrl.add(currentIndex);
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    this.volume = volume;
  }

  @override
  Future<void> setShuffleMode(bool enabled) async {}

  @override
  Future<void> setRepeatMode(String repeat) async {}

  @override
  Future<void> dispose() async {
    await _posCtrl.close();
    await _durCtrl.close();
    await _playCtrl.close();
    await _idxCtrl.close();
    await _doneCtrl.close();
  }
}

/// Manages local device playback, queue state, and gapless vs non-gapless transitions,
/// exposing the same [PlayerState] model used by the remote WebSocket stream.
class LocalPlayerService extends ChangeNotifier {
  final LocalPlaybackEngine _engine;
  final Random _random = Random();

  final List<LocalTrack> _localQueue = [];
  PlayerState _state = const PlayerState();
  bool _engineUsingGaplessList = false;

  StreamSubscription? _posSub;
  StreamSubscription? _durSub;
  StreamSubscription? _playSub;
  StreamSubscription? _idxSub;
  StreamSubscription? _doneSub;

  LocalPlayerService({LocalPlaybackEngine? engine})
      : _engine = engine ??
            (kIsWeb ? NoopLocalPlaybackEngine() : JustAudioPlaybackEngine()) {
    _posSub = _engine.positionStream.listen((pos) {
      if (_state.status != 'stopped') {
        _state = _state.copyWith(positionMs: pos.inMilliseconds);
        notifyListeners();
      }
    });
    _durSub = _engine.durationStream.listen((dur) {
      if (dur != null && dur.inMilliseconds > 0) {
        _state = _state.copyWith(durationMs: dur.inMilliseconds);
        notifyListeners();
      }
    });
    _playSub = _engine.playingStream.listen((isPlaying) {
      if (_state.status == 'stopped' && !isPlaying) return;
      _state = _state.copyWith(status: isPlaying ? 'playing' : 'paused');
      notifyListeners();
    });
    _idxSub = _engine.currentIndexStream.listen((idx) {
      if (_engineUsingGaplessList && idx != null && idx >= 0 && idx < _localQueue.length) {
        final lt = _localQueue[idx];
        _state = _state.copyWith(
          queueIndex: idx,
          currentTrack: lt.toTrack(),
          durationMs: lt.durationMs > 0 ? lt.durationMs : _state.durationMs,
        );
        notifyListeners();
      }
    });
    _doneSub = _engine.trackCompletedStream.listen((_) {
      _handleCompleted();
    });
  }

  PlayerState get state => _state;

  Future<void> playQueue(List<LocalTrack> tracks, {int startIndex = 0}) async {
    _localQueue
      ..clear()
      ..addAll(tracks);
    if (_localQueue.isEmpty) {
      await queueClear();
      return;
    }
    final idx = startIndex.clamp(0, _localQueue.length - 1);
    await _loadAndPlayAt(idx);
  }

  Future<void> playTrack(LocalTrack track) async {
    final existingIdx = _localQueue.indexWhere((t) => t.filePath == track.filePath);
    if (existingIdx >= 0) {
      await _loadAndPlayAt(existingIdx);
      return;
    }
    _localQueue.add(track);
    await _loadAndPlayAt(_localQueue.length - 1);
  }

  Future<void> queueAdd(LocalTrack track) async {
    _localQueue.add(track);
    _syncQueueState();
    if (_state.gapless && _state.status != 'stopped') {
      await _reloadGaplessKeepingPosition();
    }
  }

  Future<void> queuePlayNext(LocalTrack track) async {
    if (_localQueue.isEmpty || _state.queueIndex < 0) {
      _localQueue.add(track);
    } else {
      final insertAt = (_state.queueIndex + 1).clamp(0, _localQueue.length);
      _localQueue.insert(insertAt, track);
    }
    _syncQueueState();
    if (_state.gapless && _state.status != 'stopped') {
      await _reloadGaplessKeepingPosition();
    }
  }

  Future<void> queueRemove(int index) async {
    if (index < 0 || index >= _localQueue.length) return;
    _localQueue.removeAt(index);

    var qIdx = _state.queueIndex;
    if (_localQueue.isEmpty) {
      await queueClear();
      return;
    }
    if (index < qIdx) {
      qIdx--;
      _state = _state.copyWith(
        queueIndex: qIdx,
        queue: _localQueue.map((e) => e.toTrack()).toList(),
      );
      notifyListeners();
      if (_state.gapless && _state.status != 'stopped') {
        await _reloadGaplessKeepingPosition();
      }
    } else if (index == qIdx) {
      if (qIdx >= _localQueue.length) qIdx = 0;
      if (_state.isPlaying) {
        await _loadAndPlayAt(qIdx);
      } else {
        await _engine.stop();
        _state = _state.copyWith(
          status: 'stopped',
          queueIndex: qIdx,
          currentTrack: _localQueue[qIdx].toTrack(),
          queue: _localQueue.map((e) => e.toTrack()).toList(),
          positionMs: 0,
        );
        notifyListeners();
      }
    } else {
      _syncQueueState();
      if (_state.gapless && _state.status != 'stopped') {
        await _reloadGaplessKeepingPosition();
      }
    }
  }

  Future<void> removeFilePaths(Set<String> filePaths) async {
    if (filePaths.isEmpty || _localQueue.isEmpty) return;
    for (var i = _localQueue.length - 1; i >= 0; i--) {
      if (filePaths.contains(_localQueue[i].filePath)) {
        await queueRemove(i);
      }
    }
  }

  Future<void> queueClear() async {
    await _engine.stop();
    _localQueue.clear();
    _engineUsingGaplessList = false;
    _state = _state.copyWith(
      status: 'stopped',
      clearCurrentTrack: true,
      queueIndex: -1,
      queue: const [],
      positionMs: 0,
      durationMs: 0,
    );
    notifyListeners();
  }

  Future<void> pause() async {
    await _engine.pause();
    _state = _state.copyWith(status: 'paused');
    notifyListeners();
  }

  Future<void> resume() async {
    if (_state.status == 'stopped' && _localQueue.isNotEmpty) {
      final idx = _state.queueIndex >= 0 && _state.queueIndex < _localQueue.length
          ? _state.queueIndex
          : 0;
      await _loadAndPlayAt(idx);
      return;
    }
    await _engine.play();
    _state = _state.copyWith(status: 'playing');
    notifyListeners();
  }

  Future<void> stop() async {
    await _engine.stop();
    _state = _state.copyWith(status: 'stopped', positionMs: 0);
    notifyListeners();
  }

  Future<void> next() async {
    if (_localQueue.isEmpty) return;
    if (_engineUsingGaplessList) {
      await _engine.seekToNext();
      return;
    }
    final nextIdx = _nextIndex();
    if (nextIdx < 0) {
      await stop();
      return;
    }
    await _loadAndPlayAt(nextIdx);
  }

  Future<void> previous() async {
    if (_localQueue.isEmpty) return;
    if (_state.positionMs > 3000) {
      await seek(0);
      return;
    }
    if (_engineUsingGaplessList) {
      await _engine.seekToPrevious();
      return;
    }
    var prevIdx = _state.queueIndex - 1;
    if (prevIdx < 0) {
      prevIdx = _state.repeat == 'all' ? _localQueue.length - 1 : 0;
    }
    await _loadAndPlayAt(prevIdx);
  }

  Future<void> seek(int positionMs) async {
    final clamped = positionMs < 0 ? 0 : positionMs;
    await _engine.seek(Duration(milliseconds: clamped));
    _state = _state.copyWith(positionMs: clamped);
    notifyListeners();
  }

  Future<void> setVolume(double volume) async {
    final v = volume.clamp(0.0, 1.0);
    await _engine.setVolume(v);
    _state = _state.copyWith(volume: v);
    notifyListeners();
  }

  Future<void> setMode({bool? shuffle, String? repeat, bool? gapless}) async {
    final prevGapless = _state.gapless;
    final nextShuffle = shuffle ?? _state.shuffle;
    final nextRepeat = repeat ?? _state.repeat;
    final nextGapless = gapless ?? _state.gapless;

    _state = _state.copyWith(
      shuffle: nextShuffle,
      repeat: nextRepeat,
      gapless: nextGapless,
    );
    await _engine.setShuffleMode(nextShuffle);
    await _engine.setRepeatMode(nextRepeat);
    notifyListeners();

    if (prevGapless != nextGapless && _localQueue.isNotEmpty && _state.status != 'stopped') {
      await _reloadGaplessKeepingPosition();
    }
  }

  Future<void> _loadAndPlayAt(int index) async {
    if (index < 0 || index >= _localQueue.length) return;
    final current = _localQueue[index];
    _state = _state.copyWith(
      status: 'playing',
      queueIndex: index,
      currentTrack: current.toTrack(),
      queue: _localQueue.map((e) => e.toTrack()).toList(),
      positionMs: 0,
      durationMs: current.durationMs,
    );
    notifyListeners();

    await _engine.setVolume(_state.volume);
    await _engine.setShuffleMode(_state.shuffle);
    await _engine.setRepeatMode(_state.repeat);

    if (_state.gapless) {
      _engineUsingGaplessList = true;
      await _engine.setGaplessQueue(
        _localQueue.map((e) => e.filePath).toList(),
        initialIndex: index,
      );
    } else {
      _engineUsingGaplessList = false;
      await _engine.setSingleFile(current.filePath);
    }
    await _engine.play();
  }

  Future<void> _reloadGaplessKeepingPosition() async {
    final idx = _state.queueIndex;
    if (idx < 0 || idx >= _localQueue.length) return;
    final posMs = _state.positionMs;
    final wasPlaying = _state.isPlaying;

    if (_state.gapless) {
      _engineUsingGaplessList = true;
      await _engine.setGaplessQueue(
        _localQueue.map((e) => e.filePath).toList(),
        initialIndex: idx,
      );
    } else {
      _engineUsingGaplessList = false;
      await _engine.setSingleFile(_localQueue[idx].filePath);
    }
    if (posMs > 0) {
      await _engine.seek(Duration(milliseconds: posMs));
    }
    if (wasPlaying) {
      await _engine.play();
    }
  }

  Future<void> _handleCompleted() async {
    if (_engineUsingGaplessList) {
      // ConcatenatingAudioSource handles track transitions and LoopMode internally;
      // completed means the whole playlist finished.
      _state = _state.copyWith(status: 'stopped', positionMs: 0);
      notifyListeners();
      return;
    }

    if (_state.repeat == 'one' && _state.queueIndex >= 0 && _state.queueIndex < _localQueue.length) {
      await _loadAndPlayAt(_state.queueIndex);
      return;
    }
    final nextIdx = _nextIndex();
    if (nextIdx < 0) {
      _state = _state.copyWith(status: 'stopped', positionMs: 0);
      notifyListeners();
      return;
    }
    await _loadAndPlayAt(nextIdx);
  }

  int _nextIndex() {
    if (_localQueue.isEmpty) return -1;
    if (_state.shuffle && _localQueue.length > 1) {
      var cand = _state.queueIndex;
      while (cand == _state.queueIndex) {
        cand = _random.nextInt(_localQueue.length);
      }
      return cand;
    }
    if (_state.queueIndex + 1 < _localQueue.length) {
      return _state.queueIndex + 1;
    }
    if (_state.repeat == 'all') return 0;
    return -1;
  }

  void _syncQueueState() {
    _state = _state.copyWith(queue: _localQueue.map((e) => e.toTrack()).toList());
    notifyListeners();
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _durSub?.cancel();
    _playSub?.cancel();
    _idxSub?.cancel();
    _doneSub?.cancel();
    _engine.dispose();
    super.dispose();
  }
}
