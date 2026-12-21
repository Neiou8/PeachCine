import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/platform/player.dart';

void main() {
  group('WebVTT timeline shifting', () {
    test(
      'shifts HH:MM:SS.mmm and MM:SS.mmm cues while preserving metadata blocks',
      () {
        const sample =
            'WEBVTT\n\n'
            'NOTE\n'
            '00:00:01.000 --> 00:00:02.000\n'
            'comment must not be modified\n\n'
            'STYLE\n'
            '::cue { color: white; }\n\n'
            'REGION\n'
            'id:top width:40%\n\n'
            '1\n'
            '00:00:01.250 --> 00:00:03.750 align:middle line:85%\n'
            '第一句字幕\n\n'
            '59:59.700 --> 59:59.900\n'
            '跨小时字幕\n';

        final shiftedForward = shiftWebVtt(sample, 0.5);
        expect(
          shiftedForward,
          contains(
            'NOTE\n00:00:01.000 --> 00:00:02.000\ncomment must not be modified',
          ),
        );
        expect(shiftedForward, contains('STYLE\n::cue { color: white; }'));
        expect(shiftedForward, contains('REGION\nid:top width:40%'));
        expect(
          shiftedForward,
          contains('00:00:01.750 --> 00:00:04.250 align:middle line:85%'),
        );
        expect(shiftedForward, contains('01:00:00.200 --> 01:00:00.400'));
        expect(shiftedForward, contains('第一句字幕'));
        expect(shiftedForward, contains('跨小时字幕'));
      },
    );

    test('clamps start to 00:00:00.000 and drops cues whose end <= 0', () {
      const sample =
          'WEBVTT\n\n'
          'cue-early\n'
          '00:00:00.400 --> 00:00:01.200\n'
          '极早字幕\n\n'
          'cue-exact-zero\n'
          '00:00:01.000 --> 00:00:02.500\n'
          '恰好归零字幕\n\n'
          'cue-survive\n'
          '00:01.000 --> 00:03.500\n'
          '开场白\n';

      final shifted = shiftWebVtt(sample, -2.5);
      expect(shifted, isNot(contains('cue-early')));
      expect(shifted, isNot(contains('极早字幕')));
      expect(shifted, isNot(contains('cue-exact-zero')));
      expect(shifted, isNot(contains('恰好归零字幕')));
      expect(shifted, isNot(contains('00:00:00.000 --> 00:00:00.000')));
      expect(
        shifted,
        contains('cue-survive\n00:00:00.000 --> 00:00:01.000\n开场白'),
      );
    });

    test('clamps offset range to [-10.0s, +10.0s] with 0.5s step', () {
      expect(clampSubtitleOffsetMs(-15000), -10000);
      expect(clampSubtitleOffsetMs(15000), 10000);
      expect(clampSubtitleOffsetMs(740), 500);
      expect(clampSubtitleOffsetMs(760), 1000);
      expect(formatSubtitleOffset(0), '0.0s');
      expect(formatSubtitleOffset(500), '+0.5s');
      expect(formatSubtitleOffset(-2500), '-2.5s');
      expect(formatSubtitleOffset(12000), '+10.0s');

      const sample = 'WEBVTT\n\n00:00:12.000 --> 00:00:15.000\n台词\n';
      expect(shiftWebVtt(sample, 0.0), same(sample));
      expect(
        shiftWebVtt(sample, 20.0),
        contains('00:00:22.000 --> 00:00:25.000'),
      );
      expect(
        shiftWebVtt(sample, -20.0),
        contains('00:00:02.000 --> 00:00:05.000'),
      );
    });

    test('preserves UTF-8 BOM and CRLF line endings when shifting', () {
      const crlf =
          '\uFEFFWEBVTT\r\n\r\n00:00:05.000 --> 00:00:07.000\r\nHello\r\n';
      final shifted = shiftWebVtt(crlf, -1.5);
      expect(
        shifted,
        '\uFEFFWEBVTT\r\n\r\n00:00:03.500 --> 00:00:05.500\r\nHello\r\n',
      );
    });

    test('timestamp parsing handles valid and invalid strings', () {
      expect(parseVttTimestampMs('01:02:03.456'), 3723456);
      expect(parseVttTimestampMs('02:03.456'), 123456);
      expect(parseVttTimestampMs('invalid'), isNull);
      expect(formatVttTimestampMs(-500), '00:00:00.000');
    });
  });

  group('SubtitleOffsetCoordinator serialization', () {
    test(
      'converges to 0.0s when reset is queued while +0.5s is in flight',
      () async {
        final coordinator = SubtitleOffsetCoordinator();
        final applied = <int>[];
        var nativeOffset = 0;
        final firstGate = Completer<void>();

        final epoch1 = coordinator.bumpEpoch();
        final op1 = coordinator.enqueue(() async {
          await firstGate.future;
          nativeOffset = 500;
          applied.add(500);
        });

        final epoch2 = coordinator.bumpEpoch();
        final op2 = coordinator.enqueue(() async {
          if (epoch2 != coordinator.epoch || nativeOffset == 0) return;
          nativeOffset = 0;
          applied.add(0);
        });

        expect(epoch1, lessThan(epoch2));
        firstGate.complete();
        await Future.wait([op1, op2]);

        expect(applied, [500, 0]);
        expect(nativeOffset, 0);
      },
    );

    test(
      'restores previous track effective offset when track switch fails within debounce window',
      () {
        final appliedOffsets = <String, int>{'track-a': 0};
        String? selectedSubtitle = 'track-a';
        var displayedOffsetMs = 0;

        // User taps +0.5s; 220ms debounce has not committed to native yet.
        displayedOffsetMs = clampSubtitleOffsetMs(
          displayedOffsetMs + subtitleOffsetStepMs,
        );
        Timer? debounceTimer = Timer(
          const Duration(milliseconds: 220),
          () => appliedOffsets['track-a'] = displayedOffsetMs,
        );

        // Within 220ms, user selects track-b; pending debounce is canceled.
        debounceTimer.cancel();
        debounceTimer = null;
        try {
          throw StateError('download failed');
        } on StateError {
          displayedOffsetMs = resolvedSubtitleOffsetMs(
            selectedSubtitle,
            appliedOffsets,
          );
        }

        expect(selectedSubtitle, 'track-a');
        expect(appliedOffsets['track-a'], 0);
        expect(displayedOffsetMs, 0);

        // Also restores non-zero effective offset if track-a previously applied +1.0s.
        appliedOffsets['track-a'] = 1000;
        displayedOffsetMs = 1500;
        expect(
          resolvedSubtitleOffsetMs(selectedSubtitle, appliedOffsets),
          1000,
        );
        expect(resolvedSubtitleOffsetMs('off', appliedOffsets), 0);
        expect(resolvedSubtitleOffsetMs(null, appliedOffsets), 0);
      },
    );
  });

  group('Seek step parsing', () {
    test('accepts 5/10/15/30 and falls back to 10 for invalid input', () {
      expect(parseSeekStepSeconds('5'), 5);
      expect(parseSeekStepSeconds('10'), 10);
      expect(parseSeekStepSeconds(' 15 '), 15);
      expect(parseSeekStepSeconds('30'), 30);

      expect(parseSeekStepSeconds(null), 10);
      expect(parseSeekStepSeconds(''), 10);
      expect(parseSeekStepSeconds('0'), 10);
      expect(parseSeekStepSeconds('20'), 10);
      expect(parseSeekStepSeconds('-5'), 10);
      expect(parseSeekStepSeconds('abc'), 10);
    });
  });

  group('Next sibling selection', () {
    final part1 = SiblingAsset({'id': 101, 'name': '作品 A', 'part_label': '1'});
    final part2 = SiblingAsset({'id': 102, 'name': '作品 A', 'part_label': '2'});
    final bonus = SiblingAsset({'id': 103, 'name': '作品 A', 'part_label': '特典'});
    final ed1 = SiblingAsset({
      'id': 201,
      'name': '作品 B',
      'edition_label': '标准版',
    });
    final ed2 = SiblingAsset({
      'id': 202,
      'name': '作品 B',
      'edition_label': '无码版',
    });
    final ed1Part1 = SiblingAsset({
      'id': 301,
      'name': '作品 C',
      'edition_label': '无码版',
      'part_label': '1',
    });
    final ed1Part2 = SiblingAsset({
      'id': 302,
      'name': '作品 C',
      'edition_label': '无码版',
      'part_label': '2',
    });
    final ed2Part1 = SiblingAsset({
      'id': 303,
      'name': '作品 C',
      'edition_label': '标准版',
      'part_label': '1',
    });

    test('returns next part in order and null for non-part editions', () {
      expect(nextSiblingAsset(const [], 101), isNull);
      expect(nextSiblingAsset([part1], 101), isNull);

      final list = [part1, part2, bonus];
      expect(nextSiblingAsset(list, 101)?.id, 102);
      expect(nextSiblingAsset(list, 102)?.id, 103);
      expect(nextSiblingAsset(list, 103), isNull);
      expect(nextSiblingAsset(list, 999), isNull);

      // Different editions without part labels must not auto-advance.
      expect(nextSiblingAsset([ed1, ed2], 201), isNull);

      // Multi-part within same edition advances, but does not cross editions.
      final mixed = [ed1Part1, ed1Part2, ed2Part1];
      expect(nextSiblingAsset(mixed, 301)?.id, 302);
      expect(nextSiblingAsset(mixed, 302), isNull);
    });
  });

  group('Audio track parsing', () {
    test('parses tracks with mediaGeneration, id, language, and channels', () {
      final tracks = parseAudioTracks([
        {
          'mediaGeneration': 3,
          'groupIndex': 0,
          'trackIndex': 0,
          'id': 'audio-1',
          'language': 'ja',
          'label': '',
          'channels': 2,
          'bitrate': 192000,
          'codec': 'audio/mp4a-latm',
          'selected': true,
          'supported': true,
          'override': false,
        },
        {
          'mediaGeneration': 3,
          'groupIndex': 1,
          'trackIndex': 0,
          'id': 'audio-2',
          'language': 'zh-CN',
          'label': '导演评论音轨',
          'channels': 6,
          'bitrate': 640000,
          'codec': 'audio/ac3',
          'selected': false,
          'supported': true,
          'override': false,
        },
        'ignored',
      ]);

      expect(tracks, hasLength(2));
      expect(tracks[0].mediaGeneration, 3);
      expect(tracks[0].id, 'audio-1');
      expect(tracks[0].displayTitle(1), '日语 · 音轨 1');
      expect(tracks[0].detailText, '立体声 · 192 kbps · MP4A-LATM');
      expect(tracks[1].id, 'audio-2');
      expect(tracks[1].displayTitle(2), '导演评论音轨 · 中文');
      expect(tracks[1].detailText, '5.1 声道 · 640 kbps · AC3');
    });
  });

  group('360dp portrait layout', () {
    testWidgets(
      'PlayerControlBar fits 360dp single row for all seek step options',
      (tester) async {
        for (final step in seekStepOptions) {
          await tester.binding.setSurfaceSize(const Size(360, 640));
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: PlayerControlBar(
                    ready: true,
                    playing: true,
                    canSeek: true,
                    fullscreen: false,
                    showSubtitle: true,
                    subtitleActive: true,
                    speed: 1.25,
                    seekStepSeconds: step,
                    onPlayPause: () {},
                    onReplay10: () {},
                    onForward10: () {},
                    onSpeedOpened: () {},
                    onSpeedCanceled: () {},
                    onSpeedSelected: (_) {},
                    onSubtitle: () {},
                    onAudio: () {},
                    onFullscreen: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: 'seekStep=$step');
          expect(find.byTooltip('后退 $step 秒'), findsOneWidget);
          expect(find.byTooltip('前进 $step 秒'), findsOneWidget);

          final playCenter = tester.getCenter(find.byTooltip('暂停'));
          final replayCenter = tester.getCenter(find.byTooltip('后退 $step 秒'));
          final forwardCenter = tester.getCenter(find.byTooltip('前进 $step 秒'));
          final audioCenter = tester.getCenter(find.byTooltip('音轨'));
          final fullCenter = tester.getCenter(find.byTooltip('全屏'));
          expect((playCenter.dy - replayCenter.dy).abs(), lessThan(1.0));
          expect((playCenter.dy - forwardCenter.dy).abs(), lessThan(1.0));
          expect((playCenter.dy - audioCenter.dy).abs(), lessThan(1.0));
          expect((playCenter.dy - fullCenter.dy).abs(), lessThan(1.0));
          expect(replayCenter.dx, lessThan(forwardCenter.dx));
          expect(forwardCenter.dx, lessThan(playCenter.dx));
          expect(playCenter.dx, lessThan(audioCenter.dx));
          expect(audioCenter.dx, lessThan(fullCenter.dx));
          // Play/pause button sits at physical horizontal center (180dp on 360dp surface).
          expect(playCenter.dx, closeTo(180.0, 2.0));
        }

        // Narrow 280dp + 2.0x textScale with 1.25x speed still fits without overflow.
        await tester.binding.setSurfaceSize(const Size(280, 640));
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(280, 640),
                textScaler: TextScaler.linear(2.0),
              ),
              child: Scaffold(
                body: PlayerControlBar(
                  ready: true,
                  playing: true,
                  canSeek: true,
                  fullscreen: true,
                  showSubtitle: true,
                  subtitleActive: false,
                  speed: 1.25,
                  onPlayPause: () {},
                  onReplay10: () {},
                  onForward10: () {},
                  onSpeedOpened: () {},
                  onSpeedCanceled: () {},
                  onSpeedSelected: (_) {},
                  onSubtitle: () {},
                  onAudio: () {},
                  onFullscreen: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tester.getCenter(find.byTooltip('暂停')).dx, closeTo(140.0, 2.0));
        await tester.binding.setSurfaceSize(null);
      },
    );

    testWidgets('UpNextOverlay fits 360dp width and dispatches actions', (
      tester,
    ) async {
      var played = false;
      var canceled = false;
      await tester.binding.setSurfaceSize(const Size(360, 640));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(10),
              child: Align(
                alignment: Alignment.bottomRight,
                child: UpNextOverlay(
                  countdownSeconds: 5,
                  label: '无码版 · 第 2 卷（很长的分卷标签测试）',
                  onPlayNow: () => played = true,
                  onCancel: () => canceled = true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('5 秒后播放下一卷'), findsOneWidget);
      await tester.tap(find.text('立即播放'));
      await tester.tap(find.text('取消'));
      expect(played, isTrue);
      expect(canceled, isTrue);
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets(
      'ActionFeedbackPill truncates long labels cleanly at 360dp and 2.0x text',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 640));
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  size: Size(360, 640),
                  textScaler: TextScaler.linear(2.0),
                ),
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 20),
                    child: ActionFeedbackPill(
                      icon: Icons.audiotrack_rounded,
                      label: '音轨 · 导演解说与全景声杜比音效超长名称防溢出测试',
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(ActionFeedbackPill), findsOneWidget);
        await tester.binding.setSurfaceSize(null);
      },
    );
  });
}
