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
          } else if (request.method == 'PUT') {
            puts.add((path: path, query: q, body: body));
          }
          request.response.write(jsonEncode({'ok': true}));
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
              jsonEncode({'id': 88, 'name': '片', 'feedback': null}),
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
              request.response.statusCode = 503;
              request.response.write(jsonEncode({'error': 'busy'}));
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
          request.response.write(jsonEncode({'ok': true}));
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
}
