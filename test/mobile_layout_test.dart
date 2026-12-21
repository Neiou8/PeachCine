import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/features/common.dart';
import 'package:peachcine/platform/player.dart';
import 'package:peachcine/platform/seek_gesture.dart';
import 'package:peachcine/theme/peach_theme.dart';

void main() {
  test('horizontal seek uses a fixed origin and cancels in the dead zone', () {
    const gesture = SeekGesture(60000, 50, 90000);
    expect(gesture.target(100), 72500);
    expect(gesture.target(46), isNull);
    expect(gesture.target(25), 53750);
    expect(gesture.target(400), 90000);
    expect(gesture.target(-300), 0);
  });

  testWidgets('catalog cards fit narrow widths and scaled Chinese captions', (
    tester,
  ) async {
    for (final width in [360.0, 425.0, 800.0]) {
      for (final scale in [1.0, 1.3, 1.5]) {
        await tester.binding.setSurfaceSize(Size(width, 640));
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 640),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: CustomScrollView(
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.all(12),
                        sliver: SliverLayoutBuilder(
                          builder: (context, constraints) => SliverGrid(
                            gridDelegate: responsiveGrid(
                              context,
                              constraints.crossAxisExtent,
                            ),
                            delegate: SliverChildListDelegate(const [
                              AssetCard(
                                Asset(
                                  id: 1,
                                  name: '一段很长的中文作品标题用于检查两行文字的排版和底部边界',
                                  code: 'TEST-001',
                                  duration: 1250,
                                ),
                              ),
                            ]),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: '$width at scale $scale',
        );
      }
    }
    await tester.binding.setSurfaceSize(null);
  });

  test('duplicate-id subtitle tracks never mark unplayable track selected', () {
    final disabled = SubtitleTrack({
      'id': 'sidecar:dup',
      'label': '简体中文',
      'name': 'movie.srt',
      'format': 'srt',
      'note': '不在正片所在目录',
      'src': '/api/assets/1/subtitles/0',
      'playable': false,
    });
    final playable = SubtitleTrack({
      'id': 'sidecar:dup',
      'label': '简体中文',
      'name': 'movie.srt',
      'format': 'srt',
      'note': '',
      'src': '/api/assets/1/subtitles/1',
      'playable': true,
    });
    final all = [disabled, playable];
    expect(isSubtitleTrackSelected(disabled, 'sidecar:dup'), isFalse);
    expect(isSubtitleTrackSelected(playable, 'sidecar:dup'), isTrue);
    expect(subtitleTrackDetails(disabled, all), contains('不在正片所在目录'));
    expect(subtitleTrackDetails(playable, all), 'SRT · movie.srt');
  });

  test('spokenPlaybackTime formats readable Chinese durations', () {
    expect(spokenPlaybackTime(45000), '45 秒');
    expect(spokenPlaybackTime(185000), '3 分 5 秒');
    expect(spokenPlaybackTime(3912000), '1 小时 5 分 12 秒');
  });

  testWidgets('player control bar fits 360dp portrait in a single row', (
    tester,
  ) async {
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
    final replayX = tester.getCenter(find.byTooltip('后退 10 秒')).dx;
    final forwardX = tester.getCenter(find.byTooltip('前进 10 秒')).dx;
    final speedX = tester.getCenter(find.byTooltip('播放倍速')).dx;
    final playCenter = tester.getCenter(find.byTooltip('暂停'));
    final subX = tester.getCenter(find.byTooltip('字幕')).dx;
    final audioX = tester.getCenter(find.byTooltip('音轨')).dx;
    final fullCenter = tester.getCenter(find.byTooltip('全屏'));
    expect((playCenter.dy - fullCenter.dy).abs(), lessThan(1.0));
    expect(replayX, lessThan(forwardX));
    expect(forwardX, lessThan(speedX));
    expect(speedX, lessThan(playCenter.dx));
    expect(playCenter.dx, lessThan(subX));
    expect(subX, lessThan(audioX));
    expect(audioX, lessThan(fullCenter.dx));
    await tester.binding.setSurfaceSize(null);
  });

  test(
    'isPlaybackFinished marks ended or >=95% of >=60s videos as watched',
    () {
      expect(isPlaybackFinished(1000, 10000, true), isTrue);
      expect(isPlaybackFinished(57000, 60000, false), isTrue);
      expect(isPlaybackFinished(56000, 60000, false), isFalse);
      expect(isPlaybackFinished(29000, 30000, false), isFalse);
    },
  );

  testWidgets(
    'portrait poster cards with watched badge fit 360dp and 1.5x text',
    (tester) async {
      for (final scale in [1.0, 1.5]) {
        await tester.binding.setSurfaceSize(const Size(360, 720));
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: PeachTheme.dark,
              home: Scaffold(
                body: MediaQuery(
                  data: MediaQueryData(
                    size: const Size(360, 720),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: CustomScrollView(
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.all(16),
                        sliver: SliverLayoutBuilder(
                          builder: (context, constraints) => SliverGrid(
                            gridDelegate: responsiveGrid(
                              context,
                              constraints.crossAxisExtent,
                              layout: CatalogLayout.poster,
                            ),
                            delegate: SliverChildListDelegate(const [
                              AssetCard(
                                Asset(
                                  id: 1,
                                  name: '竖版海报模式下长标题与已看角标排版测试',
                                  code: 'POST-001',
                                  duration: 7520,
                                ),
                                poster: true,
                                watched: true,
                              ),
                            ]),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('已看'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'poster scale $scale');
      }
      await tester.binding.setSurfaceSize(null);
    },
  );

  test('video resize mode cycling and sibling labels behave as expected', () {
    expect(nextVideoResizeMode('fit'), 'zoom');
    expect(nextVideoResizeMode('zoom'), 'fill');
    expect(nextVideoResizeMode('fill'), 'fit');
    expect(videoResizeModeLabel('fit'), '适应');
    expect(videoResizeModeLabel('zoom'), '铺满裁切');
    expect(videoResizeModeLabel('fill'), '拉伸');
    expect(
      SiblingAsset({'id': 1, 'name': 'A', 'edition_label': '无码版'}).displayLabel,
      '无码版',
    );
    expect(
      SiblingAsset({'id': 2, 'name': 'B', 'part_label': '2'}).displayLabel,
      '第 2 卷',
    );
    expect(
      SiblingAsset({'id': 3, 'name': 'C', 'part_label': '特典'}).displayLabel,
      '特典',
    );
  });
}
