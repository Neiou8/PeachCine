import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/data/repository.dart';
import 'package:peachcine/features/browse.dart';
import 'package:peachcine/features/gallery_stats.dart';
import 'package:peachcine/platform/player.dart';
import 'package:peachcine/theme/peach_theme.dart';

class _FakeSubtitleStatsApi extends PeachApi {
  _FakeSubtitleStatsApi({
    ServerAddress? server,
    this.searchHandler,
    this.filesHandler,
    this.downloadHandler,
    this.itemHandler,
    this.statsHandler,
    this.wantsHandler,
    this.playHandler,
    this.activityHandler,
    this.failStats = false,
  }) : super(server ?? ServerAddress('127.0.0.1', 8900), 'token');

  final Future<Json> Function(Map<String, dynamic> params)? searchHandler;
  final Future<Json> Function(String path, Map<String, dynamic> params)?
  filesHandler;
  final Future<String?> Function(String path, Map<String, dynamic> params)?
  downloadHandler;
  final Future<Json> Function(int id)? itemHandler;
  final Future<Json> Function()? statsHandler;
  final Future<Json> Function()? wantsHandler;
  final Future<Json> Function(Json body)? playHandler;
  final Future<Json> Function(Json body)? activityHandler;
  final bool failStats;

  final List<String> getPaths = [];
  final List<(String method, String path, Json body)> writes = [];

  @override
  Future<T?> read<T>(
    String path, {
    Map<String, dynamic> params = const {},
    ResponseType? type,
  }) async {
    getPaths.add(path);
    if (path.startsWith('/api/subtitles/subtitlecat/') &&
        type == ResponseType.plain) {
      if (downloadHandler != null) {
        return (await downloadHandler!(path, params)) as T?;
      }
      return 'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n你好世界\n' as T;
    }
    return null;
  }

  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    getPaths.add(path);
    if (path == '/api/subtitles/search') {
      if (searchHandler != null) return searchHandler!(params);
      return {
        'results': [
          {
            'id': 'c3ViLTE',
            'title': 'ABC-123 中文字幕',
            'languages': ['zh-Hans', 'zh-Hant'],
            'format': 'SRT',
          },
        ],
        'more': false,
        'source': 'SubtitleCat',
      };
    }
    if (path.startsWith('/api/subtitles/subtitlecat/')) {
      if (filesHandler != null) return filesHandler!(path, params);
      return {
        'files': [
          {
            'index': 0,
            'name': 'ABC-123-zh-CN.srt',
            'language': 'zh-Hans',
            'playable': true,
          },
          {
            'index': 1,
            'name': 'ABC-123-zh-TW.srt',
            'language': 'zh-Hant',
            'playable': true,
          },
        ],
      };
    }
    if (path == '/api/stream-plan') {
      return {'src': '/stream?id=${params['id'] ?? '1'}', 'protocol': 'range'};
    }
    if (path == '/api/assets/1/subtitles') {
      return {'subtitles': const []};
    }
    if (path == '/api/item') {
      final id = int.tryParse('${params['id']}') ?? 1;
      if (itemHandler != null) return itemHandler!(id);
      return {
        'id': id,
        'code': 'ABC-123',
        'name': '测试影片',
        'medium': 'video',
        'duration': 3600,
        'o_count': 0,
      };
    }
    if (path == '/api/stats') {
      if (failStats) throw const PeachFailure(offlineMessage, offline: true);
      if (statsHandler != null) return statsHandler!();
      return {
        'attribution': {'videos': 10},
        'consumption': {
          'played': 4,
          'play_seconds': 7200,
          'seen': 2,
          'o_total': 5,
          'skimmed': 1,
        },
        'replays': [
          {'k': 1, 'n': 3},
          {'k': 3, 'n': 1},
        ],
        'play_activity': {
          'days': [
            {
              'date': DateTime.now().toIso8601String().substring(0, 10),
              'count': 2,
            },
          ],
          'hours': [
            {'weekday': 1, 'hour': 22, 'count': 4},
          ],
        },
        'recent': [
          {
            'id': 1,
            'kind': 'library',
            'name': '远程热播片',
            'code': 'ABC-123',
            'play_seconds': 2400,
            'duration': 3600,
            'max_reached': 0.9,
            'leave_ratio': 0.65,
            'o_count': 2,
            'last_played': DateTime.now().millisecondsSinceEpoch / 1000,
          },
        ],
      };
    }
    if (path == '/api/tops') {
      return {'performers': const [], 'studios': const []};
    }
    if (path == '/api/wants') {
      if (wantsHandler != null) return wantsHandler!();
      return {'items': const [], 'has_more': false};
    }
    if (path == '/api/items' ||
        path == '/api/player/recent' ||
        path == '/api/related') {
      return {'items': const [], 'has_more': false};
    }
    return {};
  }

  @override
  Future<Json> postJson(
    String path,
    Json body, {
    CancelToken? cancelToken,
  }) async {
    final violation = PeachApi.validateWrite('POST', path, body);
    if (violation != null) throw PeachFailure(violation);
    if (!writeGate()) throw const PeachFailure('Peach 同步已关闭');
    writes.add(('POST', path, Map<String, dynamic>.from(body)));
    if (path == '/api/play' && playHandler != null) {
      return playHandler!(body);
    }
    if (path == '/api/activity' && activityHandler != null) {
      return activityHandler!(body);
    }
    return {'ok': true};
  }

  @override
  Future<Json> putJson(
    String path,
    Json body, {
    Map<String, dynamic> params = const {},
    CancelToken? cancelToken,
  }) async {
    final violation = PeachApi.validateWrite('PUT', path, body);
    if (violation != null) throw PeachFailure(violation);
    if (!writeGate()) throw const PeachFailure('Peach 同步已关闭');
    writes.add(('PUT', path, Map<String, dynamic>.from(body)));
    return {'ok': true};
  }
}

void main() {
  group('在线字幕搜索与缓存', () {
    test('校验关键词与 ID、下载并缓存 WebVTT，支持离线复用及错误提示映射', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _FakeSubtitleStatsApi();
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      await expectLater(
        () => repo.searchOnlineSubtitles('ab'),
        throwsA(isA<PeachFailure>()),
      );
      expect(api.getPaths, isEmpty);

      final searchRes = await repo.searchOnlineSubtitles('ABC-123');
      expect(searchRes.results, hasLength(1));
      expect(searchRes.results.first.title, 'ABC-123 中文字幕');

      final files = await repo.onlineSubtitleFiles('c3ViLTE');
      expect(files, hasLength(2));
      expect(subtitleLanguageLabel(files.first.language), '简体中文');
      expect(subtitleLanguageLabel(files.last.language), '繁体中文');

      final downloaded = await repo.downloadOnlineSubtitle(
        1,
        'c3ViLTE',
        files.first,
        displayName: 'ABC-123',
      );
      expect(downloaded.track.isCachedOnline, isTrue);
      expect(downloaded.text, contains('WEBVTT'));

      final cachedList = await repo.cachedOnlineSubtitles(1);
      expect(cachedList, hasLength(1));
      expect(cachedList.first.id, downloaded.track.id);

      // 离线复用直接走 subtitle_cache，不再发网络请求
      api.getPaths.clear();
      final replayed = await repo.subtitle(1, cachedList.first);
      expect(replayed, contains('你好世界'));
      expect(api.getPaths, isEmpty);

      // 404 与服务端错误码映射
      final oldApi = _FakeSubtitleStatsApi(
        searchHandler: (_) async =>
            throw const PeachFailure('not found', status: 404),
      );
      final oldRepo = Repository(oldApi, db);
      addTearDown(oldRepo.dispose);
      addTearDown(oldApi.close);
      await expectLater(
        () => oldRepo.searchOnlineSubtitles('ABC-123'),
        throwsA(
          isA<PeachFailure>().having(
            (e) => e.message,
            'message',
            contains('暂不支持在线字幕搜索'),
          ),
        ),
      );

      final unreachableApi = _FakeSubtitleStatsApi(
        searchHandler: (_) async => throw const PeachFailure(
          'unreachable',
          status: 400,
          code: 'errors.subtitleSearch.unreachable',
        ),
      );
      final unreachableRepo = Repository(unreachableApi, db);
      addTearDown(unreachableRepo.dispose);
      addTearDown(unreachableApi.close);
      await expectLater(
        () => unreachableRepo.searchOnlineSubtitles('ABC-123'),
        throwsA(
          isA<PeachFailure>().having(
            (e) => e.message,
            'message',
            contains('代理设置'),
          ),
        ),
      );
    });

    testWidgets('播放器不自动触发在线搜索，手动点在线搜索后可选择简中字幕并加载', (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final db = PeachDatabase(NativeDatabase.memory());
      final api = _FakeSubtitleStatsApi();
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      final messenger = tester.binding.defaultBinaryMessenger;
      const playerChannel = MethodChannel('app.peachcine.android/player');
      const eventsChannel = MethodChannel('app.peachcine.android/events');
      Map<Object?, Object?>? appliedSubtitleArgs;
      messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        (_) async => null,
      );
      messenger.setMockMethodCallHandler(eventsChannel, (_) async => null);
      messenger.setMockMethodCallHandler(playerChannel, (call) async {
        if (call.method == 'getDecodeCapabilities') return '';
        if (call.method == 'setSubtitle') {
          appliedSubtitleArgs = call.arguments as Map<Object?, Object?>?;
          return true;
        }
        return null;
      });
      addTearDown(() {
        for (final ch in [
          playerChannel,
          eventsChannel,
          SystemChannels.platform_views,
        ]) {
          messenger.setMockMethodCallHandler(ch, null);
        }
      });
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [repoProvider.overrideWithValue(repo)],
          child: MaterialApp(
            theme: PeachTheme.dark,
            home: const PlayerPage(
              id: 1,
              title: '测试影片',
              follow: false,
              initial: 0,
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      // 未手动点搜索前，绝不调用 /api/subtitles/search
      expect(api.getPaths.contains('/api/subtitles/search'), isFalse);

      await tester.tap(find.byTooltip('字幕'));
      await tester.pumpAndSettle();
      expect(find.text('在线搜索字幕'), findsOneWidget);

      await tester.tap(find.text('在线搜索字幕'));
      await tester.pumpAndSettle();
      expect(api.getPaths, contains('/api/subtitles/search'));
      expect(find.text('ABC-123 中文字幕'), findsOneWidget);

      // 点击多语言条目后展开语言芯片，选择简体中文
      await tester.tap(find.text('ABC-123 中文字幕'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ActionChip, '简体中文'), findsOneWidget);

      await tester.tap(find.widgetWithText(ActionChip, '简体中文'));
      await tester.pumpAndSettle();

      expect(appliedSubtitleArgs, isNotNull);
      expect('${appliedSubtitleArgs!['id']}', startsWith('online:c3ViLTE:0:'));
      expect('${appliedSubtitleArgs!['text']}', contains('你好世界'));
    });
  });

  group('真实观看数据采集与双向同步', () {
    test('本机记录播放次数、真实观看时长与拖动次数，开启同步后双向对齐 Peach', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _FakeSubtitleStatsApi(
        activityHandler: (body) async {
          expect(body['id'], 10);
          expect(body['delta'], closeTo(45.0, 0.01));
          expect(body['seeks'], 3);
          return {
            'ok': true,
            'play_seconds': 300.0,
            'seek_count': 8,
            'max_reached': 0.85,
            'leave_ratio': 0.5,
          };
        },
        itemHandler: (id) async => {
          'id': id,
          'code': 'XYZ-999',
          'name': '详情同步片',
          'medium': 'video',
          'duration': 3600,
          'play_count': 4,
          'play_seconds': 1800.0,
          'seek_count': 12,
          'max_reached': 0.75,
          'leave_ratio': 0.5,
          'o_count': 1,
        },
      );
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      // 同步关闭时：仅写本机，不发任何写请求
      await repo.recordPlay(10, 0, '本地测试片');
      await repo.savePosition(
        10,
        1800000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 30000,
        seeks: 2,
      );
      expect(api.writes, isEmpty);
      final localOnly = await repo.assetWatchStats(10);
      expect(localOnly, isNotNull);
      expect(localOnly!.playCount, 1);
      expect(localOnly.playSeconds, closeTo(30.0, 0.01));
      expect(localOnly.seekCount, 2);
      expect(localOnly.maxReached, closeTo(0.5, 0.01));

      // 开启同步后：推送真实 delta + seeks，并按服务端回执对齐权威累计值
      await repo.setSyncEnabled(true);
      await repo.savePosition(
        10,
        1800000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 45000,
        seeks: 3,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final activityCalls = api.writes.where((w) => w.$2 == '/api/activity');
      expect(activityCalls, isNotEmpty);
      final aligned = await repo.assetWatchStats(10);
      // 保留关闭同步期间的 30s / 2 次跳转本机专属增量，与远端权威值叠加展示
      expect(aligned!.playSeconds, closeTo(330.0, 0.01));
      expect(aligned.seekCount, 10);
      expect(aligned.maxReached, closeTo(0.85, 0.01));

      // 详情镜像拉取远端真实观看数据
      await repo.detail(20);
      final mirrored = await repo.assetWatchStats(20);
      expect(mirrored, isNotNull);
      expect(mirrored!.playCount, 4);
      expect(mirrored.playSeconds, closeTo(1800.0, 0.01));
      expect(mirrored.seekCount, 12);
      expect(mirrored.maxReached, closeTo(0.75, 0.01));

      // 全量双向同步 Phase 6 从 /api/stats 拉取最近真实观看并缓存
      final report = await repo.syncWithPeach();
      expect(report.pulledWatchStats, greaterThanOrEqualTo(1));
      final pulledFromStats = await repo.assetWatchStats(1);
      expect(pulledFromStats, isNotNull);
      expect(pulledFromStats!.playSeconds, closeTo(2400.0, 0.01));
      expect(pulledFromStats.maxReached, closeTo(0.9, 0.01));
      expect(await repo.cachedRemoteWatchStats(), isNotNull);
    });

    testWidgets('StatsPage 与 ItemPage 正常渲染真实观看数据，离线时优雅降级本机统计', (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final db = PeachDatabase(NativeDatabase.memory());
      final api = _FakeSubtitleStatsApi(
        itemHandler: (id) async => {
          'id': id,
          'code': 'STAT-001',
          'name': '真实统计详情片',
          'medium': 'video',
          'duration': 3600,
          'play_count': 3,
          'play_seconds': 600.0,
          'seek_count': 9,
          'max_reached': 0.85,
          'leave_ratio': 0.85,
          'o_count': 0,
        },
      );
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [repoProvider.overrideWithValue(repo)],
          child: MaterialApp(theme: PeachTheme.dark, home: const StatsPage()),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.text('真实观看数据'), findsOneWidget);
      expect(find.text('2.0 小时'), findsOneWidget);
      expect(find.text('标记已看'), findsOneWidget);
      expect(find.text('最近真实观看'), findsOneWidget);
      expect(find.text('远程热播片'), findsOneWidget);
      expect(find.text('重刷分布'), findsOneWidget);
      expect(find.text('常看时段 22:00–00:00'), findsOneWidget);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [repoProvider.overrideWithValue(repo)],
          child: MaterialApp(theme: PeachTheme.dark, home: const ItemPage(99)),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.text('真实观看数据'), findsOneWidget);
      expect(find.text('播放 3 次'), findsOneWidget);
      expect(find.text('真实观看 10 分钟'), findsOneWidget);
      expect(find.text('实看 17%'), findsOneWidget);
      expect(find.text('最远进度 85%'), findsOneWidget);
      expect(find.text('跳转 9 次'), findsOneWidget);
      expect(find.text('快进略看'), findsOneWidget);

      // 离线场景下 StatsPage 优雅降级展示本机统计
      final offlineApi = _FakeSubtitleStatsApi(failStats: true);
      final offlineRepo = Repository(offlineApi, db);
      addTearDown(offlineRepo.dispose);
      addTearDown(offlineApi.close);
      await offlineRepo.recordPlay(77, 0, '离线本地记录片');
      await offlineRepo.savePosition(
        77,
        900000,
        3600000,
        false,
        deltaMs: 600000,
        seeks: 4,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [repoProvider.overrideWithValue(offlineRepo)],
          child: MaterialApp(theme: PeachTheme.dark, home: const StatsPage()),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.text('本机观影统计'), findsOneWidget);
      expect(find.text('离线本地记录片'), findsOneWidget);
    });

    test('关闭同步期间的本机观看记录在开启同步并收到远端零值时不会被覆盖（P1 #1）', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _FakeSubtitleStatsApi(
        itemHandler: (id) async => {
          'id': id,
          'code': 'ZERO-001',
          'name': '远端零值片',
          'medium': 'video',
          'duration': 1800,
          'play_count': 0,
          'play_seconds': 0.0,
          'seek_count': 0,
          'max_reached': 0.0,
          'leave_ratio': 0.0,
          'o_count': 0,
        },
      );
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      // 同步关闭时记录本机观看
      await repo.recordPlay(31, 0, '远端零值片');
      await repo.savePosition(
        31,
        900000,
        1800000,
        false,
        deltaMs: 30000,
        seeks: 2,
      );
      expect(api.writes, isEmpty);

      // 开启同步并打开详情（远端返回全 0）
      await repo.setSyncEnabled(true);
      await repo.detail(31);
      final afterDetail = await repo.assetWatchStats(31);
      expect(afterDetail, isNotNull);
      expect(afterDetail!.playCount, 1);
      expect(afterDetail.playSeconds, closeTo(30.0, 0.01));
      expect(afterDetail.seekCount, 2);
      expect(afterDetail.maxReached, closeTo(0.5, 0.01));
    });

    test('活动请求断连进入待对账态后，通过 GET /api/item 对账不重复计数且保留后续新增量（P1 #2）', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      var activityAttempts = 0;
      var serverPlaySeconds = 0.0;
      var serverSeeks = 0;
      final api = _FakeSubtitleStatsApi(
        activityHandler: (body) async {
          activityAttempts++;
          final delta = (body['delta'] as num).toDouble();
          final seeks = (body['seeks'] as num).toInt();
          serverPlaySeconds += delta;
          serverSeeks += seeks;
          if (activityAttempts == 1) {
            // 服务端已入账，但回执丢失（不确定写结果）
            throw const PeachFailure(
              offlineMessage,
              offline: true,
              uncertain: true,
            );
          }
          return {
            'ok': true,
            'play_seconds': serverPlaySeconds,
            'seek_count': serverSeeks,
            'max_reached': 0.6,
            'leave_ratio': 0.6,
          };
        },
        itemHandler: (id) async => {
          'id': id,
          'code': 'REC-001',
          'name': '断连对账片',
          'medium': 'video',
          'duration': 3600,
          'play_count': 1,
          'play_seconds': serverPlaySeconds,
          'seek_count': serverSeeks,
          'max_reached': 0.5,
          'leave_ratio': 0.5,
          'o_count': 0,
        },
      );
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      await repo.setSyncEnabled(true);
      await repo.savePosition(
        42,
        1800000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 45000,
        seeks: 3,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(activityAttempts, 1);
      expect(serverPlaySeconds, closeTo(45.0, 0.01));

      // 断连期间又看 20s + 1 次跳转（不立即触发网络，模拟离线保存后手动同步）
      await repo.savePosition(
        42,
        1820000,
        3600000,
        false,
        syncRemote: false,
        deltaMs: 20000,
        seeks: 1,
      );

      // 联网双向同步：应先通过 GET /api/item 对账旧的 45s，再仅补发新的 20s + 1 seek，不重复发 45s
      await repo.syncWithPeach();
      expect(activityAttempts, 2);
      expect(serverPlaySeconds, closeTo(65.0, 0.01));
      expect(serverSeeks, 4);
      final stats = await repo.assetWatchStats(42);
      expect(stats!.playSeconds, closeTo(65.0, 0.01));
      expect(stats.seekCount, 4);
    });

    test('不同服务器共享数据库时观看统计与缓存完全隔离（P1 #3）', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      final apiA = _FakeSubtitleStatsApi(
        server: ServerAddress('127.0.0.1', 8900),
      );
      final apiB = _FakeSubtitleStatsApi(
        server: ServerAddress('127.0.0.1', 8901),
      );
      final repoA = Repository(apiA, db);
      final repoB = Repository(apiB, db);
      addTearDown(repoA.dispose);
      addTearDown(repoB.dispose);
      addTearDown(apiA.close);
      addTearDown(apiB.close);
      addTearDown(db.close);

      await repoA.recordPlay(1, 0, '服 A 影片');
      await repoA.savePosition(1, 600000, 3600000, false, deltaMs: 120000);
      await repoA.setSyncEnabled(true);
      await repoA.syncWithPeach();

      expect((await repoA.assetWatchStats(1))?.playSeconds, greaterThan(0));
      expect(await repoA.cachedRemoteWatchStats(), isNotNull);

      // 服 B 不应读到服 A 的 asset_watch_stats 或缓存快照
      expect(await repoB.assetWatchStats(1), isNull);
      expect(await repoB.cachedRemoteWatchStats(), isNull);
    });

    test('晚到的旧 /api/item 响应不会覆盖较新的 /api/stats 观看数据（P2 #1）', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      final itemGate = Completer<Json>();
      final api = _FakeSubtitleStatsApi(
        itemHandler: (id) => itemGate.future,
        statsHandler: () async => {
          'attribution': {'videos': 1},
          'consumption': {'played': 1, 'play_seconds': 120},
          'recent': [
            {
              'id': 55,
              'kind': 'library',
              'name': '乱序测试片',
              'code': 'ORD-055',
              'play_seconds': 120,
              'duration': 3600,
              'max_reached': 0.5,
              'last_played': DateTime.now().millisecondsSinceEpoch / 1000,
            },
          ],
        },
      );
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      await repo.setSyncEnabled(true);
      // 先发出 /api/item 请求并挂起
      final detailFuture = repo.detail(55);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // 期间 /api/stats 返回更新后的 120s
      await repo.syncWithPeach();
      expect(
        (await repo.assetWatchStats(55))?.playSeconds,
        closeTo(120.0, 0.01),
      );

      // 放行更早发出、数值较旧的 /api/item（100s）
      itemGate.complete({
        'id': 55,
        'code': 'ORD-055',
        'name': '乱序测试片',
        'medium': 'video',
        'duration': 3600,
        'play_count': 1,
        'play_seconds': 100.0,
        'seek_count': 1,
        'max_reached': 0.3,
        'leave_ratio': 0.3,
        'o_count': 0,
      });
      await detailFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final finalStats = await repo.assetWatchStats(55);
      expect(finalStats!.playSeconds, closeTo(120.0, 0.01));
    });

    test(
      '异常时间戳与伪造 WebVTT 严格拦截，96% 未播完不写 max_reached=1.0（P2 #5 / P3 #2）',
      () async {
        expect(safeUnixSecondsToMs(1e307), isNull);
        expect(safeUnixSecondsToMs(double.nan), isNull);
        expect(safeUnixSecondsToMs(-5), isNull);
        expect(safeUnixSecondsToMs(1700000000), 1700000000000);

        expect(isValidWebVtt('WEBVTT\n\nfoo --> bar\nhello'), isFalse);
        expect(
          isValidWebVtt('WEBVTT\n\nNOTE\n00:00:01.000 --> 00:00:02.000\n'),
          isFalse,
        );
        expect(
          isValidWebVtt('WEBVTT\n\nSTYLE\n00:00:01.000 --> 00:00:02.000\n'),
          isFalse,
        );
        expect(
          isValidWebVtt('WEBVTT\n\n00:00:01.000 --> 00:00:01.000\nzero'),
          isFalse,
        );
        expect(
          isValidWebVtt('WEBVTT\n\n00:00:05.000 --> 00:00:02.000\nreversed'),
          isFalse,
        );
        expect(
          isValidWebVtt('WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nok'),
          isTrue,
        );

        final db = PeachDatabase(NativeDatabase.memory());
        final api = _FakeSubtitleStatsApi(
          downloadHandler: (_, _) async => 'WEBVTT\n\nfoo --> bar\nbroken',
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);
        addTearDown(db.close);

        await expectLater(
          () => repo.downloadOnlineSubtitle(
            1,
            'c3ViLTE',
            const OnlineSubtitleFile(
              index: 0,
              name: 'broken.srt',
              language: 'zh-Hans',
              playable: true,
            ),
          ),
          throwsA(isA<PeachFailure>()),
        );

        // 96% 已触发 finished=true 但 ended=false 时，max_reached 应保持 0.96 而非 1.0
        await repo.savePosition(
          61,
          96000,
          100000,
          true,
          ended: false,
          deltaMs: 10000,
        );
        final stats = await repo.assetWatchStats(61);
        expect(stats!.maxReached, closeTo(0.96, 0.001));
      },
    );

    testWidgets('StatsPage 容忍 1e307 异常时间戳，离线缓存显示上次同步快照并合并本机增量（P2 #4 / P2 #5）', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final db = PeachDatabase(NativeDatabase.memory());
      final api = _FakeSubtitleStatsApi(
        statsHandler: () async => {
          'attribution': {'videos': 3},
          'total_duration': 10800,
          'consumption': {'played': 1, 'play_seconds': 3600},
          'recent': [
            {
              'id': 1,
              'kind': 'library',
              'name': '远端旧记录',
              'play_seconds': 3600,
              'duration': 7200,
              'max_reached': 0.5,
              'last_played': 1e307,
            },
          ],
        },
      );
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      // 先联网同步落盘缓存（含 1e307 异常时间戳不得崩溃）
      await repo.setSyncEnabled(true);
      await repo.syncWithPeach();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [repoProvider.overrideWithValue(repo)],
          child: MaterialApp(theme: PeachTheme.dark, home: const StatsPage()),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('远端旧记录'), findsOneWidget);

      // 断网后新增本机 3600s 观看，离线打开 StatsPage 应显示「上次同步快照」并合并为 2.0 小时
      final offlineApi = _FakeSubtitleStatsApi(failStats: true);
      final offlineRepo = Repository(offlineApi, db);
      addTearDown(offlineRepo.dispose);
      addTearDown(offlineApi.close);
      await offlineRepo.setSyncEnabled(false);
      await offlineRepo.recordPlay(88, 0, '离线刚看的新片');
      await offlineRepo.savePosition(
        88,
        3600000,
        7200000,
        false,
        deltaMs: 3600000,
        seeks: 2,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [repoProvider.overrideWithValue(offlineRepo)],
          child: MaterialApp(theme: PeachTheme.dark, home: const StatsPage()),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('上次同步快照'), findsOneWidget);
      expect(find.text('2.0 小时'), findsOneWidget);
      expect(find.text('离线刚看的新片'), findsOneWidget);
    });

    testWidgets(
      '在线字幕分页绑定原关键词、下载途中关底板不误关播放器、横屏短屏2x字号无溢出、字幕偏移持久化（P2 #2 / #3 / P3 #3 / #4）',
      (tester) async {
        tester.view.physicalSize = const Size(640, 360);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final db = PeachDatabase(NativeDatabase.memory());
        final searchCalls = <Map<String, dynamic>>[];
        final downloadGate = Completer<String>();
        var holdDownload = false;
        var heldDownloadStarted = false;
        final api = _FakeSubtitleStatsApi(
          searchHandler: (params) async {
            searchCalls.add(Map<String, dynamic>.from(params));
            final offset = int.tryParse('${params['offset'] ?? 0}') ?? 0;
            return {
              'results': [
                {
                  'id': offset == 0 ? 'hit-page-1' : 'hit-page-2',
                  'title': offset == 0 ? '第一页字幕' : '第二页字幕',
                  'languages': ['zh-Hans'],
                  'format': 'SRT',
                },
              ],
              'more': offset == 0,
              'source': 'SubtitleCat',
            };
          },
          filesHandler: (_, _) async => {
            'files': [
              {
                'index': 0,
                'name': 'only-zh.srt',
                'language': 'zh-Hans',
                'playable': true,
              },
            ],
          },
          downloadHandler: (_, _) async {
            if (holdDownload) {
              heldDownloadStarted = true;
              return downloadGate.future;
            }
            return 'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n你好\n';
          },
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);
        addTearDown(db.close);

        final messenger = tester.binding.defaultBinaryMessenger;
        const playerChannel = MethodChannel('app.peachcine.android/player');
        const eventsChannel = MethodChannel('app.peachcine.android/events');
        Map<Object?, Object?>? lastSetMediaArgs;
        Map<Object?, Object?>? lastSetSubtitleArgs;
        messenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          (_) async => null,
        );
        messenger.setMockMethodCallHandler(eventsChannel, (_) async => null);
        messenger.setMockMethodCallHandler(playerChannel, (call) async {
          if (call.method == 'getDecodeCapabilities') return '';
          if (call.method == 'setMedia') {
            lastSetMediaArgs = call.arguments as Map<Object?, Object?>?;
          }
          if (call.method == 'setSubtitle') {
            lastSetSubtitleArgs = call.arguments as Map<Object?, Object?>?;
            return true;
          }
          return null;
        });
        addTearDown(() {
          for (final ch in [
            playerChannel,
            eventsChannel,
            SystemChannels.platform_views,
          ]) {
            messenger.setMockMethodCallHandler(ch, null);
          }
        });
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [repoProvider.overrideWithValue(repo)],
            child: MaterialApp(
              theme: PeachTheme.dark,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(2.0),
                  viewInsets: const EdgeInsets.only(bottom: 120),
                ),
                child: child!,
              ),
              home: const PlayerPage(
                id: 1,
                title: 'ABC-123',
                follow: false,
                initial: 0,
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        // 打开字幕菜单 -> 在线搜索字幕（横屏短屏 + 软键盘 + 2.0x 字号下无溢出）
        await tester.tap(find.byTooltip('字幕'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('在线搜索字幕'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(searchCalls, hasLength(1));
        expect(searchCalls.first['q'], 'ABC-123');

        // 改输入框文字但不点搜索，再点「加载更多」：必须仍按原关键词 ABC-123 翻页
        await tester.enterText(find.byType(TextField), 'NEW-999');
        await tester.pumpAndSettle();
        await tester.dragUntilVisible(
          find.text('加载更多'),
          find.byType(CustomScrollView),
          const Offset(0, -120),
        );
        await tester.tap(find.text('加载更多'));
        await tester.pumpAndSettle();
        expect(searchCalls, hasLength(2));
        expect(searchCalls.last['q'], 'ABC-123');
        expect(searchCalls.last['offset'], '6');

        // 挂起下载并在下载完成前关闭底板：晚到回包不得误关底层 PlayerPage
        holdDownload = true;
        await tester.dragUntilVisible(
          find.text('第一页字幕'),
          find.byType(CustomScrollView),
          const Offset(0, 120),
        );
        await tester.ensureVisible(find.text('第一页字幕'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('第一页字幕'));
        await tester.pump();
        await tester.pump();
        expect(heldDownloadStarted, isTrue);
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        downloadGate.complete(
          'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n晚到字幕\n',
        );
        await tester.pumpAndSettle();
        expect(find.byType(PlayerPage), findsOneWidget);
        expect(lastSetSubtitleArgs, isNull);

        // 正常下载并调整偏移 +0.5s，验证退出重进后按平移后的时间戳自动恢复（P3 #3）
        holdDownload = false;
        await tester.tap(find.byTooltip('字幕'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('在线搜索字幕'));
        await tester.pumpAndSettle();
        await tester.dragUntilVisible(
          find.text('第一页字幕'),
          find.byType(CustomScrollView),
          const Offset(0, -120),
        );
        await tester.ensureVisible(find.text('第一页字幕'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('第一页字幕'));
        await tester.pumpAndSettle();
        expect(lastSetSubtitleArgs, isNotNull);

        await tester.tap(find.byTooltip('字幕'));
        await tester.pumpAndSettle();
        await tester.dragUntilVisible(
          find.text('+0.5s'),
          find.byType(ListView),
          const Offset(0, -150),
        );
        await tester.ensureVisible(find.text('+0.5s'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('+0.5s'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect('${lastSetSubtitleArgs!['text']}', contains('00:00:01.500'));

        // 重建新的 PlayerPage，确认自动恢复已保存的 +0.5s 偏移
        lastSetMediaArgs = null;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [repoProvider.overrideWithValue(repo)],
            child: MaterialApp(
              theme: PeachTheme.dark,
              home: const PlayerPage(
                id: 1,
                title: 'ABC-123',
                follow: false,
                initial: 0,
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(lastSetMediaArgs, isNotNull);
        final initSub = lastSetMediaArgs!['subtitle'] as Map<Object?, Object?>?;
        expect(initSub, isNotNull);
        expect('${initSub!['text']}', contains('00:00:01.500'));
      },
    );

    test('活动未入账断连不丢计且不盲重发，播放次数回执丢失对账不重复入账（复核 P1 #1 / #2）', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      var activityCalls = 0;
      var playCalls = 0;
      var serverPlays = 0;
      final api = _FakeSubtitleStatsApi(
        activityHandler: (_) async {
          activityCalls++;
          // 模拟活动未入账但连接不确定断开
          throw const PeachFailure(
            offlineMessage,
            offline: true,
            uncertain: true,
          );
        },
        playHandler: (_) async {
          playCalls++;
          serverPlays++;
          // 模拟服务端已加 1 但回执不确定丢失
          throw const PeachFailure(
            offlineMessage,
            offline: true,
            uncertain: true,
          );
        },
        itemHandler: (id) async => {
          'id': id,
          'code': 'AMB-001',
          'name': '对账测试片',
          'medium': 'video',
          'duration': 3600,
          'play_count': serverPlays,
          'play_seconds': 0.0,
          'seek_count': 0,
          'max_reached': 0.0,
          'leave_ratio': 0.0,
          'o_count': 0,
        },
      );
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      await repo.setSyncEnabled(true);
      // 1) 活动请求未入账且回执断开
      await repo.savePosition(
        70,
        900000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 45000,
        seeks: 3,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(activityCalls, 1);

      // 2) 播放次数已入账但回执断开
      await repo.recordPlay(70, 0, '对账测试片');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(playCalls, 1);
      expect(serverPlays, 1);

      // 再次双向同步：
      // - 远端活动计数仍为 0，保留本地待确认增量，等待后续对账。
      // - 播放次数远端已升至 1：对账确认前进后清除队列，绝不再发第二次 POST /api/play
      await repo.syncWithPeach();
      expect(activityCalls, 1);
      expect(await repo.pendingSyncCount(), 1);
      expect(playCalls, 1);
      expect(serverPlays, 1);
      final stats = await repo.assetWatchStats(70);
      expect(stats, isNotNull);
      expect(stats!.playSeconds, closeTo(45.0, 0.01));
      expect(stats.seekCount, 3);
      expect(stats.playCount, 1);
    });

    test('活动回执丢失后读到旧值或部分入账均不重发，读到完整增量后完成对账', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      var activityCalls = 0;
      var serverSecs = 0.0;
      var serverSeeks = 0;
      final api = _FakeSubtitleStatsApi(
        activityHandler: (_) async {
          activityCalls++;
          if (activityCalls == 1) {
            // 第一次：请求未入账且回执断开 → 进入 ambiguous 待对账
            throw const PeachFailure(
              offlineMessage,
              offline: true,
              uncertain: true,
            );
          }
          fail('待确认的活动不得自动重发');
        },
        itemHandler: (id) async => {
          'id': id,
          'code': 'REFILL-071',
          'name': '回填重发测试片',
          'medium': 'video',
          'duration': 3600,
          'play_count': 1,
          'play_seconds': serverSecs,
          'seek_count': serverSeeks,
          'max_reached': 0.0,
          'leave_ratio': 0.0,
          'o_count': 0,
        },
      );
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      await repo.setSyncEnabled(true);
      // 第一次活动请求未入账且回执断开 → 进入 ambiguous 待对账
      await repo.savePosition(
        71,
        900000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 45000,
        seeks: 3,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(activityCalls, 1);

      final stale = await repo.syncWithPeach();
      expect(activityCalls, 1);
      expect(stale.failedWrites, greaterThan(0));
      expect(await repo.pendingSyncCount(), 1);

      serverSecs = 45.0;
      serverSeeks = 1;
      final partial = await repo.syncWithPeach();
      expect(activityCalls, 1);
      expect(partial.failedWrites, greaterThan(0));
      expect(await repo.pendingSyncCount(), 1);

      serverSeeks = 3;
      final report = await repo.syncWithPeach();
      expect(activityCalls, 1);
      expect(report.failedWrites, 0);

      final stats = await repo.assetWatchStats(71);
      expect(stats, isNotNull);
      expect(stats!.playSeconds, closeTo(45.0, 0.01));
      expect(stats.seekCount, 3);
      expect(await repo.pendingSyncCount(), 0);
    });

    test('基线缺失时跳过发送，恢复基线后正常发送（避免无基线死锁与重复）', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      var itemCalls = 0;
      var activityCalls = 0;
      var serverSecs = 0.0;
      var serverSeeks = 0;
      final api = _FakeSubtitleStatsApi(
        activityHandler: (_) async {
          activityCalls++;
          serverSecs += 45.0;
          serverSeeks += 3;
          return {
            'play_seconds': serverSecs,
            'seek_count': serverSeeks,
            'max_reached': 0.5,
            'leave_ratio': 0.0,
          };
        },
        itemHandler: (id) async {
          itemCalls++;
          if (itemCalls == 1) {
            // 首次发送前基线获取失败 → 跳过本次发送，不产生无基线 ambiguous
            throw const PeachFailure(offlineMessage, offline: true);
          }
          return {
            'id': id,
            'code': 'NOBASE-072',
            'name': '基线缺失测试片',
            'medium': 'video',
            'duration': 3600,
            'play_count': 1,
            'play_seconds': serverSecs,
            'seek_count': serverSeeks,
            'max_reached': 0.0,
            'leave_ratio': 0.0,
            'o_count': 0,
          };
        },
      );
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      await repo.setSyncEnabled(true);
      await repo.savePosition(
        72,
        900000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 45000,
        seeks: 3,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // 基线获取失败 → 本次不发送活动，保留增量待重试
      expect(activityCalls, 0);

      // 同步：恢复基线后正常发送，一次入账，不重复
      final report = await repo.syncWithPeach();
      expect(activityCalls, 1);
      expect(serverSecs, closeTo(45.0, 0.01));
      expect(serverSeeks, 3);
      expect(report.failedWrites, 0);
      expect(await repo.pendingSyncCount(), 0);
    });

    test('切服后旧 Repository 销毁不再写入共用播放状态或改写新服队列（复核 P1 #3）', () async {
      final db = PeachDatabase(NativeDatabase.memory());
      final actGate = Completer<Json>();
      final apiA = _FakeSubtitleStatsApi(
        server: ServerAddress('127.0.0.1', 8900),
        activityHandler: (_) => actGate.future,
      );
      final apiB = _FakeSubtitleStatsApi(
        server: ServerAddress('127.0.0.1', 8901),
      );
      final repoA = Repository(apiA, db);
      final repoB = Repository(apiB, db);
      addTearDown(repoA.dispose);
      addTearDown(repoB.dispose);
      addTearDown(apiA.close);
      addTearDown(apiB.close);
      addTearDown(db.close);

      await db.customStatement(
        "INSERT OR REPLACE INTO server_config VALUES (1,'127.0.0.1',8900,'http',?)",
        [db.now],
      );
      await repoA.setSyncEnabled(true);
      await repoA.savePosition(
        9,
        120000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 30000,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 切服到 B：销毁 repoA，清空旧表并切 server_config 为 8901
      repoA.dispose();
      await db.customStatement('DELETE FROM playback_progress');
      await db.customStatement('DELETE FROM sync_outbox');
      await db.customStatement(
        "INSERT OR REPLACE INTO server_config VALUES (1,'127.0.0.1',8901,'http',?)",
        [db.now],
      );

      // 释放 A 服在途请求（取消）以及旧 repoA 的延迟 savePosition
      actGate.completeError(const PeachFailure('Peach 同步已取消'));
      await repoA.savePosition(9, 240000, 3600000, false, deltaMs: 15000);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // B 服不得看到 A 服写入的续播进度或队列
      expect(await repoB.localProgress(9), isNull);
      expect(await repoB.pendingSyncCount(), 0);
    });

    test(
      '等值较新响应照常推进序号，且按字段组隔离防误挡；Phase 5 不伪造 ended=true（复核 P2 #1 / #4）',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        final itemGate = Completer<Json>();
        final api = _FakeSubtitleStatsApi(
          itemHandler: (id) => itemGate.future,
          statsHandler: () async => {
            'attribution': {'videos': 1},
            'consumption': {'played': 1, 'play_seconds': 120},
            'recent': [
              {
                'id': 56,
                'kind': 'library',
                'name': '等值序号测试片',
                'play_seconds': 120,
                'duration': 3600,
                'max_reached': 0.5,
                'last_played': DateTime.now().millisecondsSinceEpoch / 1000,
              },
            ],
          },
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);
        addTearDown(db.close);

        // 先落盘远端 120s
        await repo.setSyncEnabled(true);
        await repo.syncWithPeach();
        expect(
          (await repo.assetWatchStats(56))?.playSeconds,
          closeTo(120.0, 0.01),
        );

        // 先发 detail(56) 并挂起，再让 /api/stats 返回完全相同的 120s（无 play_count）
        final detailFuture = repo.detail(56);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await repo.syncWithPeach();

        // 放行旧 detail（play_seconds=100 但带 play_count=3）：
        // play_seconds 必须保持 120，play_count 可以更新为 3
        itemGate.complete({
          'id': 56,
          'code': 'EQ-056',
          'name': '等值序号测试片',
          'medium': 'video',
          'duration': 3600,
          'play_count': 3,
          'play_seconds': 100.0,
          'seek_count': 1,
          'max_reached': 0.2,
          'leave_ratio': 0.2,
          'o_count': 0,
        });
        await detailFuture;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final stats = await repo.assetWatchStats(56);
        expect(stats!.playSeconds, closeTo(120.0, 0.01));
        expect(stats.playCount, 3);

        // P2 #4：关闭同步时 96% finished=true, ended=false；再开启同步，Phase 5 不得发 ended=true
        await repo.setSyncEnabled(false);
        await repo.savePosition(
          62,
          96000,
          100000,
          true,
          ended: false,
          deltaMs: 10000,
        );
        api.writes.clear();
        await repo.setSyncEnabled(true);
        await repo.syncWithPeach();
        final badEnded = api.writes.where(
          (w) =>
              w.$2 == '/api/activity' &&
              w.$3['id'] == 62 &&
              w.$3['ended'] == true,
        );
        expect(badEnded, isEmpty);
      },
    );

    testWidgets('StatsPage 在途活动已入账不重复叠加，且同片叠加远端与本机专属增量（复核 P2 #2）', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final db = PeachDatabase(NativeDatabase.memory());
      final actGate = Completer<Json>();
      final api = _FakeSubtitleStatsApi(
        activityHandler: (_) => actGate.future,
        statsHandler: () async => {
          'attribution': {'videos': 2},
          'total_duration': 10800,
          'consumption': {'played': 2, 'play_seconds': 7200},
          'recent': [
            {
              'id': 81,
              'kind': 'library',
              'name': '同片叠加测试片',
              'play_seconds': 600,
              'duration': 3600,
              'max_reached': 0.3,
              'last_played': DateTime.now().millisecondsSinceEpoch / 1000,
            },
          ],
        },
      );
      final repo = Repository(api, db);
      addTearDown(() {
        if (!actGate.isCompleted) {
          actGate.complete({'ok': true});
        }
      });
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      await tester.runAsync(() async {
        // 关闭同步时给 81 记 600s 本机专属增量（本机尚无远端基线）
        await repo.savePosition(81, 600000, 3600000, false, deltaMs: 600000);
        // 开启同步并发起一条 3600s 的在途 /api/activity（服务端已计入 7200s 但回执挂起）
        await repo.setSyncEnabled(true);
        await repo.savePosition(
          82,
          3600000,
          7200000,
          false,
          syncRemote: true,
          deltaMs: 3600000,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [repoProvider.overrideWithValue(repo)],
          child: MaterialApp(theme: PeachTheme.dark, home: const StatsPage()),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      // 总览：远端 7200s + 本机专属 600s = 7800s (2.2 小时)，绝不重复加上在途的 3600s (3.2 小时)
      expect(find.text('2.2 小时'), findsOneWidget);
      // 同片列表：远端 600s + 本机专属 600s = 1200s (实看 20 分钟)
      expect(find.textContaining('实看 20 分钟'), findsOneWidget);
    });

    test(
      '300ms 零拖动未入账不被误判确认、服务端原已有5次播放时未入账不被误清队列、挂起旧服 pullSaved 切服后不串写、旧队列无 ended 不发 ended=true',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        final wantsGate = Completer<Json>();
        var actCount = 0;
        var playCountCalls = 0;
        final apiA = _FakeSubtitleStatsApi(
          server: ServerAddress('127.0.0.1', 8900),
          wantsHandler: () => wantsGate.future,
          activityHandler: (_) async {
            actCount++;
            throw const PeachFailure(
              offlineMessage,
              offline: true,
              uncertain: true,
            );
          },
          playHandler: (_) async {
            playCountCalls++;
            // 未入账且回执断开，服务端仍维持原值 5
            throw const PeachFailure(
              offlineMessage,
              offline: true,
              uncertain: true,
            );
          },
          itemHandler: (id) async => {
            'id': id,
            'code': 'EDGE-$id',
            'name': '边界回归片',
            'medium': 'video',
            'duration': 3600,
            'play_count': 5,
            'play_seconds': 0.0,
            'seek_count': 0,
            'max_reached': 0.0,
            'leave_ratio': 0.0,
            'o_count': 0,
          },
          statsHandler: () async => {
            'attribution': {'videos': 1},
            'recent': [
              {
                'id': 95,
                'kind': 'library',
                'name': '无 play_count 片',
                'play_seconds': 60,
                'duration': 3600,
                'max_reached': 0.2,
                'last_played': DateTime.now().millisecondsSinceEpoch / 1000,
              },
            ],
          },
        );
        final repoA = Repository(apiA, db);
        addTearDown(repoA.dispose);
        addTearDown(apiA.close);
        addTearDown(db.close);

        await db.customStatement(
          "INSERT OR REPLACE INTO server_config VALUES (1,'127.0.0.1',8900,'http',?)",
          [db.now],
        );
        await repoA.setSyncEnabled(true);

        // 1) 300ms、0 seeks 未入账断连：下轮同步服务端仍为 0.0，绝不可被 0 >= 0.3 - 0.5 误清
        await repoA.savePosition(
          91,
          300,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 300,
          seeks: 0,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(actCount, 1);

        // 2) 本机镜像原为 0，但服务端已有 play_count=5；本次未入账断连，下轮同步不得误清队列
        await repoA.recordPlay(92, 0, '边界回归片');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(playCountCalls, 1);

        // 3) 兼容旧版本队列（无 ended 字段，仅 finished: true）：出队时必须发 ended=false
        await db.customStatement(
          'INSERT OR REPLACE INTO sync_outbox VALUES (?,?,?,?)',
          [
            'progress',
            '93',
            '{"position_ms":96000,"duration_ms":100000,"finished":true,"delta_ms":0,"seeks":0}',
            db.now,
          ],
        );

        // 4) 挂起旧服 pullSaved('want')
        final pullFuture = repoA.pullSaved('want');
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // 对账同步（释放 wants 先让 sync 跑完 91/92/93/95 的核验）
        final apiSync = _FakeSubtitleStatsApi(
          server: ServerAddress('127.0.0.1', 8900),
          itemHandler: apiA.itemHandler,
          statsHandler: apiA.statsHandler,
          activityHandler: (body) async {
            if (body['id'] == 93) return {'ok': true};
            return apiA.activityHandler!(body);
          },
          playHandler: apiA.playHandler,
        );
        final repoSync = Repository(apiSync, db);
        addTearDown(repoSync.dispose);
        addTearDown(apiSync.close);
        await repoSync.setSyncEnabled(true);
        await repoSync.syncWithPeach();

        // 91: 300ms 必须保留在本地有效统计中，不能清零
        expect(
          (await repoSync.assetWatchStats(91))?.playSeconds,
          closeTo(0.3, 0.01),
        );
        // 92: 远端 5 + 待确认 1 = 6，保留本地待确认记录
        expect((await repoSync.assetWatchStats(92))?.playCount, 6);
        // 读到旧值不能证明首次请求未入账
        expect(playCountCalls, 1);
        // 93: 旧队列缺少 ended 字段时发送 ended=false
        final legacyAct = apiSync.writes.where(
          (w) => w.$2 == '/api/activity' && w.$3['id'] == 93,
        );
        expect(legacyAct, isNotEmpty);
        expect(legacyAct.first.$3['ended'], isFalse);
        // 95: Phase 6 缺少 play_count 时不伪造为 1
        expect((await repoSync.assetWatchStats(95))?.playCount, 0);

        // 95: Phase 6 仅验证了 play_seconds（未提供 seek_count），随后发送带 seeks 的活动遇到 uncertain 时，
        // 必须先 GET /api/item 获取 seek_count 基线，后续服务端推进后才能正确对账清除
        var item95Gets = 0;
        var item95ServerSeeks = 2;
        var item95ServerSecs = 60.0;
        var item95ActCalls = 0;
        final apiSeekBase = _FakeSubtitleStatsApi(
          server: ServerAddress('127.0.0.1', 8900),
          itemHandler: (id) async {
            if (id == 95) item95Gets++;
            return {
              'id': id,
              'code': 'SEEK-$id',
              'name': '拖动基线测试片',
              'medium': 'video',
              'duration': 3600,
              'play_count': 1,
              'play_seconds': item95ServerSecs,
              'seek_count': item95ServerSeeks,
              'max_reached': 0.2,
              'leave_ratio': 0.2,
              'o_count': 0,
            };
          },
          activityHandler: (body) async {
            if (body['id'] == 95) {
              item95ActCalls++;
              item95ServerSecs += (body['delta'] as num).toDouble();
              item95ServerSeeks += (body['seeks'] as num).toInt();
              throw const PeachFailure(
                offlineMessage,
                offline: true,
                uncertain: true,
              );
            }
            return {'ok': true};
          },
          statsHandler: () async => {
            'attribution': {'videos': 1},
            'recent': [
              {
                'id': 95,
                'kind': 'library',
                'name': '无 play_count 片',
                'play_seconds': 60,
                'duration': 3600,
                'max_reached': 0.2,
                'last_played': DateTime.now().millisecondsSinceEpoch / 1000,
              },
            ],
          },
        );
        final repoSeekBase = Repository(apiSeekBase, db);
        addTearDown(repoSeekBase.dispose);
        addTearDown(apiSeekBase.close);
        await repoSeekBase.setSyncEnabled(true);
        // 先跑一次同步，使 95 仅验证 play_seconds=60（无 seek_count）
        await db.customStatement('DELETE FROM sync_outbox');
        await repoSeekBase.syncWithPeach();
        item95Gets = 0;
        await repoSeekBase.savePosition(
          95,
          120000,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 10000,
          seeks: 3,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(item95Gets, 1);
        expect(item95ActCalls, 1);
        // 再次同步对账：远端已推进到 70s / 5 seeks，应确认并清空队列，不再重发第二次 /api/activity
        await repoSeekBase.syncWithPeach();
        expect(item95ActCalls, 1);
        expect((await repoSeekBase.assetWatchStats(95))?.seekCount, 5);
        expect(await repoSeekBase.pendingSyncCount(), 0);

        // 5) 切服到 B 并清空 saved_works，再放行挂起的旧服 pullSaved('want')：不得写入新服表
        repoA.dispose();
        await db.customStatement('DELETE FROM saved_works');
        await db.customStatement(
          "INSERT OR REPLACE INTO server_config VALUES (1,'127.0.0.1',8901,'http',?)",
          [db.now],
        );
        wantsGate.complete({
          'items': [
            {'code': 'OLD-WANT-001', 'title': '旧服想要作品'},
          ],
        });
        await pullFuture;
        final apiB = _FakeSubtitleStatsApi(
          server: ServerAddress('127.0.0.1', 8901),
        );
        final repoB = Repository(apiB, db);
        addTearDown(repoB.dispose);
        addTearDown(apiB.close);
        expect(await repoB.savedKeys('want'), isEmpty);
      },
    );
  });
}
