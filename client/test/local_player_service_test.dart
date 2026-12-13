import 'package:dropdeck_client/core/local_player_service.dart';
import 'package:dropdeck_client/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LocalPlayerService', () {
    test('uses gapless concatenating queue when gapless is enabled', () async {
      final engine = NoopLocalPlaybackEngine();
      final player = LocalPlayerService(engine: engine);
      addTearDown(player.dispose);

      const t1 = LocalTrack(
        filePath: '/music/01.mp3',
        filename: '01.mp3',
        ext: '.mp3',
        fileSize: 100,
      );
      const t2 = LocalTrack(
        filePath: '/music/02.mp3',
        filename: '02.mp3',
        ext: '.mp3',
        fileSize: 100,
      );

      await player.setMode(gapless: true);
      await player.playQueue(const [t1, t2], startIndex: 0);

      expect(player.state.gapless, isTrue);
      expect(player.state.isPlaying, isTrue);
      expect(engine.lastGaplessPaths, ['/music/01.mp3', '/music/02.mp3']);
      expect(engine.lastSinglePath, isNull);

      await player.setMode(gapless: false);
      expect(player.state.gapless, isFalse);
      expect(engine.lastSinglePath, '/music/01.mp3');
    });
  });
}
