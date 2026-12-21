import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/data/repository.dart';
import 'package:peachcine/features/browse.dart';
import 'package:peachcine/features/playlists.dart';
import 'package:peachcine/theme/peach_theme.dart';

class _DiscoveryApi extends PeachApi {
  _DiscoveryApi({
    this.itemsResponse,
    this.relatedResponse,
    this.relatedGate,
    this.failRelated = false,
    this.playlistsResponse,
    this.failPlaylists = false,
    this.playlistDetailResponse,
    this.failPlaylistDetail = false,
    this.failRandom = false,
    this.randomItems,
    this.randomGate,
    this.randomHasMore = false,
  }) : super(ServerAddress('127.0.0.1', 1), '');

  Json? itemsResponse;
  Json? relatedResponse;
  Completer<void>? relatedGate;
  bool failRelated;
  Json? playlistsResponse;
  bool failPlaylists;
  Json? playlistDetailResponse;
  bool failPlaylistDetail;
  bool failRandom;
  List<Json>? randomItems;
  Completer<void>? randomGate;
  bool randomHasMore;

  final List<(String path, Map<String, dynamic> params)> calls = [];
  int writeCalls = 0;

  @override
  Future<T?> read<T>(
    String path, {
    Map<String, dynamic> params = const {},
    ResponseType? type,
  }) async {
    calls.add((path, Map<String, dynamic>.from(params)));
    return null;
  }

  @override
  Future<Json> postJson(String path, Json body, {cancelToken}) async {
    writeCalls++;
    throw StateError('Read-only discovery must not call POST $path');
  }

  @override
  Future<Json> putJson(
    String path,
    Json body, {
    Map<String, dynamic> params = const {},
    cancelToken,
  }) async {
    writeCalls++;
    throw StateError('Read-only discovery must not call PUT $path');
  }

  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    calls.add((path, Map<String, dynamic>.from(params)));
    switch (path) {
      case '/api/items':
        if (params['summary_only'] == '1') {
          return {'work_total': 12, 'total': 15};
        }
        if (params['sort'] == 'rand') {
          if (randomGate != null && !randomGate!.isCompleted) {
            await randomGate!.future;
          }
          if (failRandom) {
            throw const PeachFailure('网络暂不可用', offline: true);
          }
          return {
            'items': randomItems ?? itemsResponse?['items'] ?? const [],
            'has_more': randomHasMore,
          };
        }
        return itemsResponse ?? {'items': const [], 'has_more': false};
      case '/api/player/recent':
        return {'items': const []};
      case '/api/libraries':
        return {
          'libraries': [
            {'id': 'lib1', 'name': '主媒体库'},
          ],
        };
      case '/api/facets':
        return {
          'tags': [
            {'k': '剧情', 'n': 3},
            {'k': '动作', 'n': 2},
          ],
        };
      case '/api/item':
        final id = int.tryParse('${params['id']}') ?? 1;
        return {
          'id': id,
          'name': '详情页主作品 #$id',
          'code': 'ITEM-$id',
          'medium': 'video',
          'duration': 3600,
          'has_cover': false,
          'studio': '桃匣影业',
          'tags': [
            {'k': '剧情'},
          ],
          'performers': const ['测试艺人'],
          'entity_refs': const {'performer': []},
          'entities': const {'series': []},
          'sample_images': const [],
        };
      case '/api/editions':
      case '/api/parts':
        return {'items': const []};
      case '/api/related':
        if (relatedGate != null && !relatedGate!.isCompleted) {
          await relatedGate!.future;
        }
        if (failRelated) {
          throw const PeachFailure('相关推荐加载失败', status: 500);
        }
        return relatedResponse ?? {'items': const []};
      case '/api/playlists':
        if (failPlaylists) {
          throw const PeachFailure('播放列表暂不可用', offline: true);
        }
        return playlistsResponse ?? {'items': const []};
      case '/api/playlist':
        if (failPlaylistDetail) {
          throw const PeachFailure('服务端没有找到该资源', status: 404);
        }
        return playlistDetailResponse ??
            {
              'id': int.tryParse('${params['id']}') ?? 1,
              'name': '默认播放列表',
              'source_kind': 'manual',
              'item_count': 0,
              'items': const [],
            };
      default:
        return {};
    }
  }
}

Widget _buildRouterApp({
  required PeachApi api,
  required PeachDatabase db,
  required String initialLocation,
  required List<String> navigated,
  double textScale = 1.0,
  void Function(Repository repo)? onRepo,
}) {
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(path: '/', builder: (_, _) => const HomePage()),
      GoRoute(path: '/library', builder: (_, _) => const CatalogPageView()),
      GoRoute(path: '/catalog', builder: (_, _) => const CatalogPageView()),
      GoRoute(path: '/playlists', builder: (_, _) => const PlaylistsPage()),
      GoRoute(
        path: '/playlist/:id',
        builder: (_, state) =>
            PlaylistDetailPage(int.parse(state.pathParameters['id']!)),
      ),
      GoRoute(
        path: '/item/:id',
        builder: (_, state) {
          navigated.add(state.uri.toString());
          return ItemPage(int.parse(state.pathParameters['id']!));
        },
      ),
      GoRoute(
        path: '/play',
        builder: (_, state) {
          navigated.add(state.uri.toString());
          return Scaffold(
            appBar: AppBar(title: const Text('播放器占位')),
            body: Center(
              child: Text(
                'PLAY:${state.uri.queryParameters['id']}:${state.uri.queryParameters['title']}',
              ),
            ),
          );
        },
      ),
      GoRoute(
        path: '/saved/:kind',
        builder: (_, state) => Scaffold(body: Text('SAVED:${state.uri}')),
      ),
      GoRoute(
        path: '/stats',
        builder: (_, _) => const Scaffold(body: Text('STATS')),
      ),
      GoRoute(
        path: '/history',
        builder: (_, _) => const Scaffold(body: Text('HISTORY')),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const Scaffold(body: Text('SETTINGS')),
      ),
    ],
  );
  return ProviderScope(
    key: UniqueKey(),
    overrides: [
      repoProvider.overrideWith((ref) {
        final repo = Repository(
          api,
          db,
          onWatchedChanged: () =>
              ref.read(watchedVersionProvider.notifier).state++,
          onSavedChanged: () => ref.read(savedVersionProvider.notifier).state++,
        );
        onRepo?.call(repo);
        ref.onDispose(repo.dispose);
        return repo;
      }),
    ],
    child: MaterialApp.router(
      theme: PeachTheme.dark,
      routerConfig: router,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
    ),
  );
}

Future<void> _selectPopupOption(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, label));
  await tester.pumpAndSettle();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  group('pickRandomCandidate 策略', () {
    const a1 = Asset(id: 1, name: '作品一');
    const a2 = Asset(id: 2, name: '作品二');
    const a3 = Asset(id: 3, name: '作品三');

    test('默认优先从未看候选中抽，全已看时兜底抽全部候选', () {
      final onlyUnwatched = pickRandomCandidate(
        const [a1, a2, a3],
        const {1, 2},
        random: Random(0),
      );
      expect(onlyUnwatched?.id, 3);

      final allWatched = pickRandomCandidate(
        const [a1, a2],
        const {1, 2},
        random: Random(1),
      );
      expect(allWatched, isNotNull);
      expect({1, 2}, contains(allWatched!.id));
    });

    test('按观看筛选严格限定未看或已看候选，空候选返回 null', () {
      expect(
        pickRandomCandidate(
          const [a1, a2],
          const {1, 2},
          filter: WatchFilter.unwatched,
        ),
        isNull,
      );
      expect(
        pickRandomCandidate(
          const [a1, a2],
          const {2},
          filter: WatchFilter.watched,
        )?.id,
        2,
      );
      expect(pickRandomCandidate(const [], const {}), isNull);
    });

    test('buildRandomDeck 去重、优先未看并避开已推荐项及上一次首项', () {
      final deck = buildRandomDeck(
        const [a1, a1, a2, a3],
        const {1},
        excludeIds: const {2},
        random: Random(0),
      );
      expect(deck.map((e) => e.id).toList(), [3, 1, 2]);

      final reshuffled = buildRandomDeck(
        const [a1, a2],
        const {},
        excludeIds: const {1, 2},
        avoidFirstId: 1,
        random: Random(0),
      );
      expect(reshuffled.first.id, isNot(1));
      expect(reshuffled.length, 2);

      // onlyFresh keeps only unseen candidates when reopening mid-cycle.
      final freshOnly = buildRandomDeck(
        const [a1, a2, a3],
        const {},
        excludeIds: const {1},
        onlyFresh: true,
        random: Random(0),
      );
      expect(freshOnly.map((e) => e.id).toSet(), {2, 3});
      expect(freshOnly.length, 2);
    });
  });

  group('详情页「相关作品」推荐（GET /api/related）', () {
    testWidgets('异步不阻塞详情渲染、展示卡片并可跳转，360dp + 1.5x 无溢出', (tester) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final gate = Completer<void>();
      final api = _DiscoveryApi(
        relatedGate: gate,
        relatedResponse: {
          'items': [
            // Self-id and malformed entry should be filtered out safely.
            {'id': 10, 'name': '自身不应出现'},
            {'id': 'bad', 'name': '异常条目'},
            {
              'id': 20,
              'name': '相关推荐作品一用于测试超长标题两行省略与大字体排版',
              'code': 'REL-020',
              'duration': 5400,
              'has_cover': false,
            },
            {
              'id': 21,
              'name': '相关推荐作品二',
              'code': 'REL-021',
              'duration': 3200,
              'has_cover': false,
            },
          ],
        },
      );
      final repo = Repository(api, db);
      await repo.setWatched(20, true, duration: 5400000);
      repo.dispose();
      addTearDown(db.close);
      addTearDown(api.close);

      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final navigated = <String>[];
      await tester.pumpWidget(
        _buildRouterApp(
          api: api,
          db: db,
          initialLocation: '/item/10',
          navigated: navigated,
          textScale: 1.5,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Main detail renders immediately while /api/related is still pending.
      expect(find.text('详情页主作品 #10'), findsOneWidget);
      expect(find.text('相关作品'), findsNothing);

      gate.complete();
      await tester.pumpAndSettle();

      // Scroll to bottom to verify related section renders cleanly.
      await tester.scrollUntilVisible(
        find.text('相关作品'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('相关作品'), findsOneWidget);
      expect(find.text('REL-020'), findsOneWidget);
      expect(find.text('自身不应出现'), findsNothing);
      expect(api.calls.any((c) => c.$1 == '/api/related'), isTrue);
      expect(api.writeCalls, 0);

      await tester.tap(find.text('REL-020'));
      await tester.pumpAndSettle();
      expect(navigated, contains('/item/20'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('相关作品接口为空或异常时静默隐藏，不影响详情页', (tester) async {
      for (final fail in [false, true]) {
        final db = PeachDatabase(NativeDatabase.memory());
        final api = _DiscoveryApi(
          failRelated: fail,
          relatedResponse: {'items': const []},
        );
        addTearDown(db.close);
        addTearDown(api.close);

        await tester.pumpWidget(
          _buildRouterApp(
            api: api,
            db: db,
            initialLocation: '/item/10',
            navigated: <String>[],
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('详情页主作品 #10'), findsOneWidget);
        expect(find.text('相关作品'), findsNothing);
        expect(find.text('相关推荐加载失败'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('「随便看 / 随机推荐」', () {
    testWidgets('HomePage 随便看打开预览底板、换一部不重复且可进详情或播放，360dp + 1.5x 无溢出', (
      tester,
    ) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _DiscoveryApi(
        randomItems: [
          {'id': 101, 'name': '已看作品', 'code': 'W-101', 'has_cover': false},
          {
            'id': 102,
            'name': '未看作品一',
            'code': 'U-102',
            'medium': 'video',
            'has_cover': false,
          },
          {
            'id': 103,
            'name': '未看作品二',
            'code': 'U-103',
            'medium': 'video',
            'has_cover': false,
          },
        ],
      );
      final repo = Repository(api, db);
      await repo.setWatched(101, true, duration: 60000);
      repo.dispose();
      addTearDown(db.close);
      addTearDown(api.close);

      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final navigated = <String>[];
      await tester.pumpWidget(
        _buildRouterApp(
          api: api,
          db: db,
          initialLocation: '/',
          navigated: navigated,
          textScale: 1.5,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('PeachCine'), findsOneWidget);
      await tester.tap(find.text('随便看'));
      await tester.pumpAndSettle();

      // First item must be unwatched (102 or 103), showing preview sheet.
      expect(find.text('查看详情'), findsOneWidget);
      expect(find.text('换一部'), findsOneWidget);
      final firstCode = find.text('U-102').evaluate().isNotEmpty
          ? 'U-102'
          : 'U-103';
      final otherUnwatchedCode = firstCode == 'U-102' ? 'U-103' : 'U-102';

      // Tap 换一部 -> must advance to the other unwatched item without repeating.
      await tester.tap(find.text('换一部'));
      await tester.pumpAndSettle();
      expect(find.text(otherUnwatchedCode), findsOneWidget);
      expect(find.text(firstCode), findsNothing);

      // Tap 查看详情 -> navigates to that item's detail page.
      await tester.tap(find.text('查看详情'));
      await tester.pumpAndSettle();
      final expectedId = otherUnwatchedCode == 'U-102' ? 102 : 103;
      expect(navigated.last, '/item/$expectedId');
      expect(
        api.calls.any((c) => c.$1 == '/api/items' && c.$2['sort'] == 'rand'),
        isTrue,
      );
      expect(api.writeCalls, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('HomePage 随便看接口异常且无缓存时提示错误而不崩溃', (tester) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _DiscoveryApi(failRandom: true, itemsResponse: {'items': []});
      addTearDown(db.close);
      addTearDown(api.close);

      final navigated = <String>[];
      await tester.pumpWidget(
        _buildRouterApp(
          api: api,
          db: db,
          initialLocation: '/',
          navigated: navigated,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('随便看'));
      await tester.pumpAndSettle();

      expect(navigated, isEmpty);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('CatalogPageView 随便看遵循当前筛选与观看状态，360dp + 2.0x 无溢出', (
      tester,
    ) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _DiscoveryApi(
        itemsResponse: {
          'items': [
            {'id': 201, 'name': '动作片已看', 'code': 'CAT-201', 'has_cover': false},
            {'id': 202, 'name': '动作片未看', 'code': 'CAT-202', 'has_cover': false},
          ],
          'has_more': false,
        },
        randomItems: [
          {'id': 201, 'name': '动作片已看', 'code': 'CAT-201', 'has_cover': false},
          {'id': 202, 'name': '动作片未看', 'code': 'CAT-202', 'has_cover': false},
        ],
      );
      final repo = Repository(api, db);
      await repo.setWatched(201, true, duration: 60000);
      repo.dispose();
      addTearDown(db.close);
      addTearDown(api.close);

      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final navigated = <String>[];
      await tester.pumpWidget(
        _buildRouterApp(
          api: api,
          db: db,
          initialLocation: '/library',
          navigated: navigated,
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();

      // Switch watch filter to 仅已看 and pick random -> must choose 201.
      final watchPill = find.text('观看 · 全部');
      await tester.ensureVisible(watchPill);
      await tester.tap(watchPill);
      await tester.pumpAndSettle();
      await _selectPopupOption(tester, '仅已看');

      await tester.tap(find.text('随便看'));
      await tester.pumpAndSettle();

      expect(find.text('当前筛选范围仅 1 部候选作品'), findsOneWidget);
      await tester.tap(find.text('查看详情'));
      await tester.pumpAndSettle();

      expect(navigated.last, '/item/201');
      expect(api.writeCalls, 0);
      expect(tester.takeException(), isNull);
    });
  });

  group('媒体库「未看 / 已看」筛选', () {
    testWidgets('在 360dp + 1.5x 下切换全部/仅未看/仅已看、兼容其他筛选并显示清晰空态', (tester) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _DiscoveryApi(
        itemsResponse: {
          'items': [
            {
              'id': 301,
              'name': '已看作品标题',
              'code': 'WATCH-301',
              'duration': 3600,
              'has_cover': false,
            },
            {
              'id': 302,
              'name': '未看作品标题',
              'code': 'FRESH-302',
              'duration': 4200,
              'has_cover': false,
            },
          ],
          'has_more': false,
        },
      );
      final seedRepo = Repository(api, db);
      await seedRepo.setWatched(301, true, duration: 3600000);
      seedRepo.dispose();
      addTearDown(db.close);
      addTearDown(api.close);

      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late Repository activeRepo;
      await tester.pumpWidget(
        _buildRouterApp(
          api: api,
          db: db,
          initialLocation: '/library',
          navigated: <String>[],
          textScale: 1.5,
          onRepo: (repo) => activeRepo = repo,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('WATCH-301'), findsOneWidget);
      expect(find.text('FRESH-302'), findsOneWidget);
      expect(find.text('馆藏 · 2 条'), findsOneWidget);

      // Filter to 仅未看
      final watchPill = find.text('观看 · 全部');
      await tester.ensureVisible(watchPill);
      await tester.tap(watchPill);
      await tester.pumpAndSettle();
      await _selectPopupOption(tester, '仅未看');

      expect(find.text('观看 · 仅未看'), findsOneWidget);
      expect(find.text('FRESH-302'), findsOneWidget);
      expect(find.text('WATCH-301'), findsNothing);
      expect(find.text('符合条件 · 1 条'), findsOneWidget);

      // Filter to 仅已看
      await tester.tap(find.text('观看 · 仅未看'));
      await tester.pumpAndSettle();
      await _selectPopupOption(tester, '仅已看');

      expect(find.text('观看 · 仅已看'), findsOneWidget);
      expect(find.text('WATCH-301'), findsOneWidget);
      expect(find.text('FRESH-302'), findsNothing);

      // Clear filters resets watch filter too
      await tester.tap(find.text('清除条件'));
      await tester.pumpAndSettle();
      expect(find.text('观看 · 全部'), findsOneWidget);
      expect(find.text('WATCH-301'), findsOneWidget);
      expect(find.text('FRESH-302'), findsOneWidget);

      // Mark remaining item watched and switch to 仅未看 -> clear empty state
      await activeRepo.setWatched(302, true, duration: 4200000);
      await tester.pumpAndSettle();
      final resetPill = find.text('观看 · 全部');
      await tester.ensureVisible(resetPill);
      await tester.tap(resetPill);
      await tester.pumpAndSettle();
      await _selectPopupOption(tester, '仅未看');

      expect(find.text('当前筛选下的作品都已看过'), findsOneWidget);
      expect(find.text('清除筛选'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Peach 服务端播放列表（只读 GET）', () {
    testWidgets('从首页快捷入口进入播放列表页与详情页、从头播放跳过已消失条目，360dp + 1.5x 无溢出', (
      tester,
    ) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _DiscoveryApi(
        playlistsResponse: {
          'items': [
            {
              'id': 7,
              'name': '周末精选夜场超长播放列表标题测试大字体显示',
              'source_kind': 'mix',
              'current_asset_id': 502,
              'preview_asset_id': 501,
              'preview_ids': [502, 501],
              'item_count': 3,
              'updated_at': '2026-01-01T00:00:00Z',
              'faces': [
                {
                  'id': 1,
                  'name': '艺人甲',
                  'kind': 'performer',
                  'has_image': false,
                },
                {
                  'id': 2,
                  'name': '艺人乙',
                  'kind': 'performer',
                  'has_image': false,
                },
              ],
            },
          ],
        },
        playlistDetailResponse: {
          'id': 7,
          'name': '周末精选夜场超长播放列表标题测试大字体显示',
          'source_kind': 'mix',
          'current_asset_id': 502,
          'item_count': 3,
          'items': [
            {
              'id': 500,
              'name': '已不在盘上的第一部',
              'code': 'GONE-500',
              'duration': 1800,
              'position': 0,
              'has_thumb': false,
              'disposal': 'vanished',
            },
            {
              'id': 501,
              'name': '第一部可播放作品标题',
              'code': 'PL-501',
              'studio': '星河社',
              'duration': 3600,
              'position': 1,
              'has_thumb': true,
              'disposal': null,
            },
            {
              'id': 502,
              'name': '续播位置作品标题',
              'code': 'PL-502',
              'duration': 2400,
              'position': 2,
              'has_thumb': true,
              'disposal': null,
            },
          ],
        },
      );
      final seedRepo = Repository(api, db);
      await seedRepo.setWatched(501, true, duration: 3600000);
      seedRepo.dispose();
      addTearDown(db.close);
      addTearDown(api.close);

      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final navigated = <String>[];
      await tester.pumpWidget(
        _buildRouterApp(
          api: api,
          db: db,
          initialLocation: '/',
          navigated: navigated,
          textScale: 1.5,
        ),
      );
      await tester.pumpAndSettle();

      // HomePage shortcut enters /playlists (and displays 统计榜单 in 2x2 grid)
      expect(find.text('统计榜单'), findsOneWidget);
      expect(find.text('播放列表'), findsOneWidget);
      await tester.tap(find.text('播放列表'));
      await tester.pumpAndSettle();

      expect(find.text('3 部作品'), findsOneWidget);
      expect(find.text('Mix'), findsOneWidget);
      expect(find.text('艺人甲 · 艺人乙'), findsOneWidget);

      // Tap playlist card -> /playlist/7
      await tester.tap(find.text('周末精选夜场超长播放列表标题测试大字体显示'));
      await tester.pumpAndSettle();

      expect(find.text('共 3 部作品'), findsOneWidget);
      expect(find.text('从头播放'), findsOneWidget);
      expect(find.text('继续播放'), findsOneWidget);
      expect(api.calls.any((c) => c.$1 == '/api/playlists'), isTrue);
      expect(
        api.calls.any((c) => c.$1 == '/api/playlist' && c.$2['id'] == '7'),
        isTrue,
      );
      expect(api.writeCalls, 0);

      // Scroll down to verify entries below the header card at 360dp + 1.5x.
      await tester.scrollUntilVisible(
        find.text('PL-501'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('文件已消失'), findsOneWidget);
      expect(find.text('PL-501'), findsOneWidget);

      // Scroll back up to tap 从头播放 -> skips vanished 500, launches /play for 501.
      await tester.scrollUntilVisible(
        find.text('从头播放'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('从头播放'));
      await tester.pumpAndSettle();
      expect(find.text('PLAY:501:第一部可播放作品标题'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('播放列表页与详情页空态和异常兜底正常渲染', (tester) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final emptyApi = _DiscoveryApi(playlistsResponse: {'items': const []});
      addTearDown(db.close);
      addTearDown(emptyApi.close);

      await tester.pumpWidget(
        _buildRouterApp(
          api: emptyApi,
          db: db,
          initialLocation: '/playlists',
          navigated: <String>[],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无播放列表'), findsOneWidget);

      final failApi = _DiscoveryApi(failPlaylists: true);
      addTearDown(failApi.close);

      await tester.pumpWidget(
        _buildRouterApp(
          api: failApi,
          db: db,
          initialLocation: '/playlists',
          navigated: <String>[],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('播放列表暂不可用'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      final failDetailApi = _DiscoveryApi(failPlaylistDetail: true);
      addTearDown(failDetailApi.close);

      await tester.pumpWidget(
        _buildRouterApp(
          api: failDetailApi,
          db: db,
          initialLocation: '/playlist/999',
          navigated: <String>[],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('服务端没有找到该资源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('播放列表畸形 preview_ids/faces 与单条异常记录不导致整页失败', (tester) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _DiscoveryApi(
        playlistsResponse: {
          'items': [
            {'id': 'bad-id', 'name': '非法ID条目'},
            {
              'id': 11,
              'name': '畸形字段容错列表',
              'source_kind': 'manual',
              'preview_ids': 'not-a-list',
              'faces': 'not-a-list',
              'item_count': 2,
            },
            {
              'id': 12,
              'name': '正常播放列表',
              'source_kind': 'manual',
              'preview_ids': [601, 'bad'],
              'faces': [
                {'id': 1, 'name': '正常艺人', 'kind': 'performer'},
                'bad-face',
              ],
              'item_count': 1,
            },
          ],
        },
      );
      addTearDown(db.close);
      addTearDown(api.close);

      await tester.pumpWidget(
        _buildRouterApp(
          api: api,
          db: db,
          initialLocation: '/playlists',
          navigated: <String>[],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('非法ID条目'), findsNothing);
      expect(find.text('畸形字段容错列表'), findsOneWidget);
      expect(find.text('正常播放列表'), findsOneWidget);
      expect(find.text('正常艺人'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('评审回归：随机挑片筛选快照、分页抽样提示与 2.0x 首页快捷卡', () {
    testWidgets('筛选条件切换后丢弃过期随机挑片响应，分页抽样未命中时给出明确提示', (tester) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final gate = Completer<void>();
      final api = _DiscoveryApi(
        itemsResponse: {
          'items': [
            {'id': 701, 'name': '已看作品', 'code': 'SNAP-701', 'has_cover': false},
          ],
          'has_more': true,
        },
        randomItems: [
          {'id': 701, 'name': '已看作品', 'code': 'SNAP-701', 'has_cover': false},
        ],
        randomGate: gate,
        randomHasMore: true,
      );
      final seedRepo = Repository(api, db);
      await seedRepo.setWatched(701, true, duration: 60000);
      seedRepo.dispose();
      addTearDown(db.close);
      addTearDown(api.close);

      final navigated = <String>[];
      await tester.pumpWidget(
        _buildRouterApp(
          api: api,
          db: db,
          initialLocation: '/library',
          navigated: navigated,
        ),
      );
      await tester.pumpAndSettle();

      // Start random pick while watch filter is 全部; before response arrives,
      // switch watch filter to 仅未看 -> stale response must be discarded.
      await tester.tap(find.text('随便看'));
      await tester.pump();
      final watchPill = find.text('观看 · 全部');
      await tester.ensureVisible(watchPill);
      await tester.tap(watchPill);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _selectPopupOption(tester, '仅未看');

      gate.complete();
      await tester.pumpAndSettle();
      expect(navigated, isEmpty);
      expect(find.text('查看详情'), findsNothing);

      // Now trigger random pick again under 仅未看 where current sample misses
      // but has_more == true -> should display pagination sampling hint.
      await tester.tap(find.text('随便看'));
      await tester.pumpAndSettle();
      expect(navigated, isEmpty);
      expect(find.text('当前抽样未命中，可继续加载或再试一次'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('HomePage 360dp + 2.0x 字号下四个快捷卡完整可读无溢出', (tester) async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _DiscoveryApi(
        itemsResponse: {'items': const [], 'has_more': false},
      );
      addTearDown(db.close);
      addTearDown(api.close);

      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _buildRouterApp(
          api: api,
          db: db,
          initialLocation: '/',
          navigated: <String>[],
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();

      for (final label in ['稍后再看', '想要', '播放列表', '统计榜单']) {
        final finder = find.text(label);
        expect(finder, findsOneWidget);
        final textWidget = tester.widget<Text>(finder);
        expect(textWidget.maxLines, 2);
      }
      expect(tester.takeException(), isNull);
    });
  });
}
