import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show ResponseType;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/data/repository.dart';

void main() {
  test('GET requests authenticate images and reject HTTP redirects', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = PeachApi(
      ServerAddress('127.0.0.1', server.port),
      'fixture-value',
    );
    addTearDown(api.close);
    addTearDown(() => server.close(force: true));
    final seen = <(String, String, bool)>[];
    server.listen((request) async {
      seen.add((
        request.method,
        request.uri.path,
        request.headers.value('X-Token') == 'fixture-value',
      ));
      final response = request.response;
      if (request.uri.path == '/api/items') {
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'items': [], 'has_more': false}));
      } else if (request.uri.path == '/cover') {
        response.add([1, 2, 3]);
      } else {
        response.statusCode = HttpStatus.found;
        response.headers.set(HttpHeaders.locationHeader, '/cover');
      }
      await response.close();
    });
    expect((await api.json('/api/items', {'count': '0'}))['has_more'], isFalse);
    expect(await api.read<List<int>>('/cover', type: ResponseType.bytes), [
      1,
      2,
      3,
    ]);
    await expectLater(api.json('/redirect'), throwsA(isA<PeachFailure>()));
    expect(seen, [
      ('GET', '/api/items', true),
      ('GET', '/cover', true),
      ('GET', '/redirect', true),
    ]);
  });

  test(
    'normalizes a private Peach address and rejects malformed endpoints',
    () {
      expect(ServerAddress.parse('192.168.0.2').display, '192.168.0.2:8900');
      final endpoint = ServerAddress.parse(' http://10.0.0.2:8090/ ');
      expect(endpoint.display, '10.0.0.2:8090');
      expect(
        endpoint.resolve('/cover?code=A%2FB').origin,
        'http://10.0.0.2:8090',
      );
      for (final value in [
        'http://8.8.8.8',
        '192.168.0.2:0',
        '192.168.0.2:65536',
        'https://10.0.0.2',
        '10.0.0.2/api',
        '10.0.0.256',
      ]) {
        expect(() => ServerAddress.parse(value), throwsFormatException);
      }
      for (final path in [
        '//other',
        'http://other/path',
        '/\\other',
        '/path#link',
      ]) {
        expect(() => endpoint.resolve(path), throwsFormatException);
      }
    },
  );

  test('decodes Peach DTOs and keeps local cover keys', () {
    final asset = Asset.fromJson({
      'id': 8,
      'catalog_title': '作品',
      'code': 'C-8',
      'cover_key': 'asset:8',
      'has_cover': true,
      'duration': 22.5,
    });
    expect(asset.title, '作品');
    expect(asset.cover(2), '/cover?code=asset%3A8&thumb=2');
    expect(milliseconds(asset.duration), 22500);
    final plan = StreamPlan({
      'src': '/stream/hls/8/index.m3u8?session=s',
      'protocol': 'hls',
    });
    expect(plan.protocol, 'hls');
    expect(
      SubtitleTrack({
        'id': 'sidecar:x',
        'label': '中文',
        'src': '/api/assets/8/subtitles/0',
        'playable': true,
      }).playable,
      isTrue,
    );
  });

  test(
    'SQLite migrations preserve progress and local collections survive cache clearing',
    () async {
      final db = PeachDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            for (final sql in PeachDatabase.baseSchema) {
              raw.execute(sql);
            }
            raw.execute('PRAGMA user_version = 1');
            raw.execute(
              'INSERT INTO playback_progress VALUES (4, 42000, 180000, 0, 1)',
            );
          },
        ),
      );
      final api = PeachApi(ServerAddress.parse('10.0.0.1'), '');
      addTearDown(db.close);
      addTearDown(api.close);
      final repo = Repository(api, db);
      expect(await repo.position(4), 42000);
      expect(await repo.toggleSaved('later', '4', '作品'), isTrue);
      await db.clearCache();
      expect(await repo.position(4), 42000);
      expect(await repo.saved('later', '4'), isTrue);
      expect(await repo.toggleSaved('later', '4', '作品'), isFalse);
      await repo.savePosition(4, 180000, 180000, true);
      expect(await repo.position(4), 0);
      expect(await repo.isWatched(4), isTrue);
      // Seeking back after reaching finished must not roll back watched state.
      await repo.savePosition(4, 104000, 120000, false);
      expect(await repo.isWatched(4), isTrue);
      // Explicit mark/unmark preserves prior resume point.
      await repo.savePosition(9, 42000, 180000, false);
      await repo.setWatched(9, true, duration: 180000);
      expect(await repo.isWatched(9), isTrue);
      expect(await repo.position(9), 0);
      await repo.setWatched(9, false);
      expect(await repo.isWatched(9), isFalse);
      expect(await repo.position(9), 42000);
      expect(repo.progressVersion, greaterThan(0));
    },
  );

  test('Repository caches images in memory and clears on demand', () async {
    var hits = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = PeachApi(
      ServerAddress('127.0.0.1', server.port),
      'fixture-value',
    );
    final db = PeachDatabase(NativeDatabase.memory());
    addTearDown(api.close);
    addTearDown(db.close);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      hits++;
      request.response.add([9, 8, 7]);
      await request.response.close();
    });
    final repo = Repository(api, db);
    expect(await repo.image('/cover?code=A&thumb=2'), [9, 8, 7]);
    expect(await repo.image('/cover?code=A&thumb=2'), [9, 8, 7]);
    expect(hits, 1);
    expect(repo.cachedImageCount, 1);
    expect(repo.cachedImageBytes, 3);
    expect(repo.cachedImage('/cover?code=A&thumb=2'), [9, 8, 7]);
    await db.customStatement('INSERT INTO item_detail_cache VALUES (1, ?, 1)', [
      '{"id":1}',
    ]);
    repo.clearImageCache();
    expect(await Repository(api, db).image('/cover?code=A&thumb=2'), [9, 8, 7]);
    expect(hits, 1);
    expect(await db.cacheBytes(), 11);
    await db.clearCache();
    expect(await db.cacheBytes(), 0);
    repo.clearImageCache();
    expect(repo.cachedImageCount, 0);
    expect(repo.cachedImageBytes, 0);
    expect(await repo.image('/cover?code=A&thumb=2'), [9, 8, 7]);
    expect(hits, 2);
  });

  test('关注视频保留原始附件索引，未授权条目不提供播放入口', () {
    final row = {
      'id': 1,
      'playable': true,
      'media_kind': 'image',
      'media_items': [
        {'index': 0, 'media_kind': 'image'},
        {'index': 3, 'media_kind': 'video', 'name': '片段'},
        {'index': -1, 'media_kind': 'video'},
      ],
    };
    expect(FollowPost(row).videos.single.index, 3);
    expect(FollowPost({...row, 'playable': false}).videos, isEmpty);
  });
  test('从 v2 升级只添加图片缓存，清理保留历史和设置', () async {
    final db = PeachDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          for (final sql in [
            ...PeachDatabase.baseSchema,
            ...PeachDatabase.secondSchema,
          ]) {
            raw.execute(sql);
          }
          raw.execute('PRAGMA user_version = 2');
          raw.execute('INSERT INTO play_history VALUES (5,1,1200)');
        },
      ),
    );
    addTearDown(db.close);
    await db.setSetting('lock', 'true');
    await db.customStatement(
      "INSERT INTO image_cache VALUES ('fixture',x'0102',1,1)",
    );
    expect(await db.cacheBytes(), 2);
    await db.clearCache();
    expect(await db.cacheBytes(), 0);
    expect(await db.setting('lock'), 'true');
    expect(
      (await db.customSelect('SELECT * FROM play_history').get()).length,
      1,
    );
  });
  test('清缓存期间返回的旧图片不会重新写入内存或 SQLite', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = PeachApi(ServerAddress('127.0.0.1', server.port), '');
    final db = PeachDatabase(NativeDatabase.memory());
    addTearDown(api.close);
    addTearDown(db.close);
    addTearDown(() => server.close(force: true));
    final repo = Repository(api, db);
    final arrival = Completer<HttpRequest>();
    server.listen(arrival.complete);
    final pending = repo.image('/cover?code=fixture');
    final request = await arrival.future.timeout(const Duration(seconds: 5));
    await repo.clearAllCaches();
    request.response.add([1, 2, 3]);
    await request.response.close();
    expect(await pending, isNull);
    expect(await db.cacheBytes(), 0);
    expect(repo.cachedImageCount, 0);
  });

  test('v3 升级保留旧标题，清缓存保留播放标题和最近50条搜索', () async {
    final db = PeachDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          for (final sql in [
            ...PeachDatabase.baseSchema,
            ...PeachDatabase.secondSchema,
            PeachDatabase.images,
          ]) {
            raw.execute(sql);
          }
          raw.execute('PRAGMA user_version=3');
          raw.execute(
            "INSERT INTO library_cache(asset_id,title,has_cover,raw_json,updated_at) VALUES (7,'旧标题',0,'{}',1)",
          );
          raw.execute("INSERT INTO play_history VALUES (7,1,1)");
        },
      ),
    );
    addTearDown(db.close);
    await db.recordPlay(8, 2000, '新标题');
    for (int i = 0; i < 55; i++) {
      await db.rememberSearch('q$i');
    }
    final api = PeachApi(ServerAddress('127.0.0.1', 1), '');
    addTearDown(api.close);
    final repo = Repository(api, db);
    final saving = repo.savePosition(8, 2111, 30000, false);
    expect(await repo.position(8), 2111);
    await saving;
    await repo.clearAllCaches();
    expect(
      (await db
              .customSelect('SELECT title FROM play_titles ORDER BY asset_id')
              .get())
          .map((r) => r.read<String>('title')),
      ['旧标题', '新标题'],
    );
    final words = await db
        .customSelect('SELECT keyword FROM search_history ORDER BY rowid')
        .get();
    expect(words.length, 50);
    expect(words.first.read<String>('keyword'), 'q5');
  });

  test('Repository remembers 404 images and exposes savedKeys', () async {
    var hits = 0;
    var statusCode = 404;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = PeachApi(
      ServerAddress('127.0.0.1', server.port),
      'fixture-value',
    );
    final db = PeachDatabase(NativeDatabase.memory());
    addTearDown(api.close);
    addTearDown(db.close);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      hits++;
      request.response.statusCode = statusCode;
      if (statusCode == 200) request.response.add([1, 2, 3]);
      await request.response.close();
    });
    final repo = Repository(api, db);
    const missing = '/cover?code=NOFRONT&thumb=2&front=1';
    expect(repo.isKnownMissingImage(missing), isFalse);
    expect(await repo.image(missing), isNull);
    expect(repo.isKnownMissingImage(missing), isTrue);
    expect(await repo.image(missing), isNull);
    expect(hits, 1);
    statusCode = 200;
    repo.clearMissingImages();
    expect(repo.isKnownMissingImage(missing), isFalse);
    expect(await repo.image(missing), [1, 2, 3]);
    expect(hits, 2);

    await repo.toggleSaved('want', 'ABC-001', '新作一');
    await repo.toggleSaved('want', 'DEF-002', '新作二');
    expect(await repo.savedKeys('want'), {'ABC-001', 'DEF-002'});
    await repo.toggleSaved('want', 'ABC-001', '新作一');
    expect(await repo.savedKeys('want'), {'DEF-002'});
  });

  test('Repository.siblings tolerates malformed fields safely', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = PeachApi(ServerAddress('127.0.0.1', server.port), '');
    final db = PeachDatabase(NativeDatabase.memory());
    addTearDown(api.close);
    addTearDown(db.close);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        '{"items":[{"id":1,"name":"A","edition_label":"标准版","duration":"3600"},{"id":"bad"},{"id":2,"name":"B","edition_label":"无码版","duration":3660}]}',
      );
      await request.response.close();
    });
    final repo = Repository(api, db);
    final list = await repo.siblings(1);
    expect(list.length, 2);
    expect(list.first.duration, 3600);
    expect(list.last.displayLabel, '无码版');
  });
}
