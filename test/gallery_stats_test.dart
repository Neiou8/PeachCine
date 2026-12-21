import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/data/repository.dart';
import 'package:peachcine/features/gallery_stats.dart';
import 'package:peachcine/features/updates.dart';
import 'package:peachcine/theme/peach_theme.dart';

typedef _Handler =
    Future<Json> Function(String path, Map<String, dynamic> params);

class _FakeApi extends PeachApi {
  _FakeApi(this._handler) : super(ServerAddress('127.0.0.1', 1), '');
  final _Handler _handler;
  final calls = <(String, Map<String, dynamic>)>[];

  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    calls.add((path, Map<String, dynamic>.from(params)));
    return _handler(path, params);
  }
}

class _FakeRepo extends Repository {
  _FakeRepo(super.api, super.db);

  @override
  Future<Uint8List?> image(String path) async => null;
}

Widget _wrapApp({
  required Repository repo,
  required Widget home,
  ThemeData? theme,
  double textScale = 1.0,
}) => ProviderScope(
  overrides: [repoProvider.overrideWithValue(repo)],
  child: MaterialApp(
    theme: theme ?? PeachTheme.dark,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: home,
  ),
);

void main() {
  testWidgets('EntityPhotosSection 展示套图、跳转 PhotoSetPage 并打开全屏画廊', (
    tester,
  ) async {
    final api = _FakeApi((path, params) async {
      if (path == '/api/photos') {
        return {
          'kind': 'performer',
          'name': '艺人甲',
          'entity_id': 7,
          'total': 3,
          'sample_total': 4,
          'sets': [
            {
              'id': 'code:ABC-001',
              'kind': 'code',
              'code': 'ABC-001',
              'name': '官方样张作品',
              'title': 'ABC-001 官方样张作品',
              'n': 4,
              'release_date': '2026-08-01',
              'site_label': 'JavDB',
              'has_cover': true,
            },
            {
              'id': 101,
              'kind': 'dir',
              'title': '',
              'title_code': 'labels.photoSet.untitled',
              'n': 3,
              'bytes': 5 * 1024 * 1024,
              'location': 'local',
            },
          ],
          'items': [
            {'id': 101, 'name': '001.jpg', 'size': 1024, 'location': 'local'},
          ],
          'has_more': false,
        };
      }
      if (path == '/api/photo-set') {
        final offset = int.tryParse('${params['offset'] ?? 0}') ?? 0;
        if (offset == 0) {
          return {
            'id': 101,
            'title': '夏日写真集',
            'location': 'local',
            'total': 3,
            'has_more': true,
            'items': [
              {'id': 101, 'name': '001.jpg', 'size': 1024, 'location': 'local'},
              {'id': 102, 'name': '002.jpg', 'size': 1024, 'location': 'local'},
            ],
          };
        }
        return {
          'id': 101,
          'title': '夏日写真集',
          'location': 'local',
          'total': 3,
          'has_more': false,
          'items': [
            {'id': 103, 'name': '003.jpg', 'size': 1024, 'location': 'local'},
          ],
        };
      }
      return {};
    });
    final db = PeachDatabase(NativeDatabase.memory());
    final repo = _FakeRepo(api, db);
    addTearDown(api.close);
    addTearDown(db.close);

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrapApp(
        repo: repo,
        textScale: 1.5,
        home: const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: EntityPhotosSection('performer', 7),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('写真 / 图集'), findsOneWidget);
    expect(find.text('2 组 · 7 张'), findsOneWidget);
    expect(find.text('ABC-001 官方样张作品'), findsOneWidget);
    expect(find.text('未命名图集'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('未命名图集'));
    await tester.pumpAndSettle();

    expect(find.byType(PhotoSetPage), findsOneWidget);
    expect(find.text('夏日写真集'), findsOneWidget);
    expect(find.text('共 3 张'), findsOneWidget);
    expect(find.text('加载更多'), findsOneWidget);

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(find.text('加载更多'), findsNothing);
    expect(
      api.calls
          .where((c) => c.$1 == '/api/photo-set')
          .map((c) => c.$2['offset']),
      ['0', '2'],
    );

    await tester.tap(find.bySemanticsLabel('查看第 1 张图片'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('EntityPhotosSection 在无数据或接口异常时静默隐藏且不阻塞 PersonPage', (
    tester,
  ) async {
    final api = _FakeApi((path, params) async {
      if (path == '/api/photos') {
        throw const PeachFailure('服务端没有找到该资源', status: 404);
      }
      if (path == '/api/entity') {
        return {
          'id': 9,
          'canonical_name': '静默测试艺人',
          'has_image': false,
          'asset_count': 1,
        };
      }
      if (path == '/api/items') {
        return {'items': const [], 'has_more': false};
      }
      return {};
    });
    final db = PeachDatabase(NativeDatabase.memory());
    final repo = _FakeRepo(api, db);
    addTearDown(api.close);
    addTearDown(db.close);

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrapApp(repo: repo, home: const PersonPage('performer', 9, '')),
    );
    await tester.pumpAndSettle();

    expect(find.text('静默测试艺人'), findsOneWidget);
    expect(find.text('写真 / 图集'), findsNothing);
    expect(find.text('服务端没有找到该资源'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PhotoSetPage 样张模式与 360dp 1.5x/2.0x 浅深色主题无溢出', (tester) async {
    final api = _FakeApi((_, _) async => {});
    final db = PeachDatabase(NativeDatabase.memory());
    final repo = _FakeRepo(api, db);
    addTearDown(api.close);
    addTearDown(db.close);

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    for (final theme in [PeachTheme.light, PeachTheme.dark]) {
      for (final scale in [1.5, 2.0]) {
        await tester.pumpWidget(
          _wrapApp(
            repo: repo,
            theme: theme,
            textScale: scale,
            home: const PhotoSetPage(
              code: 'SAMPLE-009',
              sampleCount: 4,
              title: 'SAMPLE-009 官方样张长标题验证',
              subtitle: 'JavDB 样张 · 2026-10-01',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('共 4 张'), findsOneWidget);
        expect(api.calls, isEmpty);
        expect(
          tester.takeException(),
          isNull,
          reason: 'PhotoSetPage ${theme.brightness} scale $scale',
        );
      }
    }

    await tester.tap(find.bySemanticsLabel('查看第 2 张图片'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 4'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('StatsPage 展示统计摘要与榜单，并验证艺人/标签/厂牌点击跳转参数', (tester) async {
    final api = _FakeApi((path, params) async {
      if (path == '/api/stats') {
        return {
          'attribution': {'videos': 1234},
          'by_loc': [
            {
              'k': 'local',
              'n': 1000,
              'bytes': 2 * 1024 * 1024 * 1024 * 1024,
              'videos': 900,
            },
            {
              'k': '115',
              'n': 334,
              'bytes': 512 * 1024 * 1024 * 1024,
              'videos': 334,
            },
          ],
          'by_medium': [
            {'k': 'video', 'n': 1234, 'bytes': 2500000000000},
            {'k': 'image', 'n': 420, 'bytes': 800000000},
          ],
          'by_quality': [
            {'k': '4K', 'n': 120},
            {'k': '1080P', 'n': 880},
            {'k': 'low', 'n': 234, 'label_code': 'taste.qualityBand.low'},
          ],
          'by_length': [
            {'k': 'short', 'n': 100},
            {'k': 'medium', 'n': 800},
            {'k': 'long', 'n': 334},
          ],
          'consumption': {'played': 88, 'play_seconds': 45000, 'liked': 21},
          'top_tags': [
            {'k': '剧情', 'n': 320, 'cat': 'theme'},
            {'k': '高清', 'n': 210, 'cat': 'quality'},
          ],
        };
      }
      if (path == '/api/tops') {
        return {
          'performers': [
            {
              'id': 42,
              'k': '明星艺人',
              'n': 36,
              'has_image': false,
              'has_avatar': false,
            },
          ],
          'studios': [
            {'id': 8, 'k': 'S1 Studio', 'n': 128, 'has_logo': false},
          ],
        };
      }
      return {};
    });
    final db = PeachDatabase(NativeDatabase.memory());
    final repo = _FakeRepo(api, db);
    addTearDown(api.close);
    addTearDown(db.close);

    final pushed = <String>[];
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const StatsPage()),
        GoRoute(
          path: '/person/:kind/:id',
          builder: (_, state) {
            pushed.add(state.uri.toString());
            return const Scaffold(body: Text('person-target'));
          },
        ),
        GoRoute(
          path: '/catalog',
          builder: (_, state) {
            pushed.add(state.uri.toString());
            return const Scaffold(body: Text('catalog-target'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(repo)],
        child: MaterialApp.router(
          theme: PeachTheme.dark,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('1,234'), findsOneWidget);
    expect(find.text('2.50 TB'), findsOneWidget);
    expect(find.text('12.5 小时'), findsOneWidget);
    expect(find.text('88'), findsOneWidget);
    expect(find.textContaining('低画质'), findsOneWidget);
    expect(tester.takeException(), isNull);

    Future<void> scrollAndTap(Finder target) async {
      await tester.scrollUntilVisible(
        target,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    // 1. 点击艺人 -> /person/performer/42
    await scrollAndTap(find.text('明星艺人'));
    expect(pushed.last, '/person/performer/42');
    router.pop();
    await tester.pumpAndSettle();

    // 2. 点击标签 -> /catalog?tag=剧情
    await scrollAndTap(find.text('剧情 · 320'));
    final tagUri = Uri.parse(pushed.last);
    expect(tagUri.path, '/catalog');
    expect(tagUri.queryParameters['tag'], '剧情');
    router.pop();
    await tester.pumpAndSettle();

    // 3. 点击厂牌 -> /catalog?scope=S1 Studio&kind=studio
    await scrollAndTap(find.text('S1 Studio'));
    final studioUri = Uri.parse(pushed.last);
    expect(studioUri.path, '/catalog');
    expect(studioUri.queryParameters['scope'], 'S1 Studio');
    expect(studioUri.queryParameters['kind'], 'studio');
    expect(tester.takeException(), isNull);
  });

  testWidgets('StatsPage 完整数据在 360dp 1.5x/2.0x 浅深色主题下无溢出', (tester) async {
    final api = _FakeApi((path, params) async {
      if (path == '/api/stats') {
        return {
          'attribution': {'videos': 98765},
          'by_loc': [
            {
              'k': 'local',
              'n': 50000,
              'bytes': 12 * 1024 * 1024 * 1024 * 1024,
              'videos': 50000,
            },
            {
              'k': 'pikpak',
              'n': 48765,
              'bytes': 8 * 1024 * 1024 * 1024 * 1024,
              'videos': 48765,
            },
          ],
          'by_quality': [
            {'k': '4K', 'n': 10000},
            {'k': '2K', 'n': 15000},
            {'k': '1080P', 'n': 60000},
            {'k': '720P', 'n': 10000},
            {'k': 'low', 'n': 3765, 'label_code': 'taste.qualityBand.low'},
          ],
          'by_length': [
            {'k': 'quick', 'n': 500},
            {'k': 'short', 'n': 12000},
            {'k': 'medium', 'n': 70000},
            {'k': 'long', 'n': 16265},
          ],
          'consumption': {'played': 3456, 'play_seconds': 864000, 'liked': 420},
          'top_tags': [
            {'k': '超长标签名称验证截断与换行效果', 'n': 999},
            {'k': '剧情', 'n': 888},
          ],
        };
      }
      if (path == '/api/tops') {
        return {
          'performers': List.generate(
            12,
            (i) => {
              'id': i + 1,
              'k': '超长名字测试艺人第${i + 1}位',
              'n': 200 - i * 10,
              'has_image': false,
              'has_avatar': false,
            },
          ),
          'studios': List.generate(
            12,
            (i) => {
              'id': i + 1,
              'k': '超长名称独立厂牌映像制作社 No.${i + 1}',
              'n': 500 - i * 20,
              'has_logo': false,
            },
          ),
        };
      }
      return {};
    });
    final db = PeachDatabase(NativeDatabase.memory());
    final repo = _FakeRepo(api, db);
    addTearDown(api.close);
    addTearDown(db.close);

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    for (final theme in [PeachTheme.light, PeachTheme.dark]) {
      for (final scale in [1.5, 2.0]) {
        await tester.pumpWidget(
          _wrapApp(
            repo: repo,
            theme: theme,
            textScale: scale,
            home: const StatsPage(),
          ),
        );
        await tester.pumpAndSettle();
        final scrollable = find.byType(Scrollable).first;
        final state = tester.state<ScrollableState>(scrollable);
        state.position.jumpTo(state.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: 'StatsPage full ${theme.brightness} scale $scale',
        );
      }
    }
  });

  testWidgets('EntityPhotosSection 仅含散图 items 时可直接打开全屏画廊', (tester) async {
    final api = _FakeApi((path, params) async {
      if (path == '/api/photos') {
        return {
          'sets': const [],
          'total': 2,
          'items': [
            {'id': 501, 'name': 'a.jpg', 'size': 2048, 'location': 'local'},
            {'id': 502, 'name': 'b.jpg', 'size': 4096, 'location': 'local'},
          ],
          'has_more': false,
        };
      }
      return {};
    });
    final db = PeachDatabase(NativeDatabase.memory());
    final repo = _FakeRepo(api, db);
    addTearDown(api.close);
    addTearDown(db.close);

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrapApp(
        repo: repo,
        textScale: 1.5,
        home: const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: EntityPhotosSection('performer', 12),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('写真 / 图集'), findsOneWidget);
    expect(find.text('2 张'), findsOneWidget);

    await tester.tap(find.byType(InkWell).first);
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('StatsPage 在空字段、异常字段与 360dp 1.5x/2.0x 浅深色主题下优雅降级无溢出', (
    tester,
  ) async {
    final api = _FakeApi((path, params) async {
      if (path == '/api/stats') {
        return {
          'attribution': {'videos': null},
          'by_loc': [
            'bad-row',
            {'k': '', 'n': 'oops', 'bytes': null},
          ],
          'by_quality': [
            {'k': '4K', 'n': 0},
            {'k': null, 'n': 'NaN'},
          ],
          'consumption': {'played': null, 'play_seconds': 'invalid'},
          'top_tags': [
            {'k': '', 'n': 5},
          ],
        };
      }
      if (path == '/api/tops') {
        throw const PeachFailure('tops offline', offline: true);
      }
      return {};
    });
    final db = PeachDatabase(NativeDatabase.memory());
    final repo = _FakeRepo(api, db);
    addTearDown(api.close);
    addTearDown(db.close);

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    for (final theme in [PeachTheme.light, PeachTheme.dark]) {
      for (final scale in [1.5, 2.0]) {
        await tester.pumpWidget(
          _wrapApp(
            repo: repo,
            theme: theme,
            textScale: scale,
            home: const StatsPage(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('片库统计'), findsOneWidget);
        expect(find.text('暂无分辨率分布数据'), findsOneWidget);
        expect(find.text('暂无榜单数据'), findsOneWidget);
        expect(find.text('—'), findsWidgets);
        expect(
          tester.takeException(),
          isNull,
          reason: 'StatsPage empty ${theme.brightness} scale $scale',
        );
      }
    }
  });

  testWidgets('StatsPage 从 by_medium 回退统计视频总数时仅计 video，不误计 image', (
    tester,
  ) async {
    final imageOnlyApi = _FakeApi((path, params) async {
      if (path == '/api/stats') {
        return {
          'by_medium': [
            {'k': 'image', 'n': 42, 'bytes': 10 * 1024 * 1024},
          ],
        };
      }
      return {};
    });
    final db1 = PeachDatabase(NativeDatabase.memory());
    final repo1 = _FakeRepo(imageOnlyApi, db1);
    addTearDown(imageOnlyApi.close);
    addTearDown(db1.close);

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_wrapApp(repo: repo1, home: const StatsPage()));
    await tester.pumpAndSettle();
    expect(find.text('42'), findsNothing);
    expect(find.text('图片 42'), findsOneWidget);
    expect(find.text('10.0 MB'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final mixedApi = _FakeApi((path, params) async {
      if (path == '/api/stats') {
        return {
          'by_medium': [
            {'k': 'video', 'n': 18, 'bytes': 100 * 1024 * 1024},
            {'k': 'image', 'n': 42, 'bytes': 10 * 1024 * 1024},
          ],
        };
      }
      return {};
    });
    final db2 = PeachDatabase(NativeDatabase.memory());
    final repo2 = _FakeRepo(mixedApi, db2);
    addTearDown(mixedApi.close);
    addTearDown(db2.close);

    await tester.pumpWidget(
      _wrapApp(
        repo: repo2,
        home: const StatsPage(key: ValueKey('mixed')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('18'), findsOneWidget);
    expect(find.text('60'), findsNothing);
    expect(find.text('图片 42'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('EntityPhotosSection 同时返回 sets 与 items 时保留散图入口且计数一致', (
    tester,
  ) async {
    final api = _FakeApi((path, params) async {
      if (path == '/api/photos') {
        return {
          'kind': 'performer',
          'name': '混合图集艺人',
          'entity_id': 15,
          'total': 2,
          'sample_total': 4,
          'sets': [
            {
              'id': 'code:MIX-001',
              'kind': 'code',
              'code': 'MIX-001',
              'name': '官方样张集',
              'title': 'MIX-001 官方样张集',
              'n': 4,
              'release_date': '2026-09-01',
              'site_label': 'JavDB',
              'has_cover': true,
            },
          ],
          'items': [
            {'id': 601, 'name': '01.jpg', 'size': 2048, 'location': 'local'},
            {'id': 602, 'name': '02.jpg', 'size': 4096, 'location': 'local'},
          ],
          'has_more': false,
        };
      }
      return {};
    });
    final db = PeachDatabase(NativeDatabase.memory());
    final repo = _FakeRepo(api, db);
    addTearDown(api.close);
    addTearDown(db.close);

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    for (final scale in [1.5, 2.0]) {
      await tester.pumpWidget(
        _wrapApp(
          repo: repo,
          textScale: scale,
          home: const Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: EntityPhotosSection('performer', 15),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('写真 / 图集'), findsOneWidget);
      expect(find.text('1 组 · 6 张'), findsOneWidget);
      expect(find.text('MIX-001 官方样张集'), findsOneWidget);
      expect(find.text('散图直览'), findsOneWidget);
      expect(find.text('2 张'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'mixed scale $scale');
    }

    await tester.tap(find.bySemanticsLabel('预览照片 2'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('MIX-001 官方样张集'));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoSetPage), findsOneWidget);
    expect(find.text('共 4 张'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('StatsPage 高频标签过滤内部命名空间标签（如 performer:/studio:/series:）', (
    tester,
  ) async {
    final api = _FakeApi((path, params) async {
      if (path == '/api/stats') {
        return {
          'top_tags': [
            {'k': 'performer:测试艺人', 'n': 10},
            {'k': 'STUDIO:某厂牌', 'n': 8},
            {'k': 'series:某系列', 'n': 6},
            {'k': '剧情', 'n': 12},
            {'k': '纪录片', 'n': 5},
          ],
        };
      }
      return {};
    });
    final db = PeachDatabase(NativeDatabase.memory());
    final repo = _FakeRepo(api, db);
    addTearDown(api.close);
    addTearDown(db.close);

    await tester.pumpWidget(_wrapApp(repo: repo, home: const StatsPage()));
    await tester.pumpAndSettle();

    expect(find.text('剧情 · 12'), findsOneWidget);
    expect(find.text('纪录片 · 5'), findsOneWidget);
    expect(find.textContaining('performer:'), findsNothing);
    expect(find.textContaining('STUDIO:'), findsNothing);
    expect(find.textContaining('series:'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
