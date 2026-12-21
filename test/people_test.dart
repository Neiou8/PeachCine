import 'dart:typed_data';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/data/repository.dart';
import 'package:peachcine/features/updates.dart';
import 'package:peachcine/theme/peach_theme.dart';

class _Index extends PeachApi {
  _Index() : super(ServerAddress('127.0.0.1', 1), '');
  final offsets = <String>[];
  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    offsets.add(params['offset'] as String);
    final start = int.parse(offsets.last);
    return {
      'items': List.generate(
        20,
        (i) => <String, dynamic>{
          'entity_id': start + i + 1,
          'k': '人物${start + i + 1}',
        },
      ),
      'has_more': start == 0,
    };
  }
}

class _Repo extends Repository {
  _Repo(super.api, super.db);
  @override
  Future<Uint8List?> image(String path) async => null;
}

void main() {
  testWidgets('人物翻页传实际偏移量，追加后保留滚动位置', (tester) async {
    final api = _Index(), db = PeachDatabase(NativeDatabase.memory());
    addTearDown(api.close);
    addTearDown(db.close);
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(_Repo(api, db))],
        child: MaterialApp(
          theme: PeachTheme.dark,
          home: const PeoplePage('performer'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scroll = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    final state = tester.state<ScrollableState>(scroll);
    state.position.jumpTo(state.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final before = state.position.pixels;
    expect(before, greaterThan(0));
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(api.offsets, ['0', '20']);
    expect(
      tester.state<ScrollableState>(scroll).position.pixels,
      closeTo(before, 1),
    );
    expect(find.text('人物20'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    final grid =
        tester.widget<SliverGrid>(find.byType(SliverGrid)).gridDelegate
            as SliverGridDelegateWithFixedCrossAxisCount;
    expect(grid.crossAxisCount, 4);
  });

  testWidgets('女优新作支持关键词搜索并展示本地想要标识', (tester) async {
    final api = _ReleaseApi(), db = PeachDatabase(NativeDatabase.memory());
    final repo = _Repo(api, db);
    await repo.toggleSaved('want', 'NEW-001', '新作一');
    addTearDown(api.close);
    addTearDown(db.close);
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(repo)],
        child: MaterialApp(
          theme: PeachTheme.dark,
          home: const UpdatesPage(follow: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('想要'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '关键词');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(api.queries, ['', '关键词']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('人物主页展示紧凑头卡、别名与作品排序切换', (tester) async {
    final api = _PersonApi(), db = PeachDatabase(NativeDatabase.memory());
    final repo = _Repo(api, db);
    await repo.setWatched(10, true, duration: 3600000);
    addTearDown(api.close);
    addTearDown(db.close);
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(repo)],
        child: MaterialApp(
          theme: PeachTheme.dark,
          home: const PersonPage('performer', 1, ''),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('测试艺人'), findsOneWidget);
    expect(find.text('别名一 · 别名二'), findsOneWidget);
    expect(find.text('2 部作品'), findsOneWidget);
    expect(find.text('已看'), findsOneWidget);

    await tester.tap(find.text('发行日期'));
    await tester.pumpAndSettle();
    expect(api.sorts, ['new', 'release']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('人物列表 360dp 四列在 1.5x 与 2.0x 大字体下无溢出', (tester) async {
    for (final scale in [1.5, 2.0]) {
      final api = _Index(), db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      await tester.binding.setSurfaceSize(const Size(360, 720));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [repoProvider.overrideWithValue(_Repo(api, db))],
          child: MaterialApp(
            theme: PeachTheme.dark,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: const PeoplePage('performer'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      expect(
        (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        4,
      );
      expect(tester.takeException(), isNull, reason: 'people scale $scale');
    }
    await tester.binding.setSurfaceSize(null);
  });
}

class _ReleaseApi extends PeachApi {
  _ReleaseApi() : super(ServerAddress('127.0.0.1', 1), '');
  final queries = <String>[];
  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (path == '/api/jav/releases') {
      queries.add(params['q'] as String? ?? '');
      return {
        'total': 1,
        'items': [
          {
            'code': 'NEW-001',
            'title': '新作一',
            'performers': '艺人A',
            'release_date': '2026-12-01',
            'studio': '厂牌',
            'has_cover': false,
          },
        ],
      };
    }
    return {};
  }
}

class _PersonApi extends PeachApi {
  _PersonApi() : super(ServerAddress('127.0.0.1', 1), '');
  final sorts = <String>[];
  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (path == '/api/entity') {
      return {
        'id': 1,
        'canonical_name': '测试艺人',
        'has_image': false,
        'asset_count': 2,
        'display_aliases': ['别名一', '别名二'],
        'tags': [
          {'k': '热门', 'n': 2},
        ],
        'related_performers': [],
      };
    }
    if (path == '/api/items') {
      sorts.add(params['sort'] as String? ?? '');
      return {
        'items': [
          {'id': 10, 'name': '代表作品一', 'code': 'PER-010', 'duration': 3600},
        ],
        'has_more': false,
      };
    }
    return {};
  }
}
