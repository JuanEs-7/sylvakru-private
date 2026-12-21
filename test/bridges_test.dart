import 'package:flutter_test/flutter_test.dart';
import 'package:sylvakru/base/services/jam_bridge_models.dart';
import 'package:sylvakru/base/services/jam_bridge_service.dart';
import 'package:sylvakru/base/services/lyric.dart';
import 'package:sylvakru/base/services/lyric_bridge_service.dart';

void main() {
  group('LyricBridge helpers & serialization', () {
    test('normalizes valid http/https URLs and rejects invalid inputs', () {
      expect(
        LyricBridgeService.normalizeUrl('https://lyrics.example.com/'),
        'https://lyrics.example.com',
      );
      expect(
        LyricBridgeService.normalizeUrl('  http://192.168.1.20:8765  '),
        'http://192.168.1.20:8765',
      );
      expect(LyricBridgeService.normalizeUrl(''), isNull);
      expect(LyricBridgeService.normalizeUrl('ftp://invalid'), isNull);
    });

    test('LyricLine preserves romanized and translates through map roundtrip', () {
      final line = LyricLine(
        const Duration(milliseconds: 140),
        '그날 이후로 난 이렇게 살고',
        const [],
      )
        ..translates = ['Desde aquel día vivo así']
        ..romanized = 'geunal ihuro nan ireoke salgo';

      final restored = LyricLine.fromMap(line.toMap());
      expect(restored.start, const Duration(milliseconds: 140));
      expect(restored.text, '그날 이후로 난 이렇게 살고');
      expect(restored.translates, ['Desde aquel día vivo así']);
      expect(restored.romanized, 'geunal ihuro nan ireoke salgo');
    });
  });

  group('JamBridge URL, code & deep-link parsing', () {
    test('normalizes server URLs', () {
      expect(
        JamBridgeSessionManager.normalizeUrl('https://jam.example.com/'),
        'https://jam.example.com',
      );
      expect(
        JamBridgeSessionManager.normalizeUrl('http://192.168.1.20:8766'),
        'http://192.168.1.20:8766',
      );
      expect(JamBridgeSessionManager.normalizeUrl('not-a-url'), isNull);
    });

    test('normalizes and formats 6-character room codes', () {
      expect(JamBridgeSessionManager.normalizeRoomCode(' pv9-je7 '), 'PV9JE7');
      expect(JamBridgeSessionManager.formatDisplayCode('pv9je7'), 'PV9-JE7');
    });

    test('extracts invite codes from sylvakru://, jambridge://, and https:// links', () {
      expect(
        JamBridgeSessionManager.extractInviteCode(
          Uri.parse('sylvakru://jam/PV9JE7'),
        ),
        'PV9JE7',
      );
      expect(
        JamBridgeSessionManager.extractInviteCode(
          Uri.parse('jambridge://join/ab1-2cd'),
        ),
        'AB12CD',
      );
      expect(
        JamBridgeSessionManager.extractInviteCode(
          Uri.parse('https://jam.example.com/join/XYZ789'),
        ),
        'XYZ789',
      );
      expect(
        JamBridgeSessionManager.extractInviteCode(
          Uri.parse('https://jam.example.com/health'),
        ),
        isNull,
      );
    });
  });

  group('JamClockMath & JamPlaybackAnchorDto', () {
    test('computes NTP offset symmetrically', () {
      // Server is 500ms ahead of client, 40ms RTT (20ms each way)
      final offset = JamClockMath.computeOffsetMs(
        t1ClientSend: 1000,
        t2ServerRecv: 1520,
        t3ServerSend: 1525,
        t4ClientRecv: 1045,
      );
      expect(offset, 500);
    });

    test('pickBestOffsetMs selects lowest-RTT sample and median works', () {
      expect(
        JamClockMath.pickBestOffsetMs(const [
          JamClockSample(offsetMs: 800, rttMs: 240),
          JamClockSample(offsetMs: 495, rttMs: 28),
          JamClockSample(offsetMs: 620, rttMs: 110),
        ]),
        495,
      );
      expect(JamClockMath.median([120, 480, 500, 510, 9999]), 500);
      expect(JamClockMath.median(const []), 0);
    });

    test('drift threshold honors 700ms tolerance', () {
      expect(
        JamClockMath.shouldCorrectDrift(
          localPosMs: 10000,
          expectedPosMs: 10500,
          thresholdMs: 700,
        ),
        isFalse,
      );
      expect(
        JamClockMath.shouldCorrectDrift(
          localPosMs: 10000,
          expectedPosMs: 10900,
          thresholdMs: 700,
        ),
        isTrue,
      );
    });

    test('JamPlaybackAnchorDto handles future scheduled starts and paused anchors', () {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final paused = JamPlaybackAnchorDto(
        isPlaying: false,
        anchorPositionMs: 42000,
        anchorServerTimeMs: nowMs - 10000,
        playbackRate: 1.0,
      );
      expect(paused.expectedPositionMs(0, nowLocalMs: nowMs), 42000);

      // Future anchor (1500ms ahead): clamps expected position to anchorPositionMs
      final scheduled = JamPlaybackAnchorDto(
        isPlaying: true,
        anchorPositionMs: 12000,
        anchorServerTimeMs: nowMs + 1500,
        playbackRate: 1.0,
      );
      expect(scheduled.scheduledDelayMs(0, nowLocalMs: nowMs), 1500);
      expect(scheduled.expectedPositionMs(0, nowLocalMs: nowMs), 12000);

      final playing = JamPlaybackAnchorDto(
        isPlaying: true,
        anchorPositionMs: 10000,
        anchorServerTimeMs: nowMs - 5000,
        playbackRate: 1.0,
      );
      final expected = playing.expectedPositionMs(0, nowLocalMs: nowMs);
      expect(expected, 15000);
    });
  });
}
