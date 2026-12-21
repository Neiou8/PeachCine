import 'dart:io';
import 'dart:typed_data';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/platform/timeline.dart';

void main() {
  test('拼图末页按剩余帧计算行数，越界时间钳制到最后一帧', () {
    final meta = {'frames': 114, 'interval': 10};
    expect(timelineTile(meta, 8, 2000000), (
      path: '/timeline?id=8&s=1&source=peach',
      x: 3,
      y: 1,
      cols: 10,
      rows: 2,
    ));
    expect(timelineTile({}, 8, 50), isNull);
  });
  test('外部时间轴使用独立帧和实际区间，跳过空档', () {
    final meta = {
      'columns': 1,
      'rows': 1,
      'frames': 2,
      'source': 'other',
      'cues': [
        [0, 1],
        [2, 4],
      ],
    };
    expect(timelineTile(meta, 3, 1000), isNull);
    expect(
      timelineTile(meta, 3, 4000)?.path,
      '/timeline?id=3&s=1&source=other',
    );
    expect(timelineTile(meta, 3, 4001), isNull);
  });

  testWidgets('预览命中备用索引时裁切正确，空索引不请求图片', (tester) async {
    final api = PeachApi(ServerAddress('127.0.0.1', 1), '');
    final db = PeachDatabase(NativeDatabase.memory());
    addTearDown(api.close);
    addTearDown(db.close);
    final repo = _FixtureRepo(api, db);
    Future<void> show(Map<String, dynamic> meta) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: TimelinePreview(
              index: Future.value(meta),
              repo: repo,
              id: 12,
              position: 3000,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
    }

    await show({});
    expect(repo.paths, isEmpty);
    expect(find.byType(Image), findsNothing);
    await show({
      'fallback': {'frames': 4, 'columns': 2, 'rows': 2, 'interval': 1},
    });
    expect(repo.paths, ['/timeline?id=12&s=0&source=peach']);
    final tile = find.byType(Image);
    expect(tester.getSize(tile), const Size(224, 126));
    final clip = find
        .ancestor(of: tile, matching: find.byType(ClipRRect))
        .first;
    expect(
      tester.getTopLeft(tile) - tester.getTopLeft(clip),
      const Offset(-112, -63),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _FixtureRepo extends Repository {
  _FixtureRepo(super.api, super.db);
  final paths = <String>[];
  @override
  Future<Uint8List?> image(String path) async {
    paths.add(path);
    return File('icon/peachcine_icon.png').readAsBytesSync();
  }
}
