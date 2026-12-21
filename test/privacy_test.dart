import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/data/repository.dart';
import 'package:peachcine/features/common.dart';
import 'package:peachcine/main.dart';

class _OfflineApi extends PeachApi {
  _OfflineApi() : super(ServerAddress('127.0.0.1', 1), '');
  @override
  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async => {'items': <Json>[]};
}

class _Connection extends Connection {
  @override
  Future<PeachApi?> build() async {
    final api = _OfflineApi();
    ref.onDispose(api.close);
    return api;
  }
}

void main() {
  testWidgets('应用锁开启后后台返回遮挡原路由，短暂失焦不锁定', (tester) async {
    final db = PeachDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        dbProvider.overrideWithValue(db),
        connectionProvider.overrideWith(_Connection.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const PeachCine()),
    );
    await tester.pumpAndSettle();
    expect(find.text('播放历史'), findsOneWidget);
    container.read(appLockEnabledProvider.notifier).state = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('PeachCine 已锁定'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('PeachCine 已锁定'), findsOneWidget);
    expect(find.text('播放历史'), findsNothing);
    expect(find.text('播放历史', skipOffstage: false), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue);
    expect(find.text('PeachCine 已锁定'), findsOneWidget);
    container.read(appLockEnabledProvider.notifier).state = false;
    await tester.pumpAndSettle();
    expect(find.text('PeachCine 已锁定'), findsNothing);
    expect(find.text('播放历史'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
