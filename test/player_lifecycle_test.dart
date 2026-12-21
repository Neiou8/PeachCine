import 'dart:async';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/repository.dart';
import 'package:peachcine/platform/player.dart';
import 'package:peachcine/theme/peach_theme.dart';

void main() {
  testWidgets('退出后旧的原生初始化完成，不抢占新播放器或重复释放', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = PeachDatabase(NativeDatabase.memory());
    final api = PeachApi(ServerAddress('127.0.0.1', 1), '');
    final scope = ProviderContainer(
      overrides: [repoProvider.overrideWithValue(Repository(api, db))],
    );
    addTearDown(api.close);
    addTearDown(db.close);
    addTearDown(scope.dispose);
    final messenger = tester.binding.defaultBinaryMessenger;
    const player = MethodChannel('app.peachcine.android/player');
    const events = MethodChannel('app.peachcine.android/events');
    final first = Completer<void>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call.method);
      if (call.method == 'initializePlayer' &&
          calls.where((m) => m == 'initializePlayer').length == 1) {
        await first.future;
      }
      if (call.method == 'setMedia') {
        expect(
          Uri.parse(call.arguments['url'] as String).queryParameters['id'],
          '2',
        );
      }
      return null;
    });
    addTearDown(() {
      for (final channel in [player, events, SystemChannels.platform_views]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    Future<void> show(int id) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
            theme: PeachTheme.dark,
            home: id == 0
                ? const SizedBox.shrink()
                : PlayerPage(
                    key: ValueKey(id),
                    id: id,
                    title: '测试',
                    follow: true,
                    initial: 0,
                  ),
          ),
        ),
      );
      await tester.pump();
    }

    await show(1);
    expect(calls, contains('initializePlayer'));
    await show(0);
    await show(2);
    first.complete();
    await tester.pump();
    expect(calls.where((m) => m == 'release'), hasLength(1));
    expect(calls.where((m) => m == 'setMedia'), hasLength(1));
    await show(0);
    expect(calls.where((m) => m == 'release'), hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('播放方案与最近记录并发，方案认证失败时保留重新登录入口', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _PlanApi();
    addTearDown(api.close);
    addTearDown(db.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    const player = MethodChannel('app.peachcine.android/player');
    const events = MethodChannel('app.peachcine.android/events');
    for (final channel in [player, events, SystemChannels.platform_views]) {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp(
          theme: PeachTheme.dark,
          home: const PlayerPage(id: 1, title: '测试', follow: false, initial: 0),
        ),
      ),
    );
    await tester.pump();
    expect(api.calls, containsAll(['/api/stream-plan', '/api/player/recent']));
    api.plan.completeError(const PeachFailure('认证失败', status: 401));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('重新填写 Token'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _PlanApi extends PeachApi {
  _PlanApi() : super(ServerAddress('127.0.0.1', 1), '');
  final calls = <String>[];
  final plan = Completer<Map<String, dynamic>>();
  @override
  Future<Map<String, dynamic>> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    calls.add(path);
    if (path == '/api/stream-plan') return plan.future;
    return {'items': []};
  }
}
