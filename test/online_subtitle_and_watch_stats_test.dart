import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
    this.feedbackHandler,
    this.putMemoryHandler,
    this.recentHandler,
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
  final Future<Json> Function(Json body)? feedbackHandler;
  final Future<Json> Function(Json body, Map<String, dynamic> params)?
  putMemoryHandler;
  final Future<Json> Function()? recentHandler;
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
    if (path == '/api/subtitles/subtitlecat/' &&
        type == ResponseType.plain) {
      if (downloadHandler != null) {
        return (await downloadHandler!(path, params)) as T?;
      }
      return 'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n你好世界\n' as T;
    }
    if (path.startsWith('/api/subtitles/') && type == ResponseType.plain) {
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
        'play_count': 0,
        'play_seconds': 0.0,
        'seek_count': 0,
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
    if (path == '/api/player/recent' && recentHandler != null) {
      return recentHandler!();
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
    if (path == '/api/feedback' && feedbackHandler != null) {
      return feedbackHandler!(body);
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
    if (path == '/api/player/memory' && putMemoryHandler != null) {
      return putMemoryHandler!(body, params);
    }
    if (path == '/api/player/memory') {
      return {
        if (body['position'] != null) 'position': body['position'],
        'selected': null,
        'tracks': <Object>[],
      };
    }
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

  group('预发布回归：进程中断出队、独立续播与切服字幕隔离', () {
    test(
      '1) 进程在 play / activity / o / o-undo POST 在途中断后，新 Repository 对账不重复计数且保留新增量，权威拒收可恢复，缺字段延后不产生不可对账记录',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        // --- A. 模拟进程死亡：POST 发出后服务端已入账，但进程在收包前被杀 ---
        var serverPlays = 2;
        var serverSecs = 100.0;
        var serverSeeks = 4;
        var serverO = 3;
        var playPosts = 0;
        var activityPosts = 0;
        var feedbackPosts = 0;

        final playHang = Completer<Json>();
        final actHang = Completer<Json>();
        final oHang = Completer<Json>();
        final playStarted = Completer<void>();
        final actStarted = Completer<void>();
        final oStarted = Completer<void>();

        final apiDead = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'KILL-$id',
            'name': '进程中断片',
            'medium': 'video',
            'duration': 3600,
            'play_count': serverPlays,
            'play_seconds': serverSecs,
            'seek_count': serverSeeks,
            'o_count': serverO,
          },
          playHandler: (_) async {
            playPosts++;
            serverPlays += 1;
            if (!playStarted.isCompleted) playStarted.complete();
            return playHang.future;
          },
          activityHandler: (body) async {
            activityPosts++;
            serverSecs += (body['delta'] as num).toDouble();
            serverSeeks += (body['seeks'] as num).toInt();
            if (!actStarted.isCompleted) actStarted.complete();
            return actHang.future;
          },
          feedbackHandler: (body) async {
            feedbackPosts++;
            if (body['kind'] == 'o') serverO += 1;
            if (body['kind'] == 'o-undo' && serverO > 0) serverO -= 1;
            if (!oStarted.isCompleted) oStarted.complete();
            return oHang.future;
          },
        );
        final repoDead = Repository(apiDead, db);
        addTearDown(apiDead.close);
        await repoDead.setSyncEnabled(true);

        // 发起 3 类增量写入并等待 POST 均已在途
        await repoDead.recordPlay(101, 0, '进程中断片');
        await repoDead.savePosition(
          101,
          300000,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 30000,
          seeks: 2,
        );
        await repoDead.recordClimax(101, delta: 1);
        await Future.wait([
          playStarted.future,
          actStarted.future,
          oStarted.future,
        ]);

        // 模拟进程直接被杀（销毁旧 repo，不完成在途 Future）
        repoDead.dispose();

        // 重启后创建全新的 Repository；先模拟服务端仍返回旧计数（不得误判未送达而重发）
        var returnAdvanced = false;
        final apiFresh = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'KILL-$id',
            'name': '进程中断片',
            'medium': 'video',
            'duration': 3600,
            'play_count': returnAdvanced ? serverPlays : 2,
            'play_seconds': returnAdvanced ? serverSecs : 100.0,
            'seek_count': returnAdvanced ? serverSeeks : 4,
            'o_count': returnAdvanced ? serverO : 3,
          },
          playHandler: (_) async {
            playPosts++;
            serverPlays += 1;
            return {'ok': true};
          },
          activityHandler: (body) async {
            activityPosts++;
            serverSecs += (body['delta'] as num).toDouble();
            serverSeeks += (body['seeks'] as num).toInt();
            return {
              'ok': true,
              'play_seconds': serverSecs,
              'seek_count': serverSeeks,
            };
          },
          feedbackHandler: (body) async {
            feedbackPosts++;
            if (body['kind'] == 'o') serverO += 1;
            if (body['kind'] == 'o-undo' && serverO > 0) serverO -= 1;
            return {'ok': true, 'o_count': serverO};
          },
        );
        final repoFresh = Repository(apiFresh, db);
        addTearDown(repoFresh.dispose);
        addTearDown(apiFresh.close);
        await repoFresh.setSyncEnabled(true);

        // 旧计数绝不触发重发，且队列保持 3 条待对账
        final staleReport = await repoFresh.syncWithPeach();
        expect(staleReport.failedWrites, greaterThanOrEqualTo(3));
        expect(playPosts, 1);
        expect(activityPosts, 1);
        expect(feedbackPosts, 1);
        expect(await repoFresh.pendingSyncCount(), 3);

        // 在待对账期间用户新增 genuinely new pending work
        await repoFresh.savePosition(
          101,
          360000,
          3600000,
          false,
          syncRemote: false,
          deltaMs: 15000,
          seeks: 1,
        );

        // 服务端返回推进后的真实计数 -> 确认旧批次且不重发旧批次，仅补发新的 15s / 1 seek
        returnAdvanced = true;
        final confirmedReport = await repoFresh.syncWithPeach();
        expect(confirmedReport.failedWrites, 0);
        expect(playPosts, 1);
        expect(serverPlays, 3);
        expect(activityPosts, 2);
        expect(serverSecs, closeTo(145.0, 0.01));
        expect(serverSeeks, 7);
        expect(feedbackPosts, 1);
        expect(serverO, 4);
        expect(await repoFresh.pendingSyncCount(), 0);

        // --- A2. 验证 o-undo 同样具备进程中断耐受性 ---
        final undoHang = Completer<Json>();
        final undoStarted = Completer<void>();
        var undoPosts = 0;
        var serverUndoO = 4;
        final apiUndoDead = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'UNDO-$id',
            'name': '撤销中断片',
            'medium': 'video',
            'duration': 3600,
            'play_count': 1,
            'play_seconds': 0.0,
            'seek_count': 0,
            'o_count': serverUndoO,
          },
          feedbackHandler: (body) async {
            undoPosts++;
            if (body['kind'] == 'o-undo' && serverUndoO > 0) serverUndoO--;
            if (!undoStarted.isCompleted) undoStarted.complete();
            return undoHang.future;
          },
        );
        final repoUndoDead = Repository(apiUndoDead, db);
        addTearDown(apiUndoDead.close);
        await repoUndoDead.setSyncEnabled(true);
        await repoUndoDead.recordClimax(101, delta: -1);
        await undoStarted.future;
        repoUndoDead.dispose();

        var undoAdvanced = false;
        final apiUndoFresh = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'UNDO-$id',
            'name': '撤销中断片',
            'medium': 'video',
            'duration': 3600,
            'play_count': 1,
            'play_seconds': 0.0,
            'seek_count': 0,
            'o_count': undoAdvanced ? serverUndoO : 4,
          },
          feedbackHandler: (_) async {
            undoPosts++;
            return {'ok': true, 'o_count': serverUndoO};
          },
        );
        final repoUndoFresh = Repository(apiUndoFresh, db);
        addTearDown(repoUndoFresh.dispose);
        addTearDown(apiUndoFresh.close);
        await repoUndoFresh.setSyncEnabled(true);

        final undoStale = await repoUndoFresh.syncWithPeach();
        expect(undoStale.failedWrites, greaterThanOrEqualTo(1));
        expect(undoPosts, 1);
        expect(await repoUndoFresh.pendingSyncCount(), 1);

        undoAdvanced = true;
        final undoDone = await repoUndoFresh.syncWithPeach();
        expect(undoDone.failedWrites, 0);
        expect(undoPosts, 1);
        expect(serverUndoO, 3);
        expect(await repoUndoFresh.climaxCount(101), 3);
        expect(await repoUndoFresh.pendingSyncCount(), 0);

        // --- B. 权威拒收（HTTP 409 只读）必须还原已暂存批次，后续可正常补发 ---
        var reject409 = true;
        var play409Calls = 0;
        var o409Calls = 0;
        var server409Plays = 0;
        var server409O = 1;
        final api409 = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'RO-$id',
            'name': '只读恢复片',
            'medium': 'video',
            'duration': 3600,
            'play_count': server409Plays,
            'play_seconds': 0.0,
            'seek_count': 0,
            'o_count': server409O,
          },
          playHandler: (_) async {
            play409Calls++;
            if (reject409) {
              throw const PeachFailure('read-only', status: 409);
            }
            server409Plays++;
            return {'ok': true};
          },
          feedbackHandler: (body) async {
            o409Calls++;
            if (reject409) {
              throw const PeachFailure('read-only', status: 409);
            }
            if (body['kind'] == 'o-undo' && server409O > 0) server409O--;
            return {'ok': true, 'o_count': server409O};
          },
        );
        final repo409 = Repository(api409, db);
        addTearDown(repo409.dispose);
        addTearDown(api409.close);
        await repo409.setSyncEnabled(true);
        await db.customStatement(
          'INSERT OR REPLACE INTO asset_climax VALUES (102, 1, ?)',
          [db.now],
        );

        await repo409.recordPlay(102, 0, '只读恢复片');
        await repo409.recordClimax(102, delta: -1);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(play409Calls, 1);
        expect(o409Calls, 1);
        expect(repo409.serverReadOnly, isTrue);

        // 恢复可写后同步：因为 409 已还原到 pending，能正常重新 POST 并入账
        reject409 = false;
        final afterRo = await repo409.syncWithPeach();
        expect(afterRo.failedWrites, 0);
        expect(afterRo.readOnly, isFalse);
        expect(server409Plays, 1);
        expect(server409O, 0);
        expect(await repo409.pendingSyncCount(), 0);

        // --- C. /api/item 缺失必需字段时必须延后 POST，绝不创建不可对账记录 ---
        var missingFieldPosts = 0;
        final apiMissing = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'MISS-$id',
            'name': '缺字段片',
            'medium': 'video',
            'duration': 3600,
            // 故意省略 play_count / play_seconds / seek_count / o_count
          },
          playHandler: (_) async {
            missingFieldPosts++;
            return {'ok': true};
          },
          activityHandler: (_) async {
            missingFieldPosts++;
            return {'ok': true};
          },
          feedbackHandler: (_) async {
            missingFieldPosts++;
            return {'ok': true};
          },
        );
        final repoMissing = Repository(apiMissing, db);
        addTearDown(repoMissing.dispose);
        addTearDown(apiMissing.close);
        await repoMissing.setSyncEnabled(true);

        await repoMissing.recordPlay(103, 0, '缺字段片');
        await repoMissing.savePosition(
          103,
          60000,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 10000,
          seeks: 1,
        );
        await repoMissing.recordClimax(103, delta: 1);
        await Future<void>.delayed(const Duration(milliseconds: 60));

        expect(missingFieldPosts, 0);
        // 续播检查点 PUT /api/player/memory 不依赖统计字段，应已独立同步成功
        expect(
          apiMissing.writes.where((w) => w.$2 == '/api/player/memory'),
          isNotEmpty,
        );
      },
    );

    test(
      '2) 同作品旧活动待对账未确认时，较新的续播检查点仍能独立同步，且保留并发晚到更新与旧队列兼容',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        var activityCalls = 0;
        final putSeconds = <double>[];
        var serverSecs = 0.0;
        var serverSeeks = 0;
        Completer<Json>? itemGate;

        final api = _FakeSubtitleStatsApi(
          itemHandler: (id) async {
            final gate = itemGate;
            if (gate != null && !gate.isCompleted) {
              return gate.future;
            }
            return {
              'id': id,
              'code': 'RES-$id',
              'name': '独立续播片',
              'medium': 'video',
              'duration': 3600,
              'play_count': 1,
              'play_seconds': serverSecs,
              'seek_count': serverSeeks,
              'o_count': 0,
            };
          },
          activityHandler: (_) async {
            activityCalls++;
            throw const PeachFailure(
              offlineMessage,
              offline: true,
              uncertain: true,
            );
          },
          putMemoryHandler: (body, params) async {
            final pos = object(body['position']);
            putSeconds.add((pos['seconds'] as num).toDouble());
            return {
              'position': body['position'],
              'selected': null,
              'tracks': <Object>[],
            };
          },
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);
        await repo.setSyncEnabled(true);

        // 首次播放 45s 遇到 uncertain，进入未确认 ambiguous 态（此时已推送 600s 续播点）
        await repo.savePosition(
          201,
          600000,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 45000,
          seeks: 2,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(activityCalls, 1);
        expect(putSeconds, [600.0]);

        // 用户继续拖拽到 1200s（不带新 delta），尽管旧活动未确认，新续播点必须能独立同步！
        await repo.savePosition(
          201,
          1200000,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 0,
          seeks: 0,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(putSeconds, [600.0, 1200.0]);
        expect(activityCalls, 1);

        // 模拟 GET /api/item 对账在途期间又来了更新的 1800s 续播检查点（syncRemote: false）
        itemGate = Completer<Json>();
        final syncFuture = repo.syncWithPeach();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await repo.savePosition(
          201,
          1800000,
          3600000,
          false,
          syncRemote: false,
          deltaMs: 0,
          seeks: 0,
        );
        itemGate.complete({
          'id': 201,
          'code': 'RES-201',
          'name': '独立续播片',
          'medium': 'video',
          'duration': 3600,
          'play_count': 1,
          'play_seconds': 0.0,
          'seek_count': 0,
          'o_count': 0,
        });
        final report = await syncFuture;
        // 活动仍未确认（不重发），但晚到的 1800s 续播点已被同步出去！
        expect(report.failedWrites, greaterThan(0));
        expect(activityCalls, 1);
        expect(putSeconds, contains(1800.0));
        expect(await repo.pendingSyncCount(), 1);

        // 服务端确认 45s / 2 seeks 后，对账完成清空队列且不再重复发活动
        itemGate = null;
        serverSecs = 45.0;
        serverSeeks = 2;
        final doneReport = await repo.syncWithPeach();
        expect(doneReport.failedWrites, 0);
        expect(activityCalls, 1);
        expect(await repo.pendingSyncCount(), 0);
      },
    );

    test(
      '3) 切服途中晚到的旧服在线字幕下载与远端字幕拉取不得写入 subtitle_cache 或返回旧内容，且新服离线缓存正常',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final onlineGate = Completer<String>();
        final trackGate = Completer<String>();
        final apiA = _FakeSubtitleStatsApi(
          server: ServerAddress('127.0.0.1', 8900),
          downloadHandler: (path, _) {
            if (path.contains('/subtitlecat/')) return onlineGate.future;
            return trackGate.future;
          },
        );
        final apiB = _FakeSubtitleStatsApi(
          server: ServerAddress('127.0.0.1', 8901),
          downloadHandler: (path, _) async =>
              'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n新服字幕内容\n',
        );
        final repoA = Repository(apiA, db);
        final repoB = Repository(apiB, db);
        addTearDown(repoA.dispose);
        addTearDown(repoB.dispose);
        addTearDown(apiA.close);
        addTearDown(apiB.close);

        await db.customStatement(
          "INSERT OR REPLACE INTO server_config VALUES (1,'127.0.0.1',8900,'http',?)",
          [db.now],
        );

        // 在 A 服发起在线字幕下载与远端内置字幕拉取并挂起
        final deferredOnline = repoA.downloadOnlineSubtitle(
          501,
          'oldSub1',
          const OnlineSubtitleFile(
            index: 0,
            name: 'old.srt',
            language: 'zh-Hans',
            playable: true,
          ),
          displayName: '旧服影片',
        );
        final deferredTrack = repoA.subtitle(
          501,
          SubtitleTrack({
            'id': 'sub-0',
            'label': '旧服内挂',
            'src': '/api/subtitles/501/0',
            'playable': true,
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // 切服到 B：销毁 repoA，清空缓存并切换 server_config 为 8901
        repoA.dispose();
        await db.clearCache();
        await db.customStatement(
          "INSERT OR REPLACE INTO server_config VALUES (1,'127.0.0.1',8901,'http',?)",
          [db.now],
        );

        // 放行旧服两条晚到回包
        onlineGate.complete(
          'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n旧服在线字幕\n',
        );
        trackGate.complete(
          'WEBVTT\n\n00:00:01.000 --> 00:00:03.000\n旧服内挂字幕\n',
        );

        // 旧服调用不得返回旧内容给 UI，且不得写入 subtitle_cache
        await expectLater(deferredOnline, throwsA(isA<PeachFailure>()));
        expect(await deferredTrack, isNull);
        expect(await repoB.cachedOnlineSubtitles(501), isEmpty);
        expect(await repoB.cachedSubtitle(501, 'sub-0'), isNull);
        expect(await repoA.cachedOnlineSubtitles(501), isEmpty);
        expect(await repoA.cachedSubtitle(501, 'sub-0'), isNull);

        // 新服 B 正常下载并离线复用 subtitle_cache
        final bSub = await repoB.downloadOnlineSubtitle(
          501,
          'newSub1',
          const OnlineSubtitleFile(
            index: 0,
            name: 'new.srt',
            language: 'zh-Hans',
            playable: true,
          ),
          displayName: '新服影片',
        );
        expect(bSub.text, contains('新服字幕内容'));
        final bCached = await repoB.cachedOnlineSubtitles(501);
        expect(bCached, hasLength(1));
        expect(await repoB.subtitle(501, bCached.first), contains('新服字幕内容'));
      },
    );

    test(
      '4) Peach 全新条目的显式 null 计数字段按 0 解析可正常同步，缺失或畸形字段仍延后不发',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        // Fresh Peach item shape: play_count=0 (or null), play_seconds/seek_count/o_count/max_reached/leave_ratio=null
        var freshPlays = 0;
        double? freshSecs;
        int? freshSeeks;
        int? freshO;
        var badFieldPosts = 0;

        final api = _FakeSubtitleStatsApi(
          itemHandler: (id) async {
            if (id == 601) {
              return {
                'id': 601,
                'code': 'FRESH-601',
                'name': '全新影片',
                'medium': 'video',
                'duration': 3600,
                'play_count': freshPlays == 0 ? null : freshPlays,
                'play_seconds': freshSecs,
                'seek_count': freshSeeks,
                'o_count': freshO,
                'max_reached': null,
                'leave_ratio': null,
              };
            }
            // id == 602: malformed values (negative / wrong type)
            return {
              'id': 602,
              'code': 'BAD-602',
              'name': '畸形字段片',
              'medium': 'video',
              'duration': 3600,
              'play_count': -1,
              'play_seconds': 'not-a-number',
              'seek_count': -3,
              'o_count': 'bad',
            };
          },
          playHandler: (body) async {
            if (body['id'] == 602) {
              badFieldPosts++;
              return {'ok': true};
            }
            freshPlays += 1;
            return {'ok': true};
          },
          activityHandler: (body) async {
            if (body['id'] == 602) {
              badFieldPosts++;
              return {'ok': true};
            }
            freshSecs = (freshSecs ?? 0.0) + (body['delta'] as num).toDouble();
            freshSeeks = (freshSeeks ?? 0) + (body['seeks'] as num).toInt();
            return {
              'ok': true,
              'play_seconds': freshSecs,
              'seek_count': freshSeeks,
            };
          },
          feedbackHandler: (body) async {
            if (body['id'] == 602) {
              badFieldPosts++;
              return {'ok': true};
            }
            if (body['kind'] == 'o') freshO = (freshO ?? 0) + 1;
            return {'ok': true, 'o_count': freshO};
          },
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);
        await repo.setSyncEnabled(true);

        // Fresh item (601) with explicit null counters must sync cleanly!
        await repo.recordPlay(601, 0, '全新影片');
        await repo.savePosition(
          601,
          90000,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 30000,
          seeks: 2,
        );
        await repo.recordClimax(601, delta: 1);
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(freshPlays, 1);
        expect(freshSecs, closeTo(30.0, 0.01));
        expect(freshSeeks, 2);
        expect(freshO, 1);
        expect(await repo.pendingSyncCount(), 0);

        // Malformed item (602) must still defer all additive writes!
        await repo.recordPlay(602, 0, '畸形字段片');
        await repo.savePosition(
          602,
          90000,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 10000,
          seeks: 1,
        );
        await repo.recordClimax(602, delta: 1);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(badFieldPosts, 0);
      },
    );

    test(
      '5) 发送前强制拉取新鲜基线不复用缓存计数，避免他端先增量导致断连误判已入账',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        var serverPlays = 1;
        var serverSecs = 10.0;
        var serverSeeks = 1;
        var serverO = 1;
        var playPosts = 0;
        var actPosts = 0;
        var oPosts = 0;

        final api = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'BASE-$id',
            'name': '基线新鲜度片',
            'medium': 'video',
            'duration': 3600,
            'play_count': serverPlays,
            'play_seconds': serverSecs,
            'seek_count': serverSeeks,
            'o_count': serverO,
          },
          playHandler: (_) async {
            playPosts++;
            throw const PeachFailure(
              offlineMessage,
              offline: true,
              uncertain: true,
            );
          },
          activityHandler: (_) async {
            actPosts++;
            throw const PeachFailure(
              offlineMessage,
              offline: true,
              uncertain: true,
            );
          },
          feedbackHandler: (_) async {
            oPosts++;
            throw const PeachFailure(
              offlineMessage,
              offline: true,
              uncertain: true,
            );
          },
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);
        await repo.setSyncEnabled(true);

        // Prime local cache with old server counts (1, 10.0, 1, 1) via detail().
        await repo.detail(701);

        // Simulate external device incrementing server counters before our writes.
        serverPlays = 5;
        serverSecs = 100.0;
        serverSeeks = 8;
        serverO = 4;

        // Trigger writes that drop with uncertain WITHOUT committing on server.
        await repo.recordPlay(701, 0, '基线新鲜度片');
        await repo.savePosition(
          701,
          300000,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 20000,
          seeks: 2,
        );
        await repo.recordClimax(701, delta: 1);
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(playPosts, 1);
        expect(actPosts, 1);
        expect(oPosts, 1);

        // Sync reconciliation against unchanged (5, 100.0, 8, 4) MUST NOT falsely
        // confirm any of the 3 dropped writes (because pre-send baseline was fresh!).
        final report = await repo.syncWithPeach();
        expect(report.failedWrites, greaterThanOrEqualTo(3));
        expect(await repo.pendingSyncCount(), 3);
        expect(playPosts, 1);
        expect(actPosts, 1);
        expect(oPosts, 1);
      },
    );

    test(
      '6) 旧已完成活动挂起时重播不发 0 秒（含 Phase 5），且校验 /api/player/memory 响应并安全收敛服务端更新检查点无重试死循环',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final putPayloads = <({double seconds, int updatedAt})>[];
        var memoryMode = 'echo'; // 'echo', 'empty', 'newer'
        var authoritativeNewerTs = 0;

        final api = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'REPLAY-$id',
            'name': '重播检查点片',
            'medium': 'video',
            'duration': 3600,
            'play_count': 1,
            'play_seconds': 0.0,
            'seek_count': 0,
            'o_count': 0,
          },
          activityHandler: (_) async {
            throw const PeachFailure(
              offlineMessage,
              offline: true,
              uncertain: true,
            );
          },
          putMemoryHandler: (body, params) async {
            final pos = object(body['position']);
            final secs = (pos['seconds'] as num).toDouble();
            final ts = (pos['updated_at'] as num).toInt();
            putPayloads.add((seconds: secs, updatedAt: ts));
            if (memoryMode == 'empty') {
              return <String, dynamic>{};
            }
            if (memoryMode == 'newer') {
              if (authoritativeNewerTs <= ts) {
                authoritativeNewerTs = ts + 50000;
              }
              return {
                'position': {
                  'seconds': 1500.0,
                  'updated_at': authoritativeNewerTs,
                },
                'selected': null,
                'tracks': <Object>[],
              };
            }
            return {
              'position': {'seconds': secs, 'updated_at': ts},
              'selected': null,
              'tracks': <Object>[],
            };
          },
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);
        await repo.setSyncEnabled(true);

        // 1) Finish video -> activity becomes uncertain (pending finished=true, ended=true in outbox).
        await repo.savePosition(
          801,
          3550000,
          3600000,
          true,
          ended: true,
          syncRemote: true,
          deltaMs: 30000,
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(putPayloads.last.seconds, 0.0);

        // 2) Replay the finished video to 600s (finished: false) -> MUST send 600.0, NOT 0.0!
        await repo.savePosition(
          801,
          600000,
          3600000,
          false,
          ended: false,
          syncRemote: true,
          deltaMs: 0,
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(putPayloads.last.seconds, closeTo(600.0, 0.01));

        // 3) Unexpected {} from PUT /api/player/memory must NOT mark checkpoint pushed.
        memoryMode = 'empty';
        await repo.savePosition(
          801,
          720000,
          3600000,
          false,
          ended: false,
          syncRemote: true,
          deltaMs: 0,
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
        final countAfterEmpty = putPayloads.length;
        expect(putPayloads.last.seconds, closeTo(720.0, 0.01));

        // Next sync retries 720.0 (proving {} did NOT mark it sent) and now server
        // ignores our PUT with HTTP 200 returning its authoritative newer checkpoint (1500.0).
        memoryMode = 'newer';
        await repo.syncWithPeach();
        expect(putPayloads.length, countAfterEmpty + 1);
        expect(putPayloads.last.seconds, closeTo(720.0, 0.01));
        final localAfterReconcile = await repo.localProgress(801);
        expect(localAfterReconcile?.positionMs, 1500000);
        expect(localAfterReconcile?.updatedAt, authoritativeNewerTs);

        // Another sync MUST NOT loop-retry PUT /api/player/memory!
        final countAfterReconcile = putPayloads.length;
        await repo.syncWithPeach();
        expect(putPayloads.length, countAfterReconcile);
      },
    );

    test(
      '7) 旧版无基线 o 队列项绝不反推基线或重发旧步骤，保留旧标记且允许后续新高潮操作安全同步',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        var serverO = 5;
        final feedbackKinds = <String>[];
        final api = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'LEG-$id',
            'name': '旧队列高潮片',
            'medium': 'video',
            'duration': 3600,
            'play_count': 1,
            'play_seconds': 0.0,
            'seek_count': 0,
            'o_count': serverO,
          },
          feedbackHandler: (body) async {
            final kind = string(body['kind']);
            feedbackKinds.add(kind);
            if (kind == 'o') serverO += 1;
            if (kind == 'o-undo' && serverO > 0) serverO -= 1;
            return {'ok': true, 'o_count': serverO};
          },
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);
        await repo.setSyncEnabled(true);

        // Seed legacy o outbox payload WITHOUT ambiguous_base_o!
        await db.customStatement(
          'INSERT OR REPLACE INTO sync_outbox VALUES (?,?,?,?)',
          [
            'o',
            '901',
            jsonEncode({'delta': 0, 'ambiguous_step': 1}),
            db.now,
          ],
        );

        // First sync: must NOT infer baseline or resend legacy ambiguous_step!
        final r1 = await repo.syncWithPeach();
        expect(feedbackKinds, isEmpty);
        expect(serverO, 5);
        expect(r1.failedWrites, greaterThanOrEqualTo(1));
        final row1 = await db
            .customSelect(
              "SELECT payload FROM sync_outbox WHERE domain='o' AND entity_key='901'",
            )
            .getSingle();
        final p1 = object(jsonDecode(row1.read<String>('payload')));
        expect(p1['legacy_ambiguous_step'], 1);
        expect(p1['ambiguous_step'], isNull);

        // Newer user o action (+1) MUST proceed safely without resending legacy step!
        await repo.recordClimax(901, delta: 1);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(feedbackKinds, ['o']);
        expect(serverO, 6);

        // Legacy marker remains preserved and another sync sends 0 extra POSTs.
        await repo.syncWithPeach();
        expect(feedbackKinds, ['o']);
        expect(serverO, 6);
        final row2 = await db
            .customSelect(
              "SELECT payload FROM sync_outbox WHERE domain='o' AND entity_key='901'",
            )
            .getSingle();
        final p2 = object(jsonDecode(row2.read<String>('payload')));
        expect(p2['legacy_ambiguous_step'], 1);
        expect(p2['delta'], 0);
      },
    );

    test(
      '8) 文件型 SQLite 关闭重开后，在途崩溃暂存的 play/activity/o 状态持久存在并安全对账',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'peachcine_persist_test_',
        );
        final dbFile = File('${tempDir.path}/peach_test.sqlite');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        var serverPlays = 1;
        var serverSecs = 50.0;
        var serverSeeks = 2;
        var serverO = 1;
        var playPosts = 0;
        var actPosts = 0;
        var oPosts = 0;
        final playStarted = Completer<void>();
        final actStarted = Completer<void>();
        final oStarted = Completer<void>();

        // Phase A: open file-backed DB, send 3 additive writes, simulate crash while in-flight.
        final db1 = PeachDatabase(NativeDatabase(dbFile));
        final api1 = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'FILE-$id',
            'name': '落盘重开片',
            'medium': 'video',
            'duration': 3600,
            'play_count': serverPlays,
            'play_seconds': serverSecs,
            'seek_count': serverSeeks,
            'o_count': serverO,
          },
          playHandler: (_) async {
            playPosts++;
            serverPlays += 1;
            if (!playStarted.isCompleted) playStarted.complete();
            return Completer<Json>().future;
          },
          activityHandler: (body) async {
            actPosts++;
            serverSecs += (body['delta'] as num).toDouble();
            serverSeeks += (body['seeks'] as num).toInt();
            if (!actStarted.isCompleted) actStarted.complete();
            return Completer<Json>().future;
          },
          feedbackHandler: (body) async {
            oPosts++;
            if (body['kind'] == 'o') serverO += 1;
            if (!oStarted.isCompleted) oStarted.complete();
            return Completer<Json>().future;
          },
        );
        final repo1 = Repository(api1, db1);
        await repo1.setSyncEnabled(true);
        await repo1.recordPlay(951, 0, '落盘重开片');
        await repo1.savePosition(
          951,
          180000,
          3600000,
          false,
          syncRemote: true,
          deltaMs: 25000,
          seeks: 1,
        );
        await repo1.recordClimax(951, delta: 1);
        await Future.wait([
          playStarted.future,
          actStarted.future,
          oStarted.future,
        ]);
        repo1.dispose();
        api1.close();
        await db1.close();

        // Phase B: reopen the exact same SQLite file on disk with a brand-new DB & Repository.
        final db2 = PeachDatabase(NativeDatabase(dbFile));
        final api2 = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'FILE-$id',
            'name': '落盘重开片',
            'medium': 'video',
            'duration': 3600,
            'play_count': serverPlays,
            'play_seconds': serverSecs,
            'seek_count': serverSeeks,
            'o_count': serverO,
          },
          playHandler: (_) async {
            playPosts++;
            serverPlays += 1;
            return {'ok': true};
          },
          activityHandler: (_) async {
            actPosts++;
            return {'ok': true};
          },
          feedbackHandler: (_) async {
            oPosts++;
            return {'ok': true, 'o_count': serverO};
          },
        );
        final repo2 = Repository(api2, db2);
        addTearDown(() async {
          repo2.dispose();
          api2.close();
          await db2.close();
        });

        expect(await repo2.isSyncEnabled(), isTrue);
        expect(await repo2.pendingSyncCount(), 3);
        final report = await repo2.syncWithPeach();
        expect(report.failedWrites, 0);
        expect(playPosts, 1);
        expect(actPosts, 1);
        expect(oPosts, 1);
        expect(serverPlays, 2);
        expect(serverSecs, closeTo(75.0, 0.01));
        expect(serverSeeks, 3);
        expect(serverO, 2);
        expect(await repo2.pendingSyncCount(), 0);
      },
    );

    test(
      '9) 重播队列清空后仅本机保存进度（syncRemote:false 且无增量）不被粘性已看标记覆盖为 0，且 v7→v8 迁移保留完成态',
      () async {
        // Verify v7 -> v8 migration adds checkpoint_finished backfilled from finished.
        final db = PeachDatabase(
          NativeDatabase.memory(
            setup: (raw) {
              for (final sql in [
                ...PeachDatabase.baseSchema,
                ...PeachDatabase.secondSchema,
                PeachDatabase.images,
                ...PeachDatabase.fourthSchema,
                ...PeachDatabase.fifthSchema,
                ...PeachDatabase.sixthSchema,
                ...PeachDatabase.seventhSchema,
              ]) {
                raw.execute(sql);
              }
              raw.execute(
                'INSERT INTO playback_progress VALUES (809, 0, 3600000, 1, 500)',
              );
              raw.execute(
                'INSERT INTO playback_progress VALUES (810, 3550000, 3600000, 1, 500)',
              );
              raw.execute(
                'INSERT INTO playback_progress VALUES (811, 120000, 3600000, 0, 500)',
              );
              raw.execute('PRAGMA user_version = 7');
            },
          ),
        );
        addTearDown(db.close);

        final putPayloads = <({int id, double seconds, int updatedAt})>[];
        final remotePullTs = db.now + 50000;
        final api = _FakeSubtitleStatsApi(
          putMemoryHandler: (body, params) async {
            final video = string(params['video']);
            final id = int.parse(video.split(':').last);
            final pos = object(body['position']);
            final secs = (pos['seconds'] as num).toDouble();
            final ts = integer(pos['updated_at']) ?? 0;
            putPayloads.add((id: id, seconds: secs, updatedAt: ts));
            return {
              'position': {'seconds': secs, 'updated_at': ts},
              'selected': null,
              'tracks': <Object>[],
            };
          },
          recentHandler: () async => {
            'items': [
              {
                'kind': 'item',
                'id': 813,
                'name': '远端新拉取续播片',
                'duration': 3600,
                'position': {'seconds': 300.0, 'updated_at': remotePullTs},
              },
            ],
          },
          activityHandler: (_) async => {'ok': true},
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);

        // Migrated rows preserve sticky watched state, mark unambiguous zero
        // checkpoints completed, and conservatively keep nonzero positions.
        final migZeroDone = await repo.localProgress(809);
        final migNonZeroDone = await repo.localProgress(810);
        final migActive = await repo.localProgress(811);
        expect(migZeroDone?.finished, isTrue);
        expect(migZeroDone?.checkpointFinished, isTrue);
        expect(migNonZeroDone?.finished, isTrue);
        expect(migNonZeroDone?.checkpointFinished, isFalse);
        expect(migActive?.finished, isFalse);
        expect(migActive?.checkpointFinished, isFalse);

        await repo.setSyncEnabled(true);

        // 1) Finish video 812, then replay to 600s and drain the outbox completely.
        await repo.savePosition(
          812,
          3550000,
          3600000,
          true,
          ended: true,
          syncRemote: true,
        );
        await repo.savePosition(
          812,
          600000,
          3600000,
          false,
          ended: false,
          syncRemote: true,
        );
        final drainReport = await repo.syncWithPeach();
        expect(drainReport.failedWrites, 0);
        expect(await repo.pendingSyncCount(), 0);
        expect(await repo.isWatched(812), isTrue);
        expect(
          putPayloads.where((p) => p.id == 812).last.seconds,
          closeTo(600.0, 0.01),
        );

        // 2) Outbox is now drained. Save a later replay position (900s) with
        // syncRemote: false and no activity -> no outbox row is created,
        // playback_progress keeps sticky finished=1, checkpoint_finished=0.
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await repo.savePosition(
          812,
          900000,
          3600000,
          false,
          ended: false,
          syncRemote: false,
          deltaMs: 0,
          seeks: 0,
        );
        expect(await repo.pendingSyncCount(), 0);
        final local812 = await repo.localProgress(812);
        expect(local812?.positionMs, 900000);
        expect(local812?.finished, isTrue);
        expect(local812?.checkpointFinished, isFalse);

        // 3) Phase 5 fallback MUST send 900.0 (NOT 0.0!) and preserve watched=true.
        // Newly pulled remote checkpoint 813 must have checkpointFinished == false.
        final phase5Report = await repo.syncWithPeach();
        expect(phase5Report.failedWrites, 0);
        final last812 = putPayloads.where((p) => p.id == 812).last;
        expect(last812.seconds, closeTo(900.0, 0.01));
        expect(await repo.isWatched(812), isTrue);
        final pulled813 = await repo.localProgress(813);
        expect(pulled813?.positionMs, 300000);
        expect(pulled813?.finished, isFalse);
        expect(pulled813?.checkpointFinished, isFalse);
      },
    );

    test(
      '10) 撤销对旧版 ambiguous_position_updated_at 的信任：重放一次幂等 PUT 校验后不再重复发送',
      () async {
        final db = PeachDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final putPayloads = <({double seconds, int updatedAt})>[];
        final api = _FakeSubtitleStatsApi(
          itemHandler: (id) async => {
            'id': id,
            'code': 'LEG-POS-$id',
            'name': '旧版位置队列片',
            'medium': 'video',
            'duration': 3600,
            'play_count': 1,
            'play_seconds': 0.0,
            'seek_count': 0,
            'o_count': 0,
          },
          putMemoryHandler: (body, _) async {
            final pos = object(body['position']);
            final secs = (pos['seconds'] as num).toDouble();
            final ts = integer(pos['updated_at']) ?? 0;
            putPayloads.add((seconds: secs, updatedAt: ts));
            return {
              'position': {'seconds': secs, 'updated_at': ts},
              'selected': null,
              'tracks': <Object>[],
            };
          },
          activityHandler: (_) async => {'ok': true},
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);
        await repo.setSyncEnabled(true);

        final ts = db.now;
        // Seed legacy progress outbox row with pre-validation `ambiguous_position_updated_at`
        // and NO `position_pushed_at`, plus an unconfirmed ambiguous activity chunk.
        await db.customStatement(
          'INSERT OR REPLACE INTO playback_progress (asset_id, position_ms, duration_ms, finished, checkpoint_finished, updated_at) VALUES (?,?,?,?,?,?)',
          [920, 420000, 3600000, 0, 0, ts],
        );
        await db.customStatement(
          'INSERT OR REPLACE INTO sync_outbox VALUES (?,?,?,?)',
          [
            'progress',
            '920',
            jsonEncode({
              'position_ms': 420000,
              'duration_ms': 3600000,
              'finished': false,
              'ended': false,
              'delta_ms': 0,
              'seeks': 0,
              'ambiguous_delta_ms': 15000,
              'ambiguous_base_secs': 0.0,
              'ambiguous_position_updated_at': ts,
            }),
            ts,
          ],
        );

        // First sync: MUST NOT trust legacy ambiguous_position_updated_at;
        // replays safe idempotent PUT once to verify, then strips legacy key
        // and persists verified position_pushed_at.
        await repo.syncWithPeach();
        expect(putPayloads.length, 1);
        expect(putPayloads.single.seconds, closeTo(420.0, 0.01));
        expect(putPayloads.single.updatedAt, ts);

        final row = await db
            .customSelect(
              "SELECT payload FROM sync_outbox WHERE domain='progress' AND entity_key='920'",
            )
            .getSingle();
        final payload = object(jsonDecode(row.read<String>('payload')));
        expect(payload['ambiguous_position_updated_at'], isNull);
        expect(payload['position_pushed_at'], ts);

        // Second sync: position_pushed_at is now verified -> 0 additional PUTs!
        await repo.syncWithPeach();
        expect(putPayloads.length, 1);
      },
    );

    test(
      '11) 文件型 v7→v8 升级：保守保留旧版非零重播断点（含/不含旧版 outbox 与未校验标记），同时保留显式 v8 完成态与旧版零位置完成断点',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'peachcine_v7_v8_upgrade_',
        );
        final dbFile = File('${tempDir.path}/peach_v7_upgrade.sqlite');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final legacyTs = DateTime.now().millisecondsSinceEpoch - 60000;
        final db = PeachDatabase(
          NativeDatabase(
            dbFile,
            setup: (raw) {
              final ver =
                  raw.select('PRAGMA user_version').first.columnAt(0) as int;
              if (ver != 0) return;
              for (final sql in [
                ...PeachDatabase.baseSchema,
                ...PeachDatabase.secondSchema,
                PeachDatabase.images,
                ...PeachDatabase.fourthSchema,
                ...PeachDatabase.fifthSchema,
                ...PeachDatabase.sixthSchema,
                ...PeachDatabase.seventhSchema,
              ]) {
                raw.execute(sql);
              }
              // 930: v7 watched replay at 600s, NO progress outbox.
              raw.execute(
                'INSERT INTO playback_progress VALUES (930, 600000, 3600000, 1, ?)',
                [legacyTs],
              );
              // 931: v7 watched replay at 600s, WITH v7 progress outbox
              // (sticky finished=true, sticky ended=true, legacy unverified marker).
              raw.execute(
                'INSERT INTO playback_progress VALUES (931, 600000, 3600000, 1, ?)',
                [legacyTs],
              );
              raw.execute(
                'INSERT INTO sync_outbox VALUES (?, ?, ?, ?)',
                [
                  'progress',
                  '931',
                  jsonEncode({
                    'position_ms': 600000,
                    'duration_ms': 3600000,
                    'finished': true,
                    'ended': true,
                    'delta_ms': 0,
                    'seeks': 0,
                    'ambiguous_position_updated_at': legacyTs,
                  }),
                  legacyTs,
                ],
              );
              // 932: v7 unambiguous zero-position completed row, NO outbox.
              raw.execute(
                'INSERT INTO playback_progress VALUES (932, 0, 3600000, 1, ?)',
                [legacyTs],
              );
              // 933: v7 unambiguous zero-position completed row, WITH v7 outbox.
              raw.execute(
                'INSERT INTO playback_progress VALUES (933, 0, 3600000, 1, ?)',
                [legacyTs],
              );
              raw.execute(
                'INSERT INTO sync_outbox VALUES (?, ?, ?, ?)',
                [
                  'progress',
                  '933',
                  jsonEncode({
                    'position_ms': 0,
                    'duration_ms': 3600000,
                    'finished': true,
                    'ended': true,
                    'delta_ms': 0,
                    'seeks': 0,
                  }),
                  legacyTs,
                ],
              );
              raw.execute('PRAGMA user_version = 7');
            },
          ),
        );
        addTearDown(db.close);

        final putPayloads = <({int id, double seconds, int updatedAt})>[];
        final api = _FakeSubtitleStatsApi(
          putMemoryHandler: (body, params) async {
            final video = string(params['video']);
            final id = int.parse(video.split(':').last);
            final pos = object(body['position']);
            final secs = (pos['seconds'] as num).toDouble();
            final ts = integer(pos['updated_at']) ?? 0;
            putPayloads.add((id: id, seconds: secs, updatedAt: ts));
            return {
              'position': {'seconds': secs, 'updated_at': ts},
              'selected': null,
              'tracks': <Object>[],
            };
          },
          activityHandler: (_) async => {'ok': true},
        );
        final repo = Repository(api, db);
        addTearDown(repo.dispose);
        addTearDown(api.close);

        // 1) Pre-sync migrated state on file-backed DB.
        final p930 = await repo.localProgress(930);
        final p931 = await repo.localProgress(931);
        final p932 = await repo.localProgress(932);
        final p933 = await repo.localProgress(933);
        expect(p930?.positionMs, 600000);
        expect(p930?.finished, isTrue);
        expect(p930?.checkpointFinished, isFalse);
        expect(p931?.positionMs, 600000);
        expect(p931?.finished, isTrue);
        expect(p931?.checkpointFinished, isFalse);
        expect(p932?.positionMs, 0);
        expect(p932?.finished, isTrue);
        expect(p932?.checkpointFinished, isTrue);
        expect(p933?.positionMs, 0);
        expect(p933?.finished, isTrue);
        expect(p933?.checkpointFinished, isTrue);

        // 2) First sync after v7->v8 upgrade.
        await repo.setSyncEnabled(true);
        final report = await repo.syncWithPeach();
        expect(report.failedWrites, 0);

        // 930 (no outbox) and 931 (v7 outbox + legacy unverified marker):
        // both send 600.0, retain 600000 locally, and remain watched.
        final puts930 = putPayloads.where((p) => p.id == 930).toList();
        final puts931 = putPayloads.where((p) => p.id == 931).toList();
        expect(puts930, hasLength(1));
        expect(puts930.single.seconds, closeTo(600.0, 0.01));
        expect(puts931, hasLength(1));
        expect(puts931.single.seconds, closeTo(600.0, 0.01));
        expect((await repo.localProgress(930))?.positionMs, 600000);
        expect((await repo.localProgress(931))?.positionMs, 600000);
        expect(await repo.isWatched(930), isTrue);
        expect(await repo.isWatched(931), isTrue);

        // 932 & 933 (legacy unambiguous zero checkpoints): both send 0.0 and stay watched.
        final puts932 = putPayloads.where((p) => p.id == 932).toList();
        final puts933 = putPayloads.where((p) => p.id == 933).toList();
        expect(puts932, hasLength(1));
        expect(puts932.single.seconds, closeTo(0.0, 0.01));
        expect(puts933, hasLength(1));
        expect(puts933.single.seconds, closeTo(0.0, 0.01));
        expect(await repo.isWatched(932), isTrue);
        expect(await repo.isWatched(933), isTrue);

        // 3) Explicit v8 completion (with and without outbox) still sends 0.0.
        await repo.savePosition(
          934,
          3550000,
          3600000,
          true,
          ended: true,
          syncRemote: true,
        );
        await repo.savePosition(
          935,
          3550000,
          3600000,
          true,
          ended: true,
          syncRemote: false,
        );
        expect((await repo.localProgress(934))?.checkpointFinished, isTrue);
        expect((await repo.localProgress(935))?.checkpointFinished, isTrue);

        final v8Report = await repo.syncWithPeach();
        expect(v8Report.failedWrites, 0);
        expect(
          putPayloads.where((p) => p.id == 934).last.seconds,
          closeTo(0.0, 0.01),
        );
        expect(
          putPayloads.where((p) => p.id == 935).last.seconds,
          closeTo(0.0, 0.01),
        );
        expect(await repo.isWatched(934), isTrue);
        expect(await repo.isWatched(935), isTrue);
      },
    );
  });
}
