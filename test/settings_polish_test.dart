import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/data/repository.dart';
import 'package:peachcine/features/browse.dart';
import 'package:peachcine/features/setup.dart';
import 'package:peachcine/theme/peach_theme.dart';

class _PolishApi extends PeachApi {
  _PolishApi() : super(ServerAddress('127.0.0.1', 1), '');

  final calls = <(String, Map<String, dynamic>)>[];

  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    calls.add((path, Map<String, dynamic>.from(params)));
    switch (path) {
      case '/api/item':
        return {
          'id': 1,
          'name': '无分辨率条目',
          'medium': 'video',
          'width': 0,
          'height': 0,
          'duration': 600,
          'has_cover': false,
          'tags': const [],
          'performers': const [],
          'entity_refs': const {'performer': []},
          'entities': const {'series': []},
          'sample_images': const [],
        };
      case '/api/editions':
      case '/api/parts':
      case '/api/related':
      case '/api/player/recent':
      case '/api/wants':
        return {'items': const []};
      case '/api/client-updates':
        return {
          'runtime': {'version': '0.58.0'},
          'release': {
            'current_version': '0.58.0',
            'latest_version': '0.59.0',
            'state': 'available',
            'installation_code': 'docker',
          },
        };
      case '/healthz':
        return {'ok': true, 'version': '0.58.0'};
      case '/api/items':
        if (params['summary_only'] == '1') {
          return {'work_total': 2, 'total': 2};
        }
        return {'items': const [], 'has_more': false};
      default:
        return {};
    }
  }
}

void main() {
  testWidgets('设置页展示关于分组、调用白名单 openUrl 并在切换开关时保留滚动位置', (tester) async {
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _PolishApi();
    final repo = Repository(api, db);
    addTearDown(repo.dispose);
    addTearDown(api.close);
    addTearDown(db.close);

    final openedUrls = <String>[];
    final copiedTexts = <String>[];
    var openResult = true;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      systemChannel,
      (call) async {
        if (call.method == 'openUrl') {
          openedUrls.add('${call.arguments}');
          return openResult;
        }
        return null;
      },
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map?;
          copiedTexts.add('${args?['text'] ?? ''}');
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        systemChannel,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dbProvider.overrideWithValue(db),
          repoProvider.overrideWithValue(repo),
        ],
        child: MaterialApp(theme: PeachTheme.dark, home: const SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Peach 服务器版本'), findsOneWidget);
    expect(find.text('有更新'), findsOneWidget);
    expect(find.textContaining('v0.58.0'), findsOneWidget);
    expect(find.textContaining('v0.59.0'), findsOneWidget);
    expect(find.text('视频解码方式'), findsNothing);

    // Scroll to bottom so About group and sync switch are visible.
    final listScrollable = find.byType(Scrollable).first;
    final scrollState = tester.state<ScrollableState>(listScrollable);
    scrollState.position.jumpTo(scrollState.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final offsetBeforeToggle = scrollState.position.pixels;
    expect(offsetBeforeToggle, greaterThan(100));

    expect(find.text('关于'), findsOneWidget);
    expect(find.text('PeachCine'), findsOneWidget);
    expect(find.text('GitHub 项目主页'), findsOneWidget);
    expect(find.text('https://github.com/Neiou8/PeachCine'), findsNothing);
    expect(find.text('帮助与反馈'), findsOneWidget);

    // Toggle sync switch while scrolled down -> scroll position must NOT reset to 0.
    await tester.ensureVisible(find.text('同步观影记录到 Peach'));
    await tester.pumpAndSettle();
    final offsetAtSync = scrollState.position.pixels;
    expect(offsetAtSync, greaterThan(100));
    await tester.tap(find.text('同步观影记录到 Peach'));
    await tester.pumpAndSettle();
    expect(scrollState.position.pixels, closeTo(offsetAtSync, 1.0));
    expect(await db.setting('peach_sync'), 'true');

    // Scroll back to bottom for About links.
    scrollState.position.jumpTo(scrollState.position.maxScrollExtent);
    await tester.pumpAndSettle();

    // Tap GitHub link -> invokes openUrl on systemChannel.
    await tester.tap(find.text('GitHub 项目主页'));
    await tester.pumpAndSettle();
    expect(openedUrls, ['https://github.com/Neiou8/PeachCine']);

    // Tap 帮助与反馈 when openUrl fails -> falls back to clipboard + SnackBar.
    openResult = false;
    await tester.tap(find.text('帮助与反馈'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(openedUrls.last, 'https://github.com/Neiou8/PeachCine/issues');
    expect(copiedTexts, ['https://github.com/Neiou8/PeachCine/issues']);
    expect(find.text('无法打开浏览器，已复制链接'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ItemPage 宽高为 0 时隐藏 0 × 0 分辨率标签', (tester) async {
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _PolishApi();
    final repo = Repository(api, db);
    addTearDown(repo.dispose);
    addTearDown(api.close);
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(repo)],
        child: MaterialApp(theme: PeachTheme.dark, home: const ItemPage(1)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('无分辨率条目'), findsOneWidget);
    expect(find.text('0 × 0'), findsNothing);
    expect(find.text('记一次高潮'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('Repository.syncQuietly 仅在开启同步时触发且并发同步合并', () async {
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _PolishApi();
    final repo = Repository(api, db);
    addTearDown(repo.dispose);
    addTearDown(api.close);
    addTearDown(db.close);

    // Sync disabled by default -> no network calls.
    expect(await repo.syncQuietly(), isFalse);
    expect(api.calls, isEmpty);

    // Enable sync -> runs bidirectional sync once when called concurrently.
    await repo.setSyncEnabled(true);
    final results = await Future.wait([repo.syncQuietly(), repo.syncQuietly()]);
    expect(results, [true, true]);
    expect(api.calls.where((c) => c.$1 == '/api/wants').length, 1);
  });

  test('Repository.syncQuietly 仅拉回续播进度时也触发 onWatchedChanged 刷新首页', () async {
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _ProgressOnlySyncApi();
    var notifyCount = 0;
    final repo = Repository(api, db, onWatchedChanged: () => notifyCount++);
    addTearDown(repo.dispose);
    addTearDown(api.close);
    addTearDown(db.close);

    await repo.setSyncEnabled(true);
    expect(await repo.syncQuietly(), isTrue);
    expect(notifyCount, 1);
    expect(await repo.position(42), 120000);
  });

  test(
    'Repository.fetchServerVersion 在 /api/client-updates 不可用时回退 /healthz',
    () async {
      final db = PeachDatabase(NativeDatabase.memory());
      final api = _HealthzOnlyApi();
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      addTearDown(api.close);
      addTearDown(db.close);

      final info = await repo.fetchServerVersion();
      expect(info.currentVersion, '0.57.2');
      expect(info.hasUpdate, isFalse);
      expect(info.readOnly, isTrue);
    },
  );
}

class _HealthzOnlyApi extends PeachApi {
  _HealthzOnlyApi() : super(ServerAddress('127.0.0.1', 1), '');

  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (path == '/api/client-updates') {
      throw const PeachFailure('服务端没有找到该资源', status: 404);
    }
    if (path == '/healthz') {
      return {'ok': true, 'version': '0.57.2', 'ledger_read_only': true};
    }
    return {};
  }
}

class _ProgressOnlySyncApi extends PeachApi {
  _ProgressOnlySyncApi() : super(ServerAddress('127.0.0.1', 1), '');

  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    if (path == '/api/player/recent') {
      return {
        'items': [
          {
            'kind': 'item',
            'id': 42,
            'name': '远端续播作品',
            'duration': 3600,
            'position': {'seconds': 120, 'updated_at': 9999999999999},
          },
        ],
      };
    }
    return {'items': const [], 'has_more': false};
  }
}
