import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/features/common.dart';

void main() {
  testWidgets('refreshing a loaded pane replaces its result', (tester) async {
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LoadPane<int>(
            load: () async => ++loads,
            builder: (value, refresh) =>
                TextButton(onPressed: refresh, child: Text('Load $value')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load 1'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Load 2'), findsOneWidget);
  });
}
