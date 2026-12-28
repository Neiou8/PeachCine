import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/core/server.dart';
import 'package:peachcine/data/database.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/data/repository.dart';

void main() {
  test('PeachApi write allowlist blocks non-viewing-state endpoints', () async {
    final api = PeachApi(ServerAddress('127.0.0.1', 1), 'fixture-token');
    addTearDown(api.close);

    await expectLater(
      api.postJson('/api/batch', {'action': 'trash'}),
      throwsA(isA<PeachFailure>()),
    );
    await expectLater(
      api.postJson('/api/organize/apply', {}),
      throwsA(isA<PeachFailure>()),
    );
    await expectLater(
      api.postJson('/api/configuration/settings', {}),
      throwsA(isA<PeachFailure>()),
    );
    await expectLater(
      api.postJson('/api/feedback', {'id': 1, 'kind': 'dispose'}),
      throwsA(isA<PeachFailure>()),
    );
    await expectLater(
      api.postJson('/api/wants', {
        'action': 'reset',
        'ids': [1],
      }),
      throwsA(isA<PeachFailure>()),
    );
    await expectLater(
      api.putJson('/api/settings', {'theme': 'dark'}),
      throwsA(isA<PeachFailure>()),
    );
    // Standalone PeachApi without explicit writeGate permission must fail closed even on allowlisted paths.
    await expectLater(
      api.postJson('/api/play', {'id': 1}),
      throwsA(isA<PeachFailure>()),
    );
  });

  test('remotePositionMs parses both object and numeric payloads', () {
    expect(
      remotePositionMs({'seconds': 95.5, 'updated_at': 1700000000000}),
      95500,
    );
    expect(
      remotePositionUpdatedAt({'seconds': 95.5, 'updated_at': 1700000000000}),
      1700000000000,
    );
    expect(remotePositionMs(42), 42000);
    expect(remotePositionUpdatedAt(42), 0);
  });

  test(
    'sync defaults to OFF and disabling mid-sync blocks all writes',
    () async {
      final writes = <String>[];
      final gate = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'GET') {
          if (request.uri.path == '/api/wants') {
            await gate.future;
            request.response.write(jsonEncode({'ok': true, 'items': []}));
          } else {
            request.response.write(
              jsonEncode({'items': [], 'has_more': false}),
            );
          }
        } else {
          writes.add('${request.method} ${request.uri.path}');
          request.response.write(jsonEncode({'ok': true}));
        }
        await request.response.close();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(api, db);

      expect(await repo.isSyncEnabled(), isFalse);
      await repo.toggleSaved('want', 'OFF-001', '本地想要');
      await expectLater(repo.syncWithPeach(), throwsA(isA<PeachFailure>()));
      expect(writes, isEmpty);

      // Enable sync, start syncWithPeach, then disable before GET completes.
      await repo.setSyncEnabled(true);
      final syncing = repo.syncWithPeach();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await repo.setSyncEnabled(false);
      gate.complete();
      await expectLater(syncing, throwsA(isA<PeachFailure>()));
      expect(writes, isEmpty);
    },
  );

  test(
    'syncWithPeach merges wants, watch-later, seen, progress, and verifies server item state',
    () async {
      final posts = <({String path, Json body})>[];
      final puts = <({String path, Map<String, String> query, Json body})>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        final path = request.uri.path;
        final q = request.uri.queryParameters;
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'GET') {
          if (path == '/api/wants') {
            request.response.write(
              jsonEncode({
                'ok': true,
                'items': [
                  {'id': 101, 'code': 'REM-001', 'title': '远端想要'},
                ],
              }),
            );
          } else if (path == '/api/items' && q['state'] == 'later') {
            request.response.write(
              jsonEncode({
                'items': [
                  {
                    'id': 201,
                    'name': '远端稍后再看',
                    'code': 'LAT-201',
                    'duration': 3600,
                  },
                ],
                'has_more': false,
              }),
            );
          } else if (path == '/api/items' && q['state'] == 'seen') {
            request.response.write(
              jsonEncode({
                'items': [
                  {
                    'id': 301,
                    'name': '远端已看',
                    'code': 'SEE-301',
                    'duration': 4200,
                  },
                ],
                'has_more': false,
              }),
            );
          } else if (path == '/api/item') {
            final id = int.parse(q['id']!);
            // Asset 303 is already seen on server (e.g. beyond page 10 snapshot): must NOT double-flip!
            request.response.write(
              jsonEncode({
                'id': id,
                'name': '作品 $id',
                'feedback': id == 303 ? 'seen' : null,
                'watch_later': id == 203,
              }),
            );
          } else if (path == '/api/player/recent') {
            request.response.write(
              jsonEncode({
                'items': [
                  {
                    'kind': 'item',
                    'id': 401,
                    'name': '远端续播作品',
                    'duration': 3600,
                    'position': {
                      'seconds': 600,
                      'updated_at':
                          DateTime.now().millisecondsSinceEpoch + 10000,
                    },
                  },
                  {
                    'kind': 'item',
                    'id': 402,
                    'name': '较旧远端续播',
                    'duration': 1800,
                    'position': {'seconds': 30, 'updated_at': 1000},
                  },
                ],
              }),
            );
          } else {
            request.response.write(jsonEncode({'ok': true}));
          }
        } else {
          final raw = await utf8.decoder.bind(request).join();
          final body = raw.isEmpty
              ? <String, dynamic>{}
              : object(jsonDecode(raw));
          if (request.method == 'POST') {
            posts.add((path: path, body: body));
            request.response.write(jsonEncode({'ok': true}));
          } else if (request.method == 'PUT') {
            puts.add((path: path, query: q, body: body));
            request.response.write(
              jsonEncode({
                if (body['position'] != null) 'position': body['position'],
                'selected': null,
                'tracks': <Object>[],
              }),
            );
          } else {
            request.response.write(jsonEncode({'ok': true}));
          }
        }
        await request.response.close();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(api, db);

      // Seed local-only records while sync is OFF.
      await repo.toggleSaved('want', 'LOC-002', '本机想要');
      await repo.toggleSaved('later', '202', '本机稍后再看');
      await repo.toggleSaved('later', '203', '已在服务端第11页的稍后再看');
      await repo.setWatched(302, true, duration: 1800000);
      await repo.setWatched(303, true, duration: 1800000);
      await repo.savePosition(402, 120000, 1800000, false, syncRemote: true);
      expect(posts, isEmpty);
      expect(puts, isEmpty);

      // Enable sync and run full bidirectional merge.
      await repo.setSyncEnabled(true);
      final report = await repo.syncWithPeach();

      expect(report.readOnly, isFalse);
      expect(report.failedWrites, 0);
      expect(report.pulledWants, 1);
      expect(report.pushedWants, 1);
      expect(report.pulledLater, 1);
      expect(report.pulledWatched, 1);
      expect(report.pulledProgress, 1);

      expect(await repo.savedKeys('want'), containsAll(['REM-001', 'LOC-002']));
      expect(await repo.savedKeys('later'), containsAll(['201', '202', '203']));
      expect(await repo.isWatched(301), isTrue);
      expect(await repo.isWatched(302), isTrue);
      expect(await repo.position(401), 600000);
      // Newer local 402 (120s) must NOT be overwritten by older remote 402 (30s).
      expect(await repo.position(402), 120000);

      expect(
        posts.any((p) => p.path == '/api/wants' && p.body['code'] == 'LOC-002'),
        isTrue,
      );
      expect(
        posts.any((p) => p.path == '/api/watch-later' && p.body['id'] == 202),
        isTrue,
      );
      // 203 is already watch_later on server -> must NOT send toggle POST!
      expect(
        posts.any((p) => p.path == '/api/watch-later' && p.body['id'] == 203),
        isFalse,
      );
      expect(
        posts.any(
          (p) =>
              p.path == '/api/feedback' &&
              p.body['id'] == 302 &&
              p.body['kind'] == 'seen',
        ),
        isTrue,
      );
      // 303 is already seen on server -> must NOT send toggle POST!
      expect(
        posts.any((p) => p.path == '/api/feedback' && p.body['id'] == 303),
        isFalse,
      );
      expect(
        puts.any(
          (p) =>
              p.path == '/api/player/memory' &&
              p.query['video'] == 'item:402' &&
              object(p.body['position'])['seconds'] == 120.0,
        ),
        isTrue,
      );
    },
  );

  test(
    'offline unwatch, delete, play, and deltaMs persist in outbox and never resurrect',
    () async {
      var serverOnline = false;
      var serverSeen = true;
      var serverLater = true;
      final serverWants = <Json>[
        {'id': 55, 'code': 'DEL-001', 'title': '待删想要'},
      ];
      var playPosts = 0;
      double? uploadedDelta;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (!serverOnline) {
          request.response.statusCode = 503;
          request.response.write(jsonEncode({'error': 'offline'}));
          await request.response.close();
          return;
        }
        final path = request.uri.path;
        if (request.method == 'GET') {
          if (path == '/api/wants') {
            request.response.write(
              jsonEncode({'ok': true, 'items': serverWants}),
            );
          } else if (path == '/api/items') {
            final state = request.uri.queryParameters['state'];
            final items =
                (state == 'seen' && serverSeen) ||
                    (state == 'later' && serverLater)
                ? [
                    {'id': 10, 'name': '离线操作作品', 'duration': 3600},
                  ]
                : <Json>[];
            request.response.write(
              jsonEncode({'items': items, 'has_more': false}),
            );
          } else if (path == '/api/item') {
            request.response.write(
              jsonEncode({
                'id': 10,
                'name': '离线操作作品',
                'feedback': serverSeen ? 'seen' : null,
                'watch_later': serverLater,
                'play_count': playPosts,
                'play_seconds': uploadedDelta ?? 0.0,
                'seek_count': 0,
              }),
            );
          } else {
            request.response.write(jsonEncode({'items': [], 'ok': true}));
          }
        } else {
          final raw = await utf8.decoder.bind(request).join();
          final body = raw.isEmpty
              ? <String, dynamic>{}
              : object(jsonDecode(raw));
          if (path == '/api/feedback' && body['kind'] == 'seen') {
            serverSeen = !serverSeen;
          } else if (path == '/api/watch-later') {
            serverLater = !serverLater;
          } else if (path == '/api/wants' && body['action'] == 'remove') {
            final ids = (body['ids'] as List).cast<int>();
            serverWants.removeWhere((w) => ids.contains(w['id']));
          } else if (path == '/api/play') {
            playPosts++;
          } else if (path == '/api/activity') {
            uploadedDelta = (body['delta'] as num?)?.toDouble();
          }
          if (request.method == 'PUT' && path == '/api/player/memory') {
            request.response.write(
              jsonEncode({
                if (body['position'] != null) 'position': body['position'],
                'selected': null,
                'tracks': <Object>[],
              }),
            );
          } else {
            request.response.write(jsonEncode({'ok': true}));
          }
        }
        await request.response.close();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(api, db);

      await repo.setSyncEnabled(true);
      await repo.setWatched(10, true, duration: 3600000, syncRemote: false);
      await repo.toggleSaved('later', '10', '离线操作作品', syncRemote: false);
      await repo.toggleSaved('want', 'DEL-001', '待删想要', syncRemote: false);

      // Perform offline unwatch, removes, play, and progress with deltaMs.
      await repo.setWatched(10, false);
      await repo.removeSaved('later', '10');
      await repo.removeSaved('want', 'DEL-001');
      await repo.recordPlay(10, 60000, '离线操作作品');
      await repo.savePosition(
        10,
        90000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 30000,
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));

      // Outbox retains all 5 pending intents because server was offline (503).
      expect(await repo.pendingSyncCount(), 5);

      // Server comes online: pullSaved must NOT resurrect pending deletions!
      serverOnline = true;
      expect(await repo.pullSaved('want'), 0);
      expect(await repo.pullSaved('later'), 0);
      expect(await repo.saved('want', 'DEL-001'), isFalse);
      expect(await repo.saved('later', '10'), isFalse);

      // Full sync flushes all outbox intents and brings server in line.
      final report = await repo.syncWithPeach();
      expect(report.failedWrites, 0);
      expect(serverSeen, isFalse);
      expect(serverLater, isFalse);
      expect(serverWants, isEmpty);
      expect(playPosts, 1);
      expect(uploadedDelta, 30.0);
      expect(await repo.pendingSyncCount(), 0);
      expect(await repo.isWatched(10), isFalse);
    },
  );

  test(
    'syncWithPeach degrades cleanly on HTTP 409 read-only and reports HTTP 400 failure',
    () async {
      var writeStatus = 409;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'GET') {
          if (request.uri.path == '/api/wants') {
            request.response.write(
              jsonEncode({
                'ok': true,
                'items': [
                  {'id': 1, 'code': 'RO-001', 'title': '只读服务端想要'},
                ],
              }),
            );
          } else {
            request.response.write(
              jsonEncode({'items': [], 'has_more': false}),
            );
          }
        } else {
          request.response.statusCode = writeStatus;
          request.response.write(jsonEncode({'error': 'rejected'}));
        }
        await request.response.close();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(api, db);

      await repo.setSyncEnabled(true);
      await repo.toggleSaved('want', 'LOCAL-999', '本机想要', syncRemote: false);
      final roReport = await repo.syncWithPeach();

      expect(roReport.readOnly, isTrue);
      expect(roReport.pulledWants, 1);
      expect(roReport.pushedTotal, 0);
      expect(await db.setting('last_sync_at'), isNull);
      expect(
        await repo.savedKeys('want'),
        containsAll(['RO-001', 'LOCAL-999']),
      );

      // Now simulate HTTP 400 (e.g. clock skew on /api/player/memory): stays in outbox and reports failedWrites > 0.
      writeStatus = 400;
      await repo.savePosition(
        77,
        50000,
        600000,
        false,
        syncRemote: true,
        deltaMs: 5000,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await repo.pendingSyncCount(), greaterThanOrEqualTo(1));
      final failReport = await repo.syncWithPeach();
      expect(failReport.readOnly, isFalse);
      expect(failReport.failedWrites, greaterThanOrEqualTo(1));
      expect(await repo.pendingSyncCount(), greaterThanOrEqualTo(1));
    },
  );

  test(
    'rapid watched toggles serialize cleanly without double-flipping server',
    () async {
      var serverSeen = false;
      var feedbackPosts = 0;
      final firstPostArrived = Completer<void>();
      final releaseFirstPost = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'GET' && request.uri.path == '/api/item') {
          request.response.write(
            jsonEncode({
              'id': 7,
              'name': '测试',
              'feedback': serverSeen ? 'seen' : null,
            }),
          );
        } else if (request.method == 'POST' &&
            request.uri.path == '/api/feedback') {
          feedbackPosts++;
          if (feedbackPosts == 1) {
            firstPostArrived.complete();
            await releaseFirstPost.future;
          }
          serverSeen = !serverSeen;
          request.response.write(jsonEncode({'ok': true}));
        } else {
          request.response.write(jsonEncode({'ok': true}));
        }
        await request.response.close();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(api, db);
      await repo.setSyncEnabled(true);

      // Toggle ON -> server POST is in flight -> immediately toggle OFF before first POST completes!
      await repo.setWatched(7, true, duration: 10000);
      await firstPostArrived.future;
      await repo.setWatched(7, false);
      releaseFirstPost.complete();

      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(serverSeen, isFalse);
      expect(feedbackPosts, 2);
      expect(await repo.pendingSyncCount(), 0);
    },
  );

  test(
    'stale delayed pullSaved never resurrects concurrently removed item',
    () async {
      final pullGate = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'GET' && request.uri.path == '/api/items') {
          await pullGate.future;
          request.response.write(
            jsonEncode({
              'items': [
                {'id': 50, 'name': '刚被删除的作品', 'duration': 1800},
              ],
              'has_more': false,
            }),
          );
        } else if (request.method == 'GET' && request.uri.path == '/api/item') {
          request.response.write(
            jsonEncode({'id': 50, 'name': '刚被删除的作品', 'watch_later': true}),
          );
        } else {
          request.response.write(jsonEncode({'ok': true}));
        }
        await request.response.close();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(api, db);
      await repo.setSyncEnabled(true);
      await repo.toggleSaved('later', '50', '刚被删除的作品', syncRemote: false);

      // Start pullSaved BEFORE user removes item 50.
      final pulling = repo.pullSaved('later');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await repo.removeSaved('later', '50');
      // Wait for remove's outbox flush to complete and clear sync_outbox.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await repo.pendingSyncCount(), 0);

      // Now release stale GET response containing item 50: must NOT resurrect!
      pullGate.complete();
      expect(await pulling, 0);
      expect(await repo.saved('later', '50'), isFalse);
    },
  );

  test(
    'remove before pull still prevents stale GET from resurrecting after outbox clears',
    () async {
      final removePostGate = Completer<void>();
      final pullResponseGate = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'GET' && request.uri.path == '/api/items') {
          await pullResponseGate.future;
          request.response.write(
            jsonEncode({
              'items': [
                {'id': 51, 'name': '先删后拉的作品', 'duration': 1800},
              ],
              'has_more': false,
            }),
          );
        } else if (request.method == 'GET' && request.uri.path == '/api/item') {
          request.response.write(
            jsonEncode({'id': 51, 'name': '先删后拉的作品', 'watch_later': true}),
          );
        } else if (request.method == 'POST' &&
            request.uri.path == '/api/watch-later') {
          await removePostGate.future;
          request.response.write(jsonEncode({'ok': true}));
        } else {
          request.response.write(jsonEncode({'ok': true}));
        }
        await request.response.close();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(api, db);
      await repo.setSyncEnabled(true);
      await repo.toggleSaved('later', '51', '先删后拉的作品', syncRemote: false);

      // 1) Remove first (delete POST is paused in flight).
      await repo.removeSaved('later', '51');
      // 2) Pull starts while delete POST hasn't landed yet (so GET captures stale item 51).
      final pulling = repo.pullSaved('later');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // 3) Delete POST finishes and clears sync_outbox BEFORE stale GET returns.
      removePostGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await repo.pendingSyncCount(), 0);
      // 4) Stale GET returns: must NOT resurrect item 51!
      pullResponseGate.complete();
      expect(await pulling, 0);
      expect(await repo.saved('later', '51'), isFalse);
    },
  );

  test(
    'offline play counts >5 and in-flight progress deltas never lose or double-count',
    () async {
      var playCalls = 0;
      var failThirdPlay = true;
      var totalActivityDelta = 0.0;
      final firstActivityArrived = Completer<void>();
      final releaseFirstActivity = Completer<void>();
      var watchedNotified = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        final path = request.uri.path;
        if (request.method == 'GET') {
          if (path == '/api/item') {
            request.response.write(
              jsonEncode({
                'id': 88,
                'name': '片',
                'feedback': null,
                'play_count': playCalls,
                'play_seconds': totalActivityDelta,
                'seek_count': 0,
              }),
            );
          } else {
            request.response.write(
              jsonEncode({'items': [], 'has_more': false}),
            );
          }
        } else {
          final raw = await utf8.decoder.bind(request).join();
          final body = raw.isEmpty
              ? <String, dynamic>{}
              : object(jsonDecode(raw));
          if (path == '/api/play') {
            if (failThirdPlay && playCalls == 2) {
              failThirdPlay = false;
              request.response.statusCode = 400;
              request.response.write(jsonEncode({'error': 'rejected'}));
              await request.response.close();
              return;
            }
            playCalls++;
          } else if (path == '/api/activity') {
            if (!firstActivityArrived.isCompleted) {
              firstActivityArrived.complete();
              await releaseFirstActivity.future;
            }
            totalActivityDelta += (body['delta'] as num?)?.toDouble() ?? 0;
          }
          if (request.method == 'PUT' && path == '/api/player/memory') {
            request.response.write(
              jsonEncode({
                if (body['position'] != null) 'position': body['position'],
                'selected': null,
                'tracks': <Object>[],
              }),
            );
          } else {
            request.response.write(jsonEncode({'ok': true}));
          }
        }
        await request.response.close();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(
        api,
        db,
        onWatchedChanged: () => watchedNotified++,
      );
      await repo.setSyncEnabled(true);

      // Seed 6 offline plays directly into outbox (simulating 6 offline sessions).
      await db.customStatement(
        'INSERT OR REPLACE INTO sync_outbox VALUES (?,?,?,?)',
        [
          'play',
          '88',
          jsonEncode({'count': 6, 'ver': 1}),
          db.now,
        ],
      );
      // First sync fails on play #3 -> 2 confirmed, 4 left in outbox.
      final firstSync = await repo.syncWithPeach();
      expect(firstSync.failedWrites, 1);
      expect(playCalls, 2);
      // Second sync replays remaining 4 -> total exactly 6!
      final secondSync = await repo.syncWithPeach();
      expect(secondSync.failedWrites, 0);
      expect(playCalls, 6);

      // In-flight delta test: save 20s -> while POST /api/activity is in flight, save another 15s (finished).
      await repo.savePosition(
        88,
        20000,
        100000,
        false,
        syncRemote: true,
        deltaMs: 20000,
      );
      await firstActivityArrived.future;
      await repo.savePosition(
        88,
        98000,
        100000,
        true,
        syncRemote: true,
        deltaMs: 15000,
      );
      releaseFirstActivity.complete();
      await Future<void>.delayed(const Duration(milliseconds: 180));

      expect(totalActivityDelta, closeTo(35.0, 0.01));
      expect(watchedNotified, greaterThanOrEqualTo(1));
      expect(await repo.pendingSyncCount(), 0);
    },
  );

  test('旧版 Peach 忽略 state=seen 返回全量片库时，仅认 feedback==seen 并自愈误标而不误推服务端', () async {
    final posts = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((request) async {
      final path = request.uri.path;
      final q = request.uri.queryParameters;
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'GET') {
        if (path == '/api/wants') {
          request.response.write(jsonEncode({'ok': true, 'items': []}));
        } else if (path == '/api/items' && q['state'] == 'later') {
          // Simulate server returning unfiltered items with watch_later flag.
          request.response.write(
            jsonEncode({
              'items': [
                {'id': 1, 'name': '真稍后再看', 'watch_later': 1},
                {'id': 2, 'name': '未加稍后再看', 'watch_later': 0},
              ],
              'has_more': false,
            }),
          );
        } else if (path == '/api/items' && q['state'] == 'seen') {
          // Simulate older Peach ignoring state=seen and returning full library!
          request.response.write(
            jsonEncode({
              'items': [
                {
                  'id': 1,
                  'name': '真实已看作品',
                  'duration': 3600,
                  'feedback': 'seen',
                },
                {
                  'id': 2,
                  'name': '未看且有续播进度作品',
                  'duration': 3600,
                  'feedback': null,
                },
                {'id': 3, 'name': '未看作品', 'duration': 3600, 'feedback': ''},
              ],
              'has_more': false,
            }),
          );
        } else if (path == '/api/player/recent') {
          // Remote has a NEWER resume position (2400s) for Asset 2 than local's old 1800s (ts=100).
          request.response.write(
            jsonEncode({
              'items': [
                {
                  'kind': 'item',
                  'id': 2,
                  'name': '未看且有续播进度作品',
                  'duration': 3600,
                  'position': {'seconds': 2400, 'updated_at': 500000},
                },
              ],
            }),
          );
        } else if (path == '/api/item') {
          final id = int.parse(q['id']!);
          request.response.write(
            jsonEncode({
              'id': id,
              'name': '作品 $id',
              'feedback': id == 1 ? 'seen' : null,
              'watch_later': id == 1,
            }),
          );
        } else {
          request.response.write(jsonEncode({'ok': true}));
        }
      } else {
        posts.add('${request.method} $path?${request.uri.query}');
        final raw = await utf8.decoder.bind(request).join();
        final body = raw.isEmpty
            ? <String, dynamic>{}
            : object(jsonDecode(raw));
        if (request.method == 'PUT' && path == '/api/player/memory') {
          request.response.write(
            jsonEncode({
              if (body['position'] != null) 'position': body['position'],
              'selected': null,
              'tracks': <Object>[],
            }),
          );
        } else {
          request.response.write(jsonEncode({'ok': true}));
        }
      }
      await request.response.close();
    });

    final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
    final db = PeachDatabase(NativeDatabase.memory());
    var watchedNotified = 0;
    addTearDown(api.close);
    addTearDown(db.close);
    final repo = Repository(api, db, onWatchedChanged: () => watchedNotified++);
    addTearDown(repo.dispose);

    // Simulate device previously synced & polluted by unfiltered state=seen:
    // Asset 2 had old resume position 1800000ms (updated_at=100) but finished was wrongly flipped to 1;
    // Asset 3 was wrongly inserted with finished=1.
    await db.setSetting('last_sync_at', '1700000000000');
    await db.customStatement(
      'INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, updated_at) VALUES (2, 1800000, 3600000, 1, 100)',
    );
    await db.customStatement(
      'INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, updated_at) VALUES (3, 0, 3600000, 1, 100)',
    );
    await db.customStatement('INSERT INTO saved_works VALUES (?,?,?)', [
      'later',
      '2',
      '误标稍后再看',
    ]);

    await repo.setSyncEnabled(true);
    final report = await repo.syncWithPeach();

    expect(report.failedWrites, 0);
    // Only Asset 1 (feedback=='seen') is watched; Asset 2 & 3 self-healed to unwatched!
    expect(await repo.isWatched(1), isTrue);
    expect(await repo.isWatched(2), isFalse);
    expect(await repo.isWatched(3), isFalse);
    // Because self-heal preserved Asset 2's old updated_at=100, fresher remote 2400s wins
    // and old 1800s is NOT pushed back to /api/player/memory for item:2!
    expect(await repo.position(2), 2400000);
    expect(
      posts.where(
        (p) => p.contains('/api/player/memory') && p.contains('item%3A2'),
      ),
      isEmpty,
    );
    // Watch-later only keeps Asset 1 (watch_later==1); Asset 2 self-healed!
    expect(await repo.savedKeys('later'), {'1'});
    // Must NOT push bogus POST /api/feedback or POST /api/watch-later back to NAS!
    expect(posts.where((p) => p.contains('/api/feedback')), isEmpty);
    expect(posts.where((p) => p.contains('/api/watch-later')), isEmpty);
    expect(watchedNotified, greaterThanOrEqualTo(1));

    // Disable sync -> watch Asset 3 locally -> re-enable sync:
    // Turning sync OFF cleared last_sync_at, so Asset 3 MUST NOT be cleared and MUST push!
    await repo.setSyncEnabled(false);
    await repo.setWatched(3, true, duration: 3600000);
    await repo.setSyncEnabled(true);
    final afterReenable = await repo.syncWithPeach();
    expect(afterReenable.failedWrites, 0);
    expect(await repo.isWatched(3), isTrue);
    expect(posts.where((p) => p.contains('/api/feedback')), isNotEmpty);
  });

  test('旧版未过滤分页超过 10 页截断时，跳过无 outbox 依据的批量补推', () async {
    final posts = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((request) async {
      final path = request.uri.path;
      final q = request.uri.queryParameters;
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'GET') {
        if (path == '/api/items' && q['state'] == 'seen') {
          final offset = int.tryParse(q['offset'] ?? '0') ?? 0;
          request.response.write(
            jsonEncode({
              'items': [
                {'id': offset + 1, 'name': '未看条目', 'feedback': null},
              ],
              'has_more': true,
            }),
          );
        } else {
          request.response.write(jsonEncode({'items': [], 'has_more': false}));
        }
      } else {
        posts.add('${request.method} $path?${request.uri.query}');
        final raw = await utf8.decoder.bind(request).join();
        final body = raw.isEmpty
            ? <String, dynamic>{}
            : object(jsonDecode(raw));
        if (request.method == 'PUT' && path == '/api/player/memory') {
          request.response.write(
            jsonEncode({
              if (body['position'] != null) 'position': body['position'],
              'selected': null,
              'tracks': <Object>[],
            }),
          );
        } else {
          request.response.write(jsonEncode({'ok': true}));
        }
      }
      await request.response.close();
    });

    final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
    final db = PeachDatabase(NativeDatabase.memory());
    addTearDown(api.close);
    addTearDown(db.close);
    final repo = Repository(api, db);
    addTearDown(repo.dispose);

    // Seed an asset beyond page 10 (>2000) with finished=1 and no outbox.
    await db.setSetting('last_sync_at', '1700000000000');
    await db.customStatement(
      'INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, updated_at) VALUES (9999, 0, 3600000, 1, 100)',
    );

    await repo.setSyncEnabled(true);
    final report = await repo.syncWithPeach();
    expect(report.failedWrites, 0);
    expect(posts.where((p) => p.contains('/api/feedback')), isEmpty);
  });

  test('记一次高潮支持本地离线累计、撤销合并、双向同步及 v5→v6 迁移与清缓存保留', () async {
    var serverO = 2;
    final feedbackKinds = <String>[];
    var offline = true;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((request) async {
      final path = request.uri.path;
      final q = request.uri.queryParameters;
      request.response.headers.contentType = ContentType.json;
      if (offline) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        request.response.write(jsonEncode({'error': 'offline'}));
        await request.response.close();
        return;
      }
      if (request.method == 'GET') {
        if (path == '/api/items' && q['state'] == 'flagged') {
          request.response.write(
            jsonEncode({
              'items': [
                {'id': 50, 'name': '远端高潮作品', 'o_count': serverO},
                {'id': 51, 'name': '其他远端高潮', 'o_count': 4},
              ],
              'has_more': false,
            }),
          );
        } else if (path == '/api/item') {
          final id = int.parse(q['id']!);
          request.response.write(
            jsonEncode({'id': id, 'name': '作品 $id', 'o_count': serverO}),
          );
        } else {
          request.response.write(jsonEncode({'items': [], 'has_more': false}));
        }
      } else if (request.method == 'POST' && path == '/api/feedback') {
        final body = object(
          jsonDecode(await utf8.decoder.bind(request).join()),
        );
        final kind = string(body['kind']);
        feedbackKinds.add(kind);
        if (kind == 'o') serverO++;
        if (kind == 'o-undo' && serverO > 0) serverO--;
        request.response.write(jsonEncode({'ok': true, 'o_count': serverO}));
      } else {
        request.response.write(jsonEncode({'ok': true}));
      }
      await request.response.close();
    });

    // Verify v5 -> v6 migration adds asset_climax cleanly.
    final db = PeachDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          for (final sql in [
            ...PeachDatabase.baseSchema,
            ...PeachDatabase.secondSchema,
            PeachDatabase.images,
            ...PeachDatabase.fourthSchema,
            ...PeachDatabase.fifthSchema,
          ]) {
            raw.execute(sql);
          }
          raw.execute('PRAGMA user_version = 5');
        },
      ),
    );
    final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
    var climaxNotified = 0;
    addTearDown(api.close);
    addTearDown(db.close);
    final repo = Repository(api, db, onClimaxChanged: () => climaxNotified++);
    addTearDown(repo.dispose);

    // Disallow 'dislike' / 'dispose' even with sync enabled; allow 'o' and 'o-undo'.
    expect(
      PeachApi.validateWrite('POST', '/api/feedback', {'kind': 'o'}),
      isNull,
    );
    expect(
      PeachApi.validateWrite('POST', '/api/feedback', {'kind': 'o-undo'}),
      isNull,
    );
    expect(
      PeachApi.validateWrite('POST', '/api/feedback', {'kind': 'dislike'}),
      isNotNull,
    );
    expect(
      PeachApi.validateWrite('POST', '/api/feedback', {'kind': 'dispose'}),
      isNotNull,
    );

    await repo.setSyncEnabled(true);
    // Offline: +1, +1, -1 -> local count 1, net outbox delta +1.
    expect(await repo.recordClimax(50, delta: 1), 1);
    expect(await repo.recordClimax(50, delta: 1), 2);
    expect(await repo.recordClimax(50, delta: -1), 1);
    expect(climaxNotified, greaterThanOrEqualTo(3));

    // clearCache must preserve personal asset_climax records!
    await db.clearCache();
    expect(await repo.climaxCount(50), 1);

    // Reconnect and sync -> replays net +1 (serverO 2 -> 3), aligns local 50 to 3, and pulls 51 (count 4).
    offline = false;
    final report = await repo.syncWithPeach();
    expect(report.failedWrites, 0);
    expect(feedbackKinds, ['o']);
    expect(await repo.climaxCount(50), 3);
    expect(await repo.climaxCount(51), 4);
    expect(await repo.pendingSyncCount(), 0);
  });

  test('高潮 +1 在途时撤销会自动补发 o-undo，响应断连重试不会双倍计数', () async {
    var serverO = 0;
    final feedbackKinds = <String>[];
    final holdFirstO = Completer<void>();
    final firstOArrived = Completer<void>();
    var dropNextFeedback = false;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((request) async {
      final path = request.uri.path;
      final q = request.uri.queryParameters;
      if (request.method == 'POST' && path == '/api/feedback') {
        final body = object(
          jsonDecode(await utf8.decoder.bind(request).join()),
        );
        final kind = string(body['kind']);
        feedbackKinds.add(kind);
        if (kind == 'o') serverO++;
        if (kind == 'o-undo' && serverO > 0) serverO--;
        if (dropNextFeedback) {
          dropNextFeedback = false;
          // Server committed increment, then dropped socket before replying!
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          socket.destroy();
          return;
        }
        if (feedbackKinds.length == 1) {
          firstOArrived.complete();
          await holdFirstO.future;
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'ok': true, 'o_count': serverO}));
        await request.response.close();
        return;
      }
      request.response.headers.contentType = ContentType.json;
      if (path == '/api/item') {
        final id = int.parse(q['id']!);
        request.response.write(
          jsonEncode({'id': id, 'name': '作品 $id', 'o_count': serverO}),
        );
      } else if (path == '/api/items' && q['state'] == 'flagged') {
        request.response.write(
          jsonEncode({
            'items': serverO > 0
                ? [
                    {'id': 60, 'name': '作品 60', 'o_count': serverO},
                  ]
                : [],
            'has_more': false,
          }),
        );
      } else {
        request.response.write(jsonEncode({'items': [], 'has_more': false}));
      }
      await request.response.close();
    });

    final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
    final db = PeachDatabase(NativeDatabase.memory());
    addTearDown(api.close);
    addTearDown(db.close);
    final repo = Repository(api, db);
    addTearDown(repo.dispose);

    await repo.setSyncEnabled(true);

    // P1 #1: Tap +1, wait until POST o is in flight, tap undo -1, then release POST o.
    expect(await repo.recordClimax(60, delta: 1), 1);
    await firstOArrived.future;
    expect(await repo.recordClimax(60, delta: -1), 0);
    holdFirstO.complete();
    await Future<void>.delayed(const Duration(milliseconds: 250));

    // Must have sent compensating o-undo so both local and server end at 0!
    expect(feedbackKinds, ['o', 'o-undo']);
    expect(serverO, 0);
    expect(await repo.climaxCount(60), 0);
    expect(await repo.pendingSyncCount(), 0);

    // P1 #2: Server commits +1 (0 -> 1) then drops connection before response.
    // User also taps +1 AGAIN before next sync -> reconciling ambiguous step MUST NOT
    // re-send the ambiguous first +1, MUST preserve the second +1, ending cleanly at 2!
    dropNextFeedback = true;
    expect(await repo.recordClimax(60, delta: 1), 1);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(serverO, 1);

    // Extra +1 tapped while first write is ambiguous.
    expect(await repo.recordClimax(60, delta: 1), 2);
    await Future<void>.delayed(const Duration(milliseconds: 250));

    // After reconciling ambiguous step (GET -> 1) + flushing remaining +1 -> server == 2, local == 2!
    final report = await repo.syncWithPeach();
    expect(report.failedWrites, 0);
    expect(serverO, 2);
    expect(await repo.climaxCount(60), 2);
    expect(await repo.pendingSyncCount(), 0);
  });

  test('远端高潮归零可同步清理，首次补传超过 20 次分批续传不丢差额', () async {
    var serverO70 = 0;
    var serverO71 = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((request) async {
      final path = request.uri.path;
      final q = request.uri.queryParameters;
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'POST' && path == '/api/feedback') {
        final body = object(
          jsonDecode(await utf8.decoder.bind(request).join()),
        );
        final id = integer(body['id']);
        final kind = string(body['kind']);
        if (id == 71 && kind == 'o') serverO71++;
        request.response.write(
          jsonEncode({'ok': true, 'o_count': id == 71 ? serverO71 : serverO70}),
        );
      } else if (path == '/api/item') {
        final id = int.parse(q['id']!);
        request.response.write(
          jsonEncode({
            'id': id,
            'name': '作品 $id',
            'o_count': id == 71 ? serverO71 : serverO70,
          }),
        );
      } else {
        request.response.write(jsonEncode({'items': [], 'has_more': false}));
      }
      await request.response.close();
    });

    final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
    final db = PeachDatabase(NativeDatabase.memory());
    addTearDown(api.close);
    addTearDown(db.close);
    final repo = Repository(api, db);
    addTearDown(repo.dispose);

    // P2 #4: Previously synced local count 1 omitted from strict empty `flagged` list -> verified zero via /api/item.
    await db.setSetting('last_sync_at', '1700000000000');
    await db.customStatement('INSERT INTO asset_climax VALUES (70, 1, 100)');
    await repo.setSyncEnabled(true);
    await repo.syncWithPeach();
    expect(await repo.climaxCount(70), 0);

    // P2 #5: Sync disabled, local records 23 -> re-enable sync -> 2 sync passes upload all 23 without losing 3!
    await repo.setSyncEnabled(false);
    await db.customStatement(
      'INSERT OR REPLACE INTO asset_climax VALUES (71, 23, 200)',
    );
    await repo.setSyncEnabled(true);
    await repo.syncWithPeach();
    expect(serverO71, 20);
    expect(await repo.pendingSyncCount(), 1);
    await repo.syncWithPeach();
    expect(serverO71, 23);
    expect(await repo.climaxCount(71), 23);
    expect(await repo.pendingSyncCount(), 0);
  });

  test(
    'loopback HTTP: commit-before-503, commit-before-invalid-JSON, {} without ack, and 200 error/ok:false stay uncertain and reconcile without double-count',
    () async {
      var serverPlays = 1;
      var serverSecs = 20.0;
      var serverSeeks = 1;
      var serverO = 2;
      var playPosts = 0;
      var activityPosts = 0;
      var feedbackPosts = 0;
      // Mode for the first POST of each endpoint:
      // '503', 'bad_json', 'empty_json', 'error_json', 'ok_false_json', or 'ok'
      var mode = '503';
      var roundResponses = 0;
      var roundFinished = Completer<void>();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        final path = request.uri.path;
        if (request.method == 'GET') {
          request.response.headers.contentType = ContentType.json;
          if (path == '/api/item') {
            request.response.write(
              jsonEncode({
                'id': 301,
                'name': '回环故障片',
                'duration': 3600,
                'play_count': serverPlays,
                'play_seconds': serverSecs,
                'seek_count': serverSeeks,
                'o_count': serverO,
              }),
            );
          } else {
            request.response.write(
              jsonEncode({'items': <Object>[], 'has_more': false}),
            );
          }
          await request.response.close();
          return;
        }
        final raw = await utf8.decoder.bind(request).join();
        final body = raw.isEmpty ? <String, dynamic>{} : object(jsonDecode(raw));
        if (request.method == 'PUT' && path == '/api/player/memory') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'position': body['position'],
              'selected': null,
              'tracks': <Object>[],
            }),
          );
          await request.response.close();
          return;
        }
        // Commit BEFORE responding with the fault!
        if (path == '/api/play') {
          playPosts++;
          serverPlays += 1;
        } else if (path == '/api/activity') {
          activityPosts++;
          serverSecs += (body['delta'] as num?)?.toDouble() ?? 0.0;
          serverSeeks += (body['seeks'] as num?)?.toInt() ?? 0;
        } else if (path == '/api/feedback') {
          feedbackPosts++;
          if (body['kind'] == 'o') serverO += 1;
        }
        request.response.headers.contentType = ContentType.json;
        if (mode == '503') {
          request.response.statusCode = 503;
          request.response.write(jsonEncode({'error': 'upstream_busy'}));
        } else if (mode == 'bad_json') {
          request.response.statusCode = 200;
          request.response.write('{"ok":');
        } else if (mode == 'empty_json') {
          request.response.statusCode = 200;
          request.response.write('{}');
        } else if (mode == 'error_json') {
          request.response.statusCode = 200;
          request.response.write(jsonEncode({'error': 'upstream_warning'}));
        } else if (mode == 'ok_false_json') {
          request.response.statusCode = 200;
          request.response.write(jsonEncode({'ok': false}));
        } else {
          request.response.statusCode = 200;
          request.response.write(
            jsonEncode({
              'ok': true,
              if (path == '/api/activity') 'play_seconds': serverSecs,
              if (path == '/api/activity') 'seek_count': serverSeeks,
              if (path == '/api/feedback') 'o_count': serverO,
            }),
          );
        }
        await request.response.close();
        if (++roundResponses == 3) roundFinished.complete();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(api, db);
      addTearDown(repo.dispose);
      await repo.setSyncEnabled(true);

      // 1) Commit precedes HTTP 503 -> must remain uncertain (ambiguous), NOT re-POST!
      mode = '503';
      await repo.recordPlay(301, 0, '回环故障片');
      await repo.savePosition(
        301,
        120000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 25000,
        seeks: 2,
      );
      await repo.recordClimax(301, delta: 1);
      await roundFinished.future.timeout(const Duration(seconds: 5));
      expect(playPosts, 1);
      expect(activityPosts, 1);
      expect(feedbackPosts, 1);
      expect(await repo.pendingSyncCount(), 3);

      // Reconcile via GET /api/item -> confirms all 3 without any second POST!
      mode = 'ok';
      final r1 = await repo.syncWithPeach();
      expect(r1.failedWrites, 0);
      expect(playPosts, 1);
      expect(activityPosts, 1);
      expect(feedbackPosts, 1);
      expect(serverPlays, 2);
      expect(serverSecs, closeTo(45.0, 0.01));
      expect(serverSeeks, 3);
      expect(serverO, 3);
      expect(await repo.pendingSyncCount(), 0);

      // 2) Commit precedes invalid application/json (Dio FormatException) -> stays uncertain, reconciles without re-POST!
      mode = 'bad_json';
      roundResponses = 0;
      roundFinished = Completer<void>();
      await repo.recordPlay(301, 0, '回环故障片');
      await repo.savePosition(
        301,
        240000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 15000,
        seeks: 1,
      );
      await repo.recordClimax(301, delta: 1);
      await roundFinished.future.timeout(const Duration(seconds: 5));
      expect(playPosts, 2);
      expect(activityPosts, 2);
      expect(feedbackPosts, 2);
      expect(await repo.pendingSyncCount(), 3);

      mode = 'ok';
      final r2 = await repo.syncWithPeach();
      expect(r2.failedWrites, 0);
      expect(playPosts, 2);
      expect(activityPosts, 2);
      expect(feedbackPosts, 2);
      expect(serverPlays, 3);
      expect(serverSecs, closeTo(60.0, 0.01));
      expect(serverSeeks, 4);
      expect(serverO, 4);
      expect(await repo.pendingSyncCount(), 0);

      // 3) Unexpected HTTP 200 JSON {} without positive ack (`ok: true`) -> must NOT confirm and must NOT blindly re-POST!
      mode = 'empty_json';
      roundResponses = 0;
      roundFinished = Completer<void>();
      await repo.recordPlay(301, 0, '回环故障片');
      await repo.savePosition(
        301,
        360000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 10000,
        seeks: 1,
      );
      await repo.recordClimax(301, delta: 1);
      await roundFinished.future.timeout(const Duration(seconds: 5));
      expect(playPosts, 3);
      expect(activityPosts, 3);
      expect(feedbackPosts, 3);
      expect(await repo.pendingSyncCount(), 3);

      mode = 'ok';
      final r3 = await repo.syncWithPeach();
      expect(r3.failedWrites, 0);
      expect(playPosts, 3);
      expect(activityPosts, 3);
      expect(feedbackPosts, 3);
      expect(serverPlays, 4);
      expect(serverSecs, closeTo(70.0, 0.01));
      expect(serverSeeks, 5);
      expect(serverO, 5);
      expect(await repo.pendingSyncCount(), 0);

      // 4) Commit precedes HTTP 200 with unrecognized error object -> stays uncertain, reconciles without re-POST!
      mode = 'error_json';
      roundResponses = 0;
      roundFinished = Completer<void>();
      await repo.recordPlay(301, 0, '回环故障片');
      await repo.savePosition(
        301,
        480000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 12000,
        seeks: 1,
      );
      await repo.recordClimax(301, delta: 1);
      await roundFinished.future.timeout(const Duration(seconds: 5));
      expect(playPosts, 4);
      expect(activityPosts, 4);
      expect(feedbackPosts, 4);
      expect(await repo.pendingSyncCount(), 3);

      mode = 'ok';
      final r4 = await repo.syncWithPeach();
      expect(r4.failedWrites, 0);
      expect(playPosts, 4);
      expect(activityPosts, 4);
      expect(feedbackPosts, 4);
      expect(serverPlays, 5);
      expect(serverSecs, closeTo(82.0, 0.01));
      expect(serverSeeks, 6);
      expect(serverO, 6);
      expect(await repo.pendingSyncCount(), 0);

      // 5) Commit precedes HTTP 200 with ok:false -> stays uncertain, reconciles without re-POST!
      mode = 'ok_false_json';
      roundResponses = 0;
      roundFinished = Completer<void>();
      await repo.recordPlay(301, 0, '回环故障片');
      await repo.savePosition(
        301,
        600000,
        3600000,
        false,
        syncRemote: true,
        deltaMs: 8000,
        seeks: 1,
      );
      await repo.recordClimax(301, delta: 1);
      await roundFinished.future.timeout(const Duration(seconds: 5));
      expect(playPosts, 5);
      expect(activityPosts, 5);
      expect(feedbackPosts, 5);
      expect(await repo.pendingSyncCount(), 3);

      mode = 'ok';
      final r5 = await repo.syncWithPeach();
      expect(r5.failedWrites, 0);
      expect(playPosts, 5);
      expect(activityPosts, 5);
      expect(feedbackPosts, 5);
      expect(serverPlays, 6);
      expect(serverSecs, closeTo(90.0, 0.01));
      expect(serverSeeks, 7);
      expect(serverO, 7);
      expect(await repo.pendingSyncCount(), 0);
    },
  );

  test(
    '首次高潮补传与远端归零校验将显式 o_count:null 视为 0，缺失或畸形字段仍延迟',
    () async {
      var serverO80 = 0;
      var o80Posts = 0;
      var o81Posts = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        final path = request.uri.path;
        final q = request.uri.queryParameters;
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'POST' && path == '/api/feedback') {
          final body = object(
            jsonDecode(await utf8.decoder.bind(request).join()),
          );
          final id = integer(body['id']);
          if (id == 80 && body['kind'] == 'o') {
            o80Posts++;
            serverO80++;
          } else if (id == 81 && body['kind'] == 'o') {
            o81Posts++;
          }
          request.response.write(
            jsonEncode({'ok': true, 'o_count': id == 80 ? serverO80 : 0}),
          );
        } else if (path == '/api/item') {
          final id = int.parse(q['id']!);
          if (id == 80) {
            // Fresh Peach item with explicit null before first POST.
            request.response.write(
              jsonEncode({
                'id': 80,
                'name': '显式 null 补传片',
                'o_count': serverO80 == 0 ? null : serverO80,
              }),
            );
          } else if (id == 81) {
            // Missing o_count key -> must remain deferred!
            request.response.write(jsonEncode({'id': 81, 'name': '缺失字段片'}));
          } else if (id == 82) {
            // Explicit null for zero-verification -> clears stale local count to 0.
            request.response.write(
              jsonEncode({'id': 82, 'name': '显式 null 归零片', 'o_count': null}),
            );
          } else {
            // Malformed o_count for zero-verification -> must remain deferred!
            request.response.write(
              jsonEncode({'id': 83, 'name': '畸形字段片', 'o_count': 'bad'}),
            );
          }
        } else {
          request.response.write(
            jsonEncode({'items': <Object>[], 'has_more': false}),
          );
        }
        await request.response.close();
      });

      final api = PeachApi(ServerAddress('127.0.0.1', server.port), 'token');
      final db = PeachDatabase(NativeDatabase.memory());
      addTearDown(api.close);
      addTearDown(db.close);
      final repo = Repository(api, db);
      addTearDown(repo.dispose);

      // 1) Record local o with sync OFF, then enable sync against explicit null & missing key.
      expect(await repo.recordClimax(80, delta: 1), 1);
      expect(await repo.recordClimax(80, delta: 1), 2);
      expect(await repo.recordClimax(81, delta: 1), 1);
      await repo.setSyncEnabled(true);
      final r1 = await repo.syncWithPeach();
      expect(o80Posts, 2);
      expect(serverO80, 2);
      expect(await repo.climaxCount(80), 2);
      // Missing o_count must stay deferred (no POST, counted as failedWrite).
      expect(o81Posts, 0);
      expect(await repo.climaxCount(81), 1);
      expect(r1.failedWrites, 1);

      // 2) Previously synced local counts omitted from empty flagged list:
      // explicit null (82) verifies to 0; malformed 'bad' (83) stays deferred!
      await db.setSetting('last_sync_at', '1700000000000');
      await db.customStatement(
        'INSERT OR REPLACE INTO asset_climax VALUES (82, 2, 100)',
      );
      await db.customStatement(
        'INSERT OR REPLACE INTO asset_climax VALUES (83, 2, 100)',
      );
      await repo.syncWithPeach();
      expect(await repo.climaxCount(82), 0);
      expect(await repo.climaxCount(83), 2);
    },
  );
}
