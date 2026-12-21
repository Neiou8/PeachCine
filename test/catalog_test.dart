import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/data/repository.dart';
import 'package:peachcine/features/browse.dart';
import 'package:peachcine/features/common.dart';
import 'package:peachcine/theme/peach_theme.dart';

class _CatalogApi extends PeachApi {
  _CatalogApi({this.failFacetsOnce = false, this.facetsGate})
    : super(ServerAddress('127.0.0.1', 1), '');

  bool failFacetsOnce;
  Completer<void>? facetsGate;
  int itemCalls = 0;
  int facetCalls = 0;

  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (path == '/api/facets') {
      facetCalls++;
      if (facetsGate != null && !facetsGate!.isCompleted) {
        await facetsGate!.future;
      }
      if (failFacetsOnce) {
        failFacetsOnce = false;
        throw const PeachFailure('网络暂不可用', offline: true);
      }
      return {
        'tags': [
          {'k': '动作', 'n': 12},
          {'k': '剧情', 'n': 1},
        ],
      };
    }
    if (path == '/api/items') {
      itemCalls++;
      return {
        'items': [
          {
            'id': 1,
            'name': '测试用的长标题作品卡片用于验证三列大字体',
            'code': 'TEST-001',
            'has_cover': true,
            'cover_frame': {
              'front': [538, 800],
              'layout': 'sleeve',
            },
            'duration': 8130,
          },
        ],
        'has_more': false,
      };
    }
    return {};
  }
}

void main() {
  testWidgets('360dp 大字体下切换紧凑布局、标签搜索清除与避免重复加载', (tester) async {
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _CatalogApi();
    addTearDown(db.close);
    addTearDown(api.close);
    await tester.binding.setSurfaceSize(const Size(360, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp(
          theme: PeachTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: Scaffold(
            resizeToAvoidBottomInset: false,
            body: const CatalogPageView(),
            bottomNavigationBar: NavigationBar(
              destinations: const [
                NavigationDestination(icon: Icon(Icons.home), label: '首页'),
                NavigationDestination(
                  icon: Icon(Icons.video_library),
                  label: '媒体库',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    int columns() =>
        (tester.widget<SliverGrid>(find.byType(SliverGrid)).gridDelegate
                as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount;
    expect(columns(), 2);
    await tester.tap(find.byTooltip('切换布局'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('横版 · 紧凑'));
    await tester.pumpAndSettle();
    expect(columns(), 3);
    expect(await db.setting('catalog_layout'), 'compact');

    await tester.tap(find.byTooltip('切换布局'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('竖版 · 海报'));
    await tester.pumpAndSettle();
    expect(columns(), 3);
    expect(await db.setting('catalog_layout'), 'poster');

    // Typing without submitting and clearing should not reload /api/items.
    final beforeClearCalls = api.itemCalls;
    await tester.enterText(find.byType(TextField).first, '草稿');
    await tester.pump();
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    expect(api.itemCalls, beforeClearCalls);

    // Tag picker search + inline clear button + selection.
    final tags = find.text('标签 · 全部');
    await tester.ensureVisible(tags);
    await tester.tap(tags);
    await tester.pumpAndSettle();
    final tagField = find.widgetWithText(TextField, '搜索标签');
    await tester.enterText(tagField, '剧情');
    await tester.pumpAndSettle();
    expect(find.text('动作'), findsNothing);
    await tester.tap(find.byTooltip('清除搜索').last);
    await tester.pumpAndSettle();
    expect(find.text('动作'), findsOneWidget);
    await tester.enterText(tagField, '剧情');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '剧情'));
    await tester.pumpAndSettle();
    expect(find.text('符合条件 · 1 条'), findsOneWidget);
    await tester.tap(find.text('清除条件'));
    await tester.pumpAndSettle();
    expect(find.text('馆藏 · 1 条'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签面板支持延迟刷新、失败重试及短屏软键盘布局', (tester) async {
    final db = PeachDatabase(NativeDatabase.memory());
    final gate = Completer<void>();
    final api = _CatalogApi(failFacetsOnce: true, facetsGate: gate);
    addTearDown(db.close);
    addTearDown(api.close);
    await tester.binding.setSurfaceSize(const Size(640, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp(
          theme: PeachTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              viewInsets: const EdgeInsets.only(bottom: 240),
              textScaler: const TextScaler.linear(1.3),
            ),
            child: child!,
          ),
          home: Scaffold(
            resizeToAvoidBottomInset: false,
            body: const CatalogPageView(),
            bottomNavigationBar: NavigationBar(
              destinations: const [
                NavigationDestination(icon: Icon(Icons.home), label: '首页'),
                NavigationDestination(
                  icon: Icon(Icons.video_library),
                  label: '媒体库',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Wide screen layout menu switches from 4 to 5 columns in compact mode.
    int columns() =>
        (tester.widget<SliverGrid>(find.byType(SliverGrid)).gridDelegate
                as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount;
    expect(columns(), 4);
    await tester.tap(find.byTooltip('切换布局'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('横版 · 紧凑'));
    await tester.pumpAndSettle();
    expect(columns(), 5);

    // Open tag sheet while facets are still loading, then fail and retry.
    final tags = find.text('标签 · 全部');
    await tester.ensureVisible(tags);
    await tester.tap(tags);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    final retry = find.text('重试');
    expect(retry, findsOneWidget);
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('动作'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未打开标签面板时 facets 立即失败无未捕获异常，打开后可重试', (tester) async {
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _CatalogApi(failFacetsOnce: true);
    addTearDown(db.close);
    addTearDown(api.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp(
          theme: PeachTheme.dark,
          home: const CatalogPageView(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final tags = find.text('标签 · 全部');
    await tester.ensureVisible(tags);
    await tester.tap(tags);
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('动作'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PeachMetaChip 在无界横向 Row 中不抛出布局异常，全屏预览越界与空列表安全', (tester) async {
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _CatalogApi();
    addTearDown(db.close);
    addTearDown(api.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp(
          theme: PeachTheme.light,
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  const SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        PeachMetaChip('128', icon: Icons.tag),
                        SizedBox(width: 8),
                        PeachMetaChip('无界容器测试', highlighted: true),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        showPeachImagePreview(context, const [], 0),
                    child: const Text('空预览'),
                  ),
                  TextButton(
                    onPressed: () => showPeachImagePreview(context, const [
                      '/sample-thumb?code=A&n=1',
                    ], 99),
                    child: const Text('越界预览'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('空预览'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('越界预览'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 1'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖版正封链接、已看标识同步与详情页联动', (tester) async {
    final withFront = Asset.fromJson({
      'id': 1,
      'code': 'ABC-123',
      'has_cover': true,
      'cover_frame': {
        'front': [538, 800],
      },
    });
    final withoutFront = Asset.fromJson({
      'id': 2,
      'code': 'XYZ-456',
      'has_cover': true,
    });
    expect(withFront.cover(2, front: true), contains('front=1'));
    expect(withoutFront.cover(2, front: true), isNot(contains('front=1')));

    final db = PeachDatabase(NativeDatabase.memory());
    final api = _DetailApi();
    final repo = Repository(api, db);
    addTearDown(db.close);
    addTearDown(api.close);

    await tester.binding.setSurfaceSize(const Size(360, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(repo)],
        child: MaterialApp(
          theme: PeachTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.0)),
            child: child!,
          ),
          home: const ItemPage(1),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('标为已看'), findsOneWidget);
    expect(find.text('测试厂牌'), findsOneWidget);
    expect(find.text('测试系列'), findsOneWidget);

    await tester.tap(find.text('标为已看'));
    await tester.pumpAndSettle();
    expect(await repo.isWatched(1), isTrue);
    expect(find.text('已看'), findsWidgets);

    final mainList = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('版本 / 分卷'),
      200,
      scrollable: mainList,
    );
    await tester.pumpAndSettle();
    expect(find.text('版本 / 分卷'), findsOneWidget);
    expect(find.textContaining('无码版'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('艺人甲'),
      200,
      scrollable: mainList,
    );
    await tester.pumpAndSettle();
    expect(find.text('艺人甲'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _DetailApi extends PeachApi {
  _DetailApi() : super(ServerAddress('127.0.0.1', 1), '');
  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (path == '/api/item') {
      return {
        'id': 1,
        'name': '详情联动测试作品',
        'code': 'ABC-123',
        'medium': 'video',
        'duration': 3600,
        'studio': '测试厂牌',
        'entities': {
          'series': ['测试系列'],
        },
        'entity_refs': {
          'performer': [
            {'id': 7, 'name': '艺人甲', 'has_image': false},
          ],
        },
        'tags': [
          {'k': '标签一'},
        ],
      };
    }
    if (path == '/api/editions') {
      return {
        'items': [
          {
            'id': 1,
            'name': '详情联动测试作品',
            'edition_label': '标准版',
            'duration': 3600,
          },
          {
            'id': 2,
            'name': '详情联动测试作品',
            'edition_label': '无码版',
            'duration': 3660,
          },
        ],
      };
    }
    return {};
  }
}
