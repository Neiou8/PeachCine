import 'dart:async';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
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

  testWidgets('seeking 期间显示缓冲指示并保持暂停意图，缓冲结束后自动消失', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _ReadyPlayerApi();
    addTearDown(api.close);
    addTearDown(db.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    const player = MethodChannel('app.peachcine.android/player');
    const events = MethodChannel('app.peachcine.android/events');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call.method);
      if (call.method == 'getDecodeCapabilities') return '';
      return null;
    });
    addTearDown(() {
      for (final channel in [player, events, SystemChannels.platform_views]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });

    Future<void> emitPlayerEvent(Map<String, Object?> payload) async {
      await messenger.handlePlatformMessage(
        'app.peachcine.android/events',
        const StandardMethodCodec().encodeSuccessEnvelope(payload),
        (_) {},
      );
      await tester.pump();
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp(
          theme: PeachTheme.dark,
          home: const PlayerPage(
            id: 1,
            title: '测试 4K',
            follow: false,
            initial: 0,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await emitPlayerEvent({
      'position': 4680000,
      'duration': 7000000,
      'playing': false,
      'playWhenReady': true,
      'buffering': true,
      'seeking': true,
      'seekLoading': false,
      'ended': false,
      'pip': false,
    });

    // 短 seek 在 150ms 延迟窗口内不闪烁加载胶囊，同时保持暂停意图
    expect(find.text('缓冲中…'), findsNothing);
    expect(find.byTooltip('暂停'), findsOneWidget);

    await emitPlayerEvent({
      'position': 4680000,
      'duration': 7000000,
      'playing': false,
      'playWhenReady': true,
      'buffering': true,
      'seeking': true,
      'seekLoading': true,
      'ended': false,
      'pip': false,
    });

    expect(find.text('缓冲中…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byTooltip('暂停'), findsOneWidget);

    await tester.tap(find.byTooltip('暂停'));
    await tester.pump();
    expect(calls.last, 'pause');

    await emitPlayerEvent({
      'position': 4680500,
      'duration': 7000000,
      'playing': true,
      'playWhenReady': true,
      'buffering': false,
      'seeking': false,
      'seekLoading': false,
      'ended': false,
      'pip': false,
    });

    expect(find.text('缓冲中…'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // 非 seek 触发的普通重缓冲立即展示加载胶囊
    await emitPlayerEvent({
      'position': 4681000,
      'duration': 7000000,
      'playing': false,
      'playWhenReady': true,
      'buffering': true,
      'seeking': false,
      'seekLoading': false,
      'ended': false,
      'pip': false,
    });
    expect(find.text('缓冲中…'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('播完后点控栏播放键，seek 期间收到 BUFFERING+playWhenReady 仍发送 play', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _ReadyPlayerApi();
    addTearDown(api.close);
    addTearDown(db.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    const player = MethodChannel('app.peachcine.android/player');
    const events = MethodChannel('app.peachcine.android/events');
    final calls = <String>[];
    final seekGate = Completer<void>();
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call.method);
      if (call.method == 'getDecodeCapabilities') return '';
      if (call.method == 'seekTo') {
        await seekGate.future;
      }
      return null;
    });
    addTearDown(() {
      for (final channel in [player, events, SystemChannels.platform_views]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    Future<void> emitPlayerEvent(Map<String, Object?> payload) async {
      await messenger.handlePlatformMessage(
        'app.peachcine.android/events',
        const StandardMethodCodec().encodeSuccessEnvelope(payload),
        (_) {},
      );
      await tester.pump();
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp(
          theme: PeachTheme.dark,
          home: const PlayerPage(
            id: 1,
            title: '播完重播',
            follow: false,
            initial: 0,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await emitPlayerEvent({
      'position': 600000,
      'duration': 600000,
      'playing': false,
      'playWhenReady': true,
      'buffering': false,
      'seeking': false,
      'seekLoading': false,
      'ended': true,
      'pip': false,
    });
    calls.clear();

    await tester.tap(find.byTooltip('播放'));
    await tester.pump();

    await emitPlayerEvent({
      'position': 0,
      'duration': 600000,
      'playing': false,
      'playWhenReady': true,
      'buffering': true,
      'seeking': true,
      'seekLoading': false,
      'ended': false,
      'pip': false,
    });

    seekGate.complete();
    await tester.pump();
    await tester.pump();

    expect(calls, containsAllInOrder(['seekTo', 'play']));
    expect(calls.contains('pause'), isFalse);
  });

  testWidgets('起播前点击相关推荐停留详情页时不自动发声，返回后恢复播放', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _ReadyPlayerApi(
      related: const [
        {'id': 2, 'name': '起播前推荐', 'duration': 3600},
      ],
    );
    addTearDown(api.close);
    addTearDown(db.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    const player = MethodChannel('app.peachcine.android/player');
    const events = MethodChannel('app.peachcine.android/events');
    final initGate = Completer<void>();
    final calls = <String>[];
    bool? capturedAutoPlay;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call.method);
      if (call.method == 'getDecodeCapabilities') return '';
      if (call.method == 'initializePlayer') {
        await initGate.future;
      }
      if (call.method == 'setMedia') {
        capturedAutoPlay = (call.arguments as Map)['autoPlay'] as bool?;
      }
      return null;
    });
    addTearDown(() {
      for (final channel in [player, events, SystemChannels.platform_views]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    final router = GoRouter(
      initialLocation: '/play',
      routes: [
        GoRoute(
          path: '/play',
          builder: (context, state) => const PlayerPage(
            id: 1,
            title: '起播前影片',
            follow: false,
            initial: 0,
          ),
        ),
        GoRoute(
          path: '/item/:id',
          builder: (context, state) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => context.pop(),
                child: const Text('回到播放器'),
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp.router(theme: PeachTheme.dark, routerConfig: router),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('起播前推荐'), findsOneWidget);

    await tester.tap(find.text('起播前推荐'));
    await tester.pumpAndSettle();
    expect(find.text('回到播放器'), findsOneWidget);

    initGate.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    await tester.pump();

    expect(capturedAutoPlay, isFalse);
    expect(calls.contains('play'), isFalse);

    calls.clear();
    await tester.tap(find.text('回到播放器'));
    await tester.pumpAndSettle();
    expect(calls, contains('play'));
  });

  testWidgets('setMedia 在途时点击相关推荐，等待完成并暂停后再进入详情页，返回后恢复播放', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _ReadyPlayerApi(
      related: const [
        {'id': 2, 'name': '在途推荐', 'duration': 3600},
      ],
    );
    addTearDown(api.close);
    addTearDown(db.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    const player = MethodChannel('app.peachcine.android/player');
    const events = MethodChannel('app.peachcine.android/events');
    final setMediaGate = Completer<void>();
    final pauseGate = Completer<void>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call.method);
      if (call.method == 'getDecodeCapabilities') return '';
      if (call.method == 'setMedia') {
        await setMediaGate.future;
      }
      if (call.method == 'pause') {
        await pauseGate.future;
      }
      return null;
    });
    addTearDown(() {
      for (final channel in [player, events, SystemChannels.platform_views]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    final router = GoRouter(
      initialLocation: '/play',
      routes: [
        GoRoute(
          path: '/play',
          builder: (context, state) =>
              const PlayerPage(id: 1, title: '在途影片', follow: false, initial: 0),
        ),
        GoRoute(
          path: '/item/:id',
          builder: (context, state) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => context.pop(),
                child: const Text('返回在途播放'),
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp.router(theme: PeachTheme.dark, routerConfig: router),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    await tester.pump();
    expect(calls, contains('setMedia'));
    expect(find.text('在途推荐'), findsOneWidget);

    await tester.tap(find.text('在途推荐'));
    await tester.pump();
    // setMedia 尚未返回前不提前打开详情页
    expect(find.text('返回在途播放'), findsNothing);

    setMediaGate.complete();
    await tester.pump();
    await tester.pump();
    // pause 尚未完成前同样不打开详情页
    expect(calls, containsAllInOrder(['setMedia', 'pause']));
    expect(find.text('返回在途播放'), findsNothing);

    pauseGate.complete();
    await tester.pumpAndSettle();
    expect(find.text('返回在途播放'), findsOneWidget);

    calls.clear();
    await tester.tap(find.text('返回在途播放'));
    await tester.pumpAndSettle();
    expect(calls, contains('play'));
  });

  testWidgets('setMedia 已返回但首个状态事件尚未到达时点击相关推荐，仍暂停并在返回后恢复播放', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _ReadyPlayerApi(
      related: const [
        {'id': 2, 'name': '无首事件推荐', 'duration': 3600},
      ],
    );
    addTearDown(api.close);
    addTearDown(db.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    const player = MethodChannel('app.peachcine.android/player');
    const events = MethodChannel('app.peachcine.android/events');
    final calls = <String>[];
    var failPauseOnce = true;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call.method);
      if (call.method == 'getDecodeCapabilities') return '';
      if (call.method == 'pause' && failPauseOnce) {
        failPauseOnce = false;
        throw PlatformException(code: 'player', message: 'pause failed');
      }
      return null;
    });
    addTearDown(() {
      for (final channel in [player, events, SystemChannels.platform_views]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    final router = GoRouter(
      initialLocation: '/play',
      routes: [
        GoRoute(
          path: '/play',
          builder: (context, state) => const PlayerPage(
            id: 1,
            title: '延迟事件影片',
            follow: false,
            initial: 0,
          ),
        ),
        GoRoute(
          path: '/item/:id',
          builder: (context, state) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => context.pop(),
                child: const Text('返回延迟事件播放'),
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp.router(theme: PeachTheme.dark, routerConfig: router),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(calls, contains('setMedia'));
    expect(find.text('无首事件推荐'), findsOneWidget);

    // pause 抛 PlatformException 时不进入详情页且保留播放意图
    calls.clear();
    await tester.tap(find.text('无首事件推荐'));
    await tester.pumpAndSettle();
    expect(calls, contains('pause'));
    expect(find.text('返回延迟事件播放'), findsNothing);

    // 再次点击且 pause 成功后进入详情页，返回后自动续播
    calls.clear();
    await tester.tap(find.text('无首事件推荐'));
    await tester.pumpAndSettle();
    expect(find.text('返回延迟事件播放'), findsOneWidget);
    expect(calls, contains('pause'));

    calls.clear();
    await tester.tap(find.text('返回延迟事件播放'));
    await tester.pumpAndSettle();
    expect(calls, contains('play'));
  });

  testWidgets('点击相关推荐暂停播放，返回后仅在原本播放中自动续播', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _ReadyPlayerApi(
      related: const [
        {'id': 2, 'name': '相关测试片', 'duration': 3600},
      ],
    );
    addTearDown(api.close);
    addTearDown(db.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    const player = MethodChannel('app.peachcine.android/player');
    const events = MethodChannel('app.peachcine.android/events');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call.method);
      if (call.method == 'getDecodeCapabilities') return '';
      return null;
    });
    addTearDown(() {
      for (final channel in [player, events, SystemChannels.platform_views]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    Future<void> emitPlayerEvent(Map<String, Object?> payload) async {
      await messenger.handlePlatformMessage(
        'app.peachcine.android/events',
        const StandardMethodCodec().encodeSuccessEnvelope(payload),
        (_) {},
      );
      await tester.pump();
    }

    final router = GoRouter(
      initialLocation: '/play',
      routes: [
        GoRoute(
          path: '/play',
          builder: (context, state) =>
              const PlayerPage(id: 1, title: '当前影片', follow: false, initial: 0),
        ),
        GoRoute(
          path: '/item/:id',
          builder: (context, state) => Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('详情页 ${state.pathParameters['id']}'),
                  TextButton(
                    onPressed: () => context.pop(),
                    child: const Text('返回播放'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp.router(theme: PeachTheme.dark, routerConfig: router),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(api.paths, contains('/api/related'));
    expect(find.text('相关推荐'), findsOneWidget);
    expect(find.text('相关测试片'), findsOneWidget);

    await emitPlayerEvent({
      'position': 60000,
      'duration': 3600000,
      'playing': true,
      'playWhenReady': true,
      'buffering': false,
      'seeking': false,
      'ended': false,
      'pip': false,
    });
    calls.clear();

    await tester.ensureVisible(find.text('相关测试片'));
    await tester.tap(find.text('相关测试片'));
    await tester.pumpAndSettle();
    expect(find.text('详情页 2'), findsOneWidget);
    expect(calls, contains('pause'));

    calls.clear();
    await tester.tap(find.text('返回播放'));
    await tester.pumpAndSettle();
    expect(calls, contains('play'));

    await emitPlayerEvent({
      'position': 60000,
      'duration': 3600000,
      'playing': false,
      'playWhenReady': false,
      'buffering': false,
      'seeking': false,
      'ended': false,
      'pip': false,
    });
    calls.clear();

    await tester.ensureVisible(find.text('相关测试片'));
    await tester.tap(find.text('相关测试片'));
    await tester.pumpAndSettle();
    expect(calls.contains('pause'), isFalse);

    await tester.tap(find.text('返回播放'));
    await tester.pumpAndSettle();
    expect(calls.contains('play'), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('跳转相关推荐后若启动了新播放器，返回旧播放页不错误续播', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = PeachDatabase(NativeDatabase.memory());
    final api = _ReadyPlayerApi(
      related: const [
        {'id': 2, 'name': '新片推荐', 'duration': 3600},
      ],
    );
    addTearDown(api.close);
    addTearDown(db.close);
    final messenger = tester.binding.defaultBinaryMessenger;
    const player = MethodChannel('app.peachcine.android/player');
    const events = MethodChannel('app.peachcine.android/events');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(events, (call) async => null);
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call.method);
      if (call.method == 'getDecodeCapabilities') return '';
      return null;
    });
    addTearDown(() {
      for (final channel in [player, events, SystemChannels.platform_views]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    Future<void> emitPlayerEvent(Map<String, Object?> payload) async {
      await messenger.handlePlatformMessage(
        'app.peachcine.android/events',
        const StandardMethodCodec().encodeSuccessEnvelope(payload),
        (_) {},
      );
      await tester.pump();
    }

    final router = GoRouter(
      initialLocation: '/play/1',
      routes: [
        GoRoute(
          path: '/play/:id',
          builder: (context, state) {
            final id = int.parse(state.pathParameters['id']!);
            return PlayerPage(
              key: ValueKey('player-$id'),
              id: id,
              title: '影片 $id',
              follow: false,
              initial: 0,
            );
          },
        ),
        GoRoute(
          path: '/item/:id',
          builder: (context, state) => Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: () =>
                        context.push('/play/${state.pathParameters['id']}'),
                    child: const Text('播放新片'),
                  ),
                  TextButton(
                    onPressed: () => context.pop(),
                    child: const Text('返回旧片'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [repoProvider.overrideWithValue(Repository(api, db))],
        child: MaterialApp.router(theme: PeachTheme.dark, routerConfig: router),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    await emitPlayerEvent({
      'position': 60000,
      'duration': 3600000,
      'playing': true,
      'playWhenReady': true,
      'buffering': false,
      'seeking': false,
      'ended': false,
      'pip': false,
    });

    await tester.ensureVisible(find.text('新片推荐'));
    await tester.tap(find.text('新片推荐'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('播放新片'));
    await tester.pumpAndSettle();

    router.pop();
    await tester.pumpAndSettle();

    calls.clear();
    await tester.tap(find.text('返回旧片'));
    await tester.pumpAndSettle();
    expect(calls.contains('play'), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _ReadyPlayerApi extends PeachApi {
  _ReadyPlayerApi({this.related = const []})
    : super(ServerAddress('127.0.0.1', 1), '');
  final List<Map<String, dynamic>> related;
  final paths = <String>[];

  @override
  Future<Map<String, dynamic>> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    paths.add(path);
    if (path == '/api/stream-plan') {
      return {'src': '/stream?id=${params['id'] ?? '1'}', 'protocol': 'range'};
    }
    if (path == '/api/related') {
      return {'items': related};
    }
    if (path == '/api/item') {
      return {
        'id': int.tryParse('${params['id']}') ?? 1,
        'title': '测试',
        'o_count': 0,
      };
    }
    return {'items': []};
  }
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
