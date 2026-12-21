import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:crypto/crypto.dart';

import '../core/server.dart';
import 'database.dart';
import 'models.dart';

const offlineMessage = '请确认已连接家庭 Wi-Fi 或 VPN，且地址可访问';

class PeachFailure implements Exception {
  const PeachFailure(
    this.message, {
    this.status,
    this.offline = false,
    this.uncertain = false,
  });
  final String message;
  final int? status;
  final bool offline;
  final bool uncertain;
  @override
  String toString() => message;
}

bool _isUncertainWriteDrop(DioException error) {
  if (error.type == DioExceptionType.receiveTimeout) return true;
  if (error.error is HttpException) return true;
  final msg = '${error.error ?? error.message ?? ''}'.toLowerCase();
  return msg.contains('connection closed') ||
      msg.contains('connection reset') ||
      msg.contains('broken pipe');
}

int? _nonNegativeInt(Object? value) =>
    value is int && value >= 0 ? value : null;

class PeachApi {
  PeachApi(this.server, String token)
    : _dio = Dio(
        BaseOptions(
          followRedirects: false,
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 15),
        ),
      ) {
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient()..findProxy = (_) => 'DIRECT',
    );
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          final isGet = request.method == 'GET';
          final writeViolation = isGet
              ? null
              : validateWrite(request.method, request.uri.path, request.data);
          final gateBlocked = !isGet && !writeGate();
          if (request.uri.origin != server.origin.origin ||
              writeViolation != null ||
              gateBlocked) {
            handler.reject(
              DioException(
                requestOptions: request,
                type: DioExceptionType.cancel,
              ),
            );
            return;
          }
          if (token.isNotEmpty) request.headers['X-Token'] = token;
          handler.next(request);
        },
      ),
    );
    playbackHeaders = Map.unmodifiable({'X-Token': token});
  }
  final ServerAddress server;
  final Dio _dio;
  late final Map<String, String> playbackHeaders;

  Future<T?> read<T>(
    String path, {
    Map<String, dynamic> params = const {},
    ResponseType? type,
  }) async {
    try {
      final uri = server.resolve(path);
      if (uri.path == '/api/configuration' ||
          uri.path.startsWith('/api/configuration/')) {
        throw const PeachFailure('该接口不属于 PeachCine 的访问范围');
      }
      return (await _dio.getUri<T>(
        params.isEmpty
            ? uri
            : uri.replace(queryParameters: {...uri.queryParameters, ...params}),
        options: Options(responseType: type),
      )).data;
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      throw switch (status) {
        401 => const PeachFailure('Token 无效，请在设置中重新填写', status: 401),
        404 => const PeachFailure('服务端没有找到该资源', status: 404),
        409 => const PeachFailure('Peach 当前为只读模式，已保留在本机', status: 409),
        null => const PeachFailure(offlineMessage, offline: true),
        _ => PeachFailure(
          'Peach 请求失败（HTTP $status）',
          status: status,
          offline: status >= 500,
        ),
      };
    }
  }

  static const _allowedPostPaths = {
    '/api/play',
    '/api/activity',
    '/api/watch-later',
    '/api/wants',
    '/api/feedback',
  };
  static const _allowedPutPaths = {'/api/player/memory'};

  bool Function() writeGate = () => false;

  static String? validateWrite(String method, String path, Object? data) {
    final body = data is Map ? data : null;
    if (method == 'POST') {
      if (!_allowedPostPaths.contains(path)) {
        return '该写入接口不在 PeachCine 的观影同步范围内';
      }
      if (path == '/api/feedback' &&
          body?['kind'] != 'seen' &&
          body?['kind'] != 'o' &&
          body?['kind'] != 'o-undo') {
        return '该反馈操作不在 PeachCine 的观影同步范围内';
      }
      if (path == '/api/wants' &&
          body?['action'] != 'add' &&
          body?['action'] != 'remove') {
        return '该想要操作不在 PeachCine 的观影同步范围内';
      }
      return null;
    }
    if (method == 'PUT') {
      if (!_allowedPutPaths.contains(path)) {
        return '该写入接口不在 PeachCine 的观影同步范围内';
      }
      return null;
    }
    return '不支持的写入方法';
  }

  Future<Json> postJson(String path, Json body, {CancelToken? cancelToken}) =>
      _sendJson('POST', path, body, cancelToken: cancelToken);

  Future<Json> putJson(
    String path,
    Json body, {
    Map<String, dynamic> params = const {},
    CancelToken? cancelToken,
  }) => _sendJson('PUT', path, body, params: params, cancelToken: cancelToken);

  Future<Json> _sendJson(
    String method,
    String path,
    Json body, {
    Map<String, dynamic> params = const {},
    CancelToken? cancelToken,
  }) async {
    final uri = server.resolve(path);
    final violation = validateWrite(method, uri.path, body);
    if (violation != null) {
      throw PeachFailure(violation);
    }
    if (!writeGate()) {
      throw const PeachFailure('Peach 同步已关闭');
    }
    try {
      final target = params.isEmpty
          ? uri
          : uri.replace(queryParameters: {...uri.queryParameters, ...params});
      final response = await _dio.requestUri<Object>(
        target,
        data: body,
        cancelToken: cancelToken,
        options: Options(method: method, contentType: Headers.jsonContentType),
      );
      final value = response.data;
      if (value is! Json) throw const PeachFailure('服务器响应与 Peach API 不匹配');
      if (value['error'] != null || value['ok'] == false) {
        throw const PeachFailure('Peach 未能处理此请求');
      }
      return value;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        throw const PeachFailure('Peach 同步已取消');
      }
      final status = error.response?.statusCode;
      throw switch (status) {
        401 => const PeachFailure('Token 无效，请在设置中重新填写', status: 401),
        404 => const PeachFailure('服务端没有找到该资源', status: 404),
        409 => const PeachFailure('Peach 当前为只读模式，已保留在本机', status: 409),
        null => PeachFailure(
          offlineMessage,
          offline: true,
          uncertain: _isUncertainWriteDrop(error),
        ),
        _ => PeachFailure(
          'Peach 同步失败（HTTP $status）',
          status: status,
          offline: status >= 500,
        ),
      };
    }
  }

  Future<Json> json(
    String path, [
    Map<String, dynamic> params = const {},
  ]) async {
    final value = await read<Object>(path, params: params);
    if (value is! Json) throw const PeachFailure('服务器响应与 Peach API 不匹配');
    if (value['error'] == 'not found') {
      throw const PeachFailure('服务端没有找到该资源', status: 404);
    }
    if (value['error'] != null || value['ok'] == false) {
      throw const PeachFailure('Peach 未能处理此请求');
    }
    return value;
  }

  void close() => _dio.close(force: true);
}

final dbProvider = Provider<PeachDatabase>((ref) {
  final database = PeachDatabase();
  ref.onDispose(database.close);
  return database;
});
final connectionProvider = AsyncNotifierProvider<Connection, PeachApi?>(
  Connection.new,
);
final watchedVersionProvider = StateProvider<int>((_) => 0);
final savedVersionProvider = StateProvider<int>((_) => 0);
final climaxVersionProvider = StateProvider<int>((_) => 0);

final repoProvider = Provider<Repository>((ref) {
  final repo = Repository(
    ref.watch(connectionProvider).value!,
    ref.watch(dbProvider),
    onWatchedChanged: () => ref.read(watchedVersionProvider.notifier).state++,
    onSavedChanged: () => ref.read(savedVersionProvider.notifier).state++,
    onClimaxChanged: () => ref.read(climaxVersionProvider.notifier).state++,
  );
  ref.onDispose(repo.dispose);
  return repo;
});

class Connection extends AsyncNotifier<PeachApi?> {
  static const _storage = FlutterSecureStorage();
  PeachDatabase get _db => ref.read(dbProvider);
  PeachApi? _current;

  String _key(ServerAddress address) =>
      'app.peachcine.android.token.${address.display}';

  @override
  Future<PeachApi?> build() async {
    ref.onDispose(() => _current?.close());
    final row = await _db
        .customSelect('SELECT host, port FROM server_config WHERE id=1')
        .getSingleOrNull();
    if (row == null) return null;
    final server = ServerAddress(
      row.read<String>('host'),
      row.read<int>('port'),
    );
    final token = await _storage.read(key: _key(server));
    return token == null ? null : (_current = PeachApi(server, token));
  }

  Future<bool> test(ServerAddress server, String token) async {
    final api = PeachApi(server, token);
    try {
      final data = await api.json('/api/items', {'count': '0'});
      if (data['items'] is! List || data['has_more'] is! bool) {
        throw const PeachFailure('服务器响应与 Peach 馆藏 API 不匹配');
      }
      return true;
    } on PeachFailure catch (failure) {
      if (failure.status == 401 && token.isEmpty) return false;
      rethrow;
    } finally {
      api.close();
    }
  }

  Future<void> save(ServerAddress server, String token) async {
    await test(server, token);
    final previous = _current;
    final config = await _db
        .customSelect('SELECT host,port FROM server_config WHERE id=1')
        .getSingleOrNull();
    final old = config == null
        ? previous?.server
        : ServerAddress(config.read<String>('host'), config.read<int>('port'));
    final changed = old != null && old.display != server.display;
    if (previous != null) {
      ref.read(repoProvider).clearImageCache();
    }
    await _storage.write(key: _key(server), value: token);
    await _db.transaction(() async {
      await _db.customStatement('DELETE FROM image_cache');
      if (changed) {
        await _db.clearCache();
        for (final table in [
          'playback_progress',
          'play_history',
          'play_titles',
          'saved_works',
          'search_history',
          'sync_outbox',
        ]) {
          await _db.customStatement('DELETE FROM $table');
        }
      }
      await _db.customStatement(
        "INSERT OR REPLACE INTO server_config VALUES (1,?,?,'http',?)",
        [server.host, server.port, _db.now],
      );
    });
    state = AsyncData(_current = PeachApi(server, token));
    previous?.close();
    if (changed) {
      await _storage.delete(key: _key(old));
    }
  }
}

class CatalogPage {
  CatalogPage(Json row, {this.cached = false})
    : items = objects(row['items']).map(Asset.fromJson).toList(),
      more = flag(row['has_more']);
  final List<Asset> items;
  final bool more, cached;
}

class SyncReport {
  const SyncReport({
    this.pulledWatched = 0,
    this.pushedWatched = 0,
    this.pulledLater = 0,
    this.pushedLater = 0,
    this.pulledWants = 0,
    this.pushedWants = 0,
    this.pulledProgress = 0,
    this.pushedProgress = 0,
    this.pulledClimax = 0,
    this.pushedClimax = 0,
    this.pushedPlays = 0,
    this.failedWrites = 0,
    this.readOnly = false,
  });

  final int pulledWatched,
      pushedWatched,
      pulledLater,
      pushedLater,
      pulledWants,
      pushedWants,
      pulledProgress,
      pushedProgress,
      pulledClimax,
      pushedClimax,
      pushedPlays,
      failedWrites;
  final bool readOnly;

  int get pulledTotal =>
      pulledWatched + pulledLater + pulledWants + pulledProgress + pulledClimax;
  int get pushedTotal =>
      pushedWatched +
      pushedLater +
      pushedWants +
      pushedProgress +
      pushedClimax +
      pushedPlays;
}

enum _WriteOutcome { ok, pending, readOnly, cancelled, failed, uncertain }

class Repository {
  Repository(
    this.api,
    this.db, {
    this.onWatchedChanged,
    this.onSavedChanged,
    this.onClimaxChanged,
  }) {
    api.writeGate = () => !_disposed && (_syncEnabledCache ?? false);
  }
  final PeachApi api;
  final PeachDatabase db;
  final void Function()? onWatchedChanged;
  final void Function()? onSavedChanged;
  final void Function()? onClimaxChanged;

  static const _maxCachedImages = 120;
  static const _maxMissingImages = 500;
  static const _missingImageTtl = Duration(minutes: 5);
  final LinkedHashMap<String, Uint8List> _imageCache = LinkedHashMap();
  final Map<String, Future<Uint8List?>> _pendingImages = {};
  final LinkedHashMap<String, DateTime> _missingImages = LinkedHashMap();
  int progressVersion = 0;

  bool _disposed = false;
  bool? _syncEnabledCache;
  bool _serverReadOnly = false;
  int _syncEpoch = 0;
  int _localRev = 0;
  int _outboxSeq = 0;
  CancelToken? _syncCancelToken;
  Future<SyncReport>? _activeSync;
  int _activeSyncEpoch = -1;
  final Map<String, Future<void>> _entityQueues = {};
  final Map<String, int> _entityMutatedRev = {};
  final Set<String> _inFlightClimaxKeys = {};

  void _markMutated(String domain, String entityKey) {
    _entityMutatedRev['$domain:$entityKey'] = ++_localRev;
  }

  bool _mutatedSince(String domain, String entityKey, int sinceRev) =>
      (_entityMutatedRev['$domain:$entityKey'] ?? 0) > sinceRev;

  bool get serverReadOnly => _serverReadOnly;

  void dispose() {
    _disposed = true;
    _syncEpoch++;
    _syncCancelToken?.cancel('disposed');
    _syncCancelToken = null;
  }

  Future<bool> isSyncEnabled() async {
    if (_disposed) return false;
    final cached = _syncEnabledCache;
    if (cached != null) return cached;
    final loaded = (await db.setting('peach_sync')) == 'true';
    if (_disposed) return false;
    return _syncEnabledCache ??= loaded;
  }

  Future<void> setSyncEnabled(bool enabled) async {
    _syncEnabledCache = enabled;
    _syncEpoch++;
    if (enabled) {
      _serverReadOnly = false;
    } else {
      _syncCancelToken?.cancel('sync_disabled');
      _syncCancelToken = null;
      await db.setSetting('last_sync_at', '');
    }
    await db.setSetting('peach_sync', '$enabled');
  }

  void clearImageCache() {
    _cacheEpoch++;
    _pendingImages.clear();
    _imageCache.clear();
    _missingImages.clear();
  }

  void clearMissingImages() => _missingImages.clear();

  bool isKnownMissingImage(String path) {
    final recordedAt = _missingImages[path];
    if (recordedAt == null) return false;
    if (DateTime.now().difference(recordedAt) >= _missingImageTtl) {
      _missingImages.remove(path);
      return false;
    }
    return true;
  }

  int get cachedImageCount => _imageCache.length;

  int get cachedImageBytes =>
      _imageCache.values.fold(0, (sum, data) => sum + data.lengthInBytes);

  Uint8List? cachedImage(String path) {
    final hit = _imageCache.remove(path);
    if (hit != null) _imageCache[path] = hit;
    return hit;
  }

  int _cacheEpoch = 0;
  static const diskLimit = 64 * 1024 * 1024;

  String? _diskKey(String path) {
    final uri = api.server.resolve(path);
    if (!{
      '/cover',
      '/avatar',
      '/entity-image',
      '/follow-cover',
    }.contains(uri.path)) {
      return null;
    }
    return sha256.convert(utf8.encode(uri.toString())).toString();
  }

  Future<Uint8List?> _readImage(String key) async {
    final row = await db
        .customSelect(
          'SELECT bytes,stored_at,accessed_at FROM image_cache WHERE cache_key=?',
          variables: [Variable(key)],
        )
        .getSingleOrNull();
    if (row == null) return null;
    final now = db.now;
    final cutoff = now - const Duration(days: 7).inMilliseconds;
    if (row.read<int>('stored_at') < cutoff) {
      await db.customStatement(
        'DELETE FROM image_cache WHERE cache_key=? AND stored_at<?',
        [key, cutoff],
      );
      return null;
    }
    if (now - row.read<int>('accessed_at') >
        const Duration(minutes: 15).inMilliseconds) {
      unawaited(
        db
            .customStatement(
              'UPDATE image_cache SET accessed_at=? WHERE cache_key=? AND stored_at=?',
              [now, key, row.read<int>('stored_at')],
            )
            .catchError((Object _) {}),
      );
    }
    return row.read<Uint8List>('bytes');
  }

  Future<void> _storeImage(String key, Uint8List data, int epoch) async {
    if (data.isEmpty || data.length > 2 * 1024 * 1024) return;
    await db.transaction(() async {
      if (epoch != _cacheEpoch) return;
      await db.customStatement(
        'INSERT OR REPLACE INTO image_cache VALUES (?,?,?,?)',
        [key, data, db.now, db.now],
      );
      final used = await db
          .customSelect('SELECT sum(length(bytes)) AS n FROM image_cache')
          .getSingle();
      if (used.read<int>('n') <= diskLimit) return;
      await db.customStatement('DELETE FROM image_cache WHERE stored_at<?', [
        db.now - const Duration(days: 7).inMilliseconds,
      ]);
      await db.customStatement(
        '''
        DELETE FROM image_cache WHERE rowid IN (
          SELECT rid FROM (SELECT rowid AS rid, SUM(length(bytes)) OVER
            (ORDER BY accessed_at DESC,rowid DESC) AS used FROM image_cache)
          WHERE used > ?)
      ''',
        [diskLimit * 7 ~/ 8],
      );
    });
  }

  Future<int> totalCacheBytes({int decodedImageBytes = 0}) async {
    final dbBytes = await db.cacheBytes();

    return dbBytes + cachedImageBytes + decodedImageBytes;
  }

  Future<void> clearAllCaches() async {
    clearImageCache();
    await db.clearCache();
    try {
      await db.customStatement('VACUUM');
      await db.customSelect('PRAGMA wal_checkpoint(TRUNCATE)').get();
    } on Exception {
      // Rows have already been removed. SQLite can reuse free pages even if
      // storage pressure prevents immediate compaction.
    }
  }

  Future<CatalogPage> catalog(Map<String, String> args, int offset) async {
    final params = {...args, 'limit': '30', 'count': '0', 'offset': '$offset'};
    final key = jsonEncode(params);
    final startRev = _localRev;
    try {
      final data = await api.json('/api/items', params);
      final page = CatalogPage(data);
      await db.transaction(() async {
        await db.customStatement(
          'INSERT OR REPLACE INTO catalog_pages VALUES (?,?,?)',
          [
            key,
            jsonEncode({
              'items': page.items.map((item) => item.toJson()).toList(),
              'has_more': page.more,
            }),
            db.now,
          ],
        );
        for (final item in page.items) {
          await db.customStatement(
            'INSERT OR REPLACE INTO library_cache VALUES (?,?,?,?,?,?,?,?,?,?,?,?)',
            [
              item.id,
              item.code,
              item.title,
              item.coverKey,
              item.hasCover ? 1 : 0,
              string(
                objects(
                  data['items'],
                ).firstWhere((row) => row['id'] == item.id)['cover_version'],
              ),
              milliseconds(item.duration),
              item.width,
              item.height,
              item.releaseDate,
              jsonEncode(item.toJson()),
              db.now,
            ],
          );
        }
      });
      if (await isSyncEnabled()) {
        await _mirrorCatalogSeen(objects(data['items']), startRev);
      }
      return page;
    } on PeachFailure catch (error) {
      if (!error.offline) rethrow;
      final row = await db
          .customSelect(
            'SELECT raw_json FROM catalog_pages WHERE query=?',
            variables: [Variable(key)],
          )
          .getSingleOrNull();
      if (row == null) rethrow;
      return CatalogPage(
        object(jsonDecode(row.read<String>('raw_json'))),
        cached: true,
      );
    }
  }

  Future<List<SiblingAsset>> siblings(int id) async {
    Future<List<SiblingAsset>> fetch(String path) async {
      try {
        final data = await api.json(path, {'id': '$id'});
        final list = <SiblingAsset>[];
        for (final row in objects(data['items'])) {
          if (row['id'] is! int) continue;
          try {
            list.add(SiblingAsset(row));
          } catch (_) {
            // Skip malformed rows rather than breaking detail/player flows.
          }
        }
        return list;
      } catch (_) {
        return const [];
      }
    }

    final editions = await fetch('/api/editions');
    if (editions.length > 1) return editions;
    final parts = await fetch('/api/parts');
    if (parts.length > 1) return parts;
    return const [];
  }

  Future<({AssetDetail detail, bool cached})> detail(int id) async {
    final startRev = _localRev;
    try {
      final data = await api.json('/api/item', {'id': '$id'});
      final asset = Asset.fromJson(data);
      final sanitized = <String, dynamic>{
        ...asset.toJson(),
        'entities': {
          'series': (object(data['entities'])['series'] as List? ?? [])
              .whereType<String>()
              .toList(),
        },
        'performers': (data['performers'] as List? ?? [])
            .whereType<String>()
            .toList(),
        'entity_refs': {
          'performer': objects(object(data['entity_refs'])['performer'])
              .map(
                (row) => {
                  'id': row['id'],
                  'name': string(row['name']),
                  'has_image': flag(row['has_image']),
                },
              )
              .toList(),
        },
        'tags': objects(
          data['tags'],
        ).map((row) => {'k': string(row['k'])}).toList(),
        'sample_images': objects(
          data['sample_images'],
        ).map((row) => {'n': integer(row['n'])}).toList(),
        'o_count': (integer(data['o_count']) ?? 0).clamp(0, 1 << 30),
      };
      await db.customStatement(
        'INSERT OR REPLACE INTO item_detail_cache VALUES (?,?,?)',
        [id, jsonEncode(sanitized), db.now],
      );
      if (await isSyncEnabled()) {
        await _mirrorDetailState(id, asset, data, startRev);
      } else if (data.containsKey('o_count')) {
        await _seedClimaxIfAbsent(id, integer(data['o_count']) ?? 0, startRev);
      }
      return (detail: AssetDetail(asset, sanitized), cached: false);
    } on PeachFailure catch (error) {
      if (!error.offline) rethrow;
      final row = await db
          .customSelect(
            'SELECT raw_json FROM item_detail_cache WHERE asset_id=?',
            variables: [Variable(id)],
          )
          .getSingleOrNull();
      if (row == null) rethrow;
      final data = object(jsonDecode(row.read<String>('raw_json')));
      return (detail: AssetDetail(Asset.fromJson(data), data), cached: true);
    }
  }

  Future<Uint8List?> image(String path) {
    final hit = _imageCache.remove(path);
    if (hit != null) {
      _imageCache[path] = hit;
      return Future.value(hit);
    }
    if (isKnownMissingImage(path)) {
      return Future.value(null);
    }
    final epoch = _cacheEpoch;
    return _pendingImages.putIfAbsent(path, () async {
      try {
        final key = _diskKey(path);
        Uint8List? data;
        if (key != null) {
          try {
            data = await _readImage(key);
          } on Exception {
            /* optional cache */
          }
        }
        if (data == null) {
          final List<int>? bytes;
          try {
            bytes = await api.read<List<int>>(path, type: ResponseType.bytes);
          } on PeachFailure catch (failure) {
            if (failure.status == 404 && epoch == _cacheEpoch) {
              _missingImages.remove(path);
              while (_missingImages.length >= _maxMissingImages) {
                _missingImages.remove(_missingImages.keys.first);
              }
              _missingImages[path] = DateTime.now();
              return null;
            }
            rethrow;
          }
          if (bytes == null) return null;
          data = Uint8List.fromList(bytes);
          if (key != null && epoch == _cacheEpoch) {
            try {
              await _storeImage(key, data, epoch);
            } on Exception {
              /* keep network result */
            }
          }
        }
        if (epoch != _cacheEpoch) return null;
        _imageCache.remove(path);
        _imageCache[path] = data;
        while (_imageCache.length > _maxCachedImages ||
            cachedImageBytes > 32 * 1024 * 1024) {
          _imageCache.remove(_imageCache.keys.first);
        }
        return data;
      } finally {
        if (epoch == _cacheEpoch) _pendingImages.remove(path);
      }
    });
  }

  Future<void> progressSaved = Future.value();

  Future<({int positionMs, int updatedAt, bool finished})?> localProgress(
    int id,
  ) async {
    await progressSaved;
    final row = await db
        .customSelect(
          'SELECT position_ms, updated_at, finished FROM playback_progress WHERE asset_id=?',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    if (row == null) return null;
    return (
      positionMs: row.read<int>('position_ms'),
      updatedAt: row.read<int>('updated_at'),
      finished: row.read<int>('finished') == 1,
    );
  }

  Future<int?> position(int id) async {
    final row = await localProgress(id);
    if (row == null) return null;
    return row.finished ? 0 : row.positionMs;
  }

  Future<({int positionMs, int updatedAt})?> remoteMemoryPosition(
    int id,
  ) async {
    if (!await isSyncEnabled()) return null;
    try {
      final data = await api.json('/api/player/memory', {'video': 'item:$id'});
      final pos = object(data['position']);
      if (pos.isEmpty) return null;
      final ms = milliseconds(pos['seconds']);
      final updatedAt = integer(pos['updated_at']) ?? 0;
      return (positionMs: ms, updatedAt: updatedAt);
    } catch (_) {
      return null;
    }
  }

  Future<void> recordPlay(int id, int positionMs, String title) async {
    final syncOn = await isSyncEnabled();
    final now = db.now;
    _markMutated('play', '$id');
    await db.transaction(() async {
      await db.customStatement(
        'INSERT OR IGNORE INTO play_history VALUES (?,?,?)',
        [id, now, positionMs],
      );
      if (title.trim().isNotEmpty) {
        await db.customStatement(
          'INSERT OR REPLACE INTO play_titles VALUES (?,?)',
          [id, title],
        );
      }
      if (syncOn) {
        final prev = await _readOutbox('play', '$id');
        final count = (integer(prev?.payload['count']) ?? 0) + 1;
        await _upsertOutbox('play', '$id', {'count': count}, now);
      }
    });
    if (syncOn) {
      unawaited(_flushEntity('play', '$id'));
    }
  }

  Future<void> savePosition(
    int id,
    int position,
    int duration,
    bool finished, {
    bool syncRemote = false,
    int deltaMs = 0,
  }) {
    final now = db.now;
    _markMutated('progress', '$id');
    if (finished) _markMutated('watched', '$id');
    var shouldFlushProgress = false;
    var shouldFlushWatched = false;
    final write = db.transaction(() async {
      await db.customStatement(
        '''
        INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, updated_at)
        VALUES (?,?,?,?,?)
        ON CONFLICT(asset_id) DO UPDATE SET
          position_ms = excluded.position_ms,
          duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE playback_progress.duration_ms END,
          finished = CASE WHEN excluded.finished = 1 THEN 1 ELSE playback_progress.finished END,
          updated_at = excluded.updated_at
        ''',
        [id, position, duration, finished ? 1 : 0, now],
      );
      if (syncRemote && await isSyncEnabled()) {
        final prev = await _readOutbox('progress', '$id');
        final prevDelta = integer(prev?.payload['delta_ms']) ?? 0;
        final prevFinished = flag(prev?.payload['finished']);
        await _upsertOutbox('progress', '$id', {
          'position_ms': position,
          'duration_ms': duration,
          'finished': prevFinished || finished,
          'delta_ms': prevDelta + (deltaMs > 0 ? deltaMs : 0),
        }, now);
        shouldFlushProgress = true;
        if (finished) {
          await _upsertOutbox('watched', '$id', {'watched': true}, now);
          shouldFlushWatched = true;
        }
      }
    });
    progressVersion++;
    progressSaved = write
        .then((_) {
          if (finished) onWatchedChanged?.call();
          if (shouldFlushProgress) {
            unawaited(_flushEntity('progress', '$id'));
          }
          if (shouldFlushWatched) {
            unawaited(_flushEntity('watched', '$id'));
          }
        })
        .catchError((Object _) {});
    return write;
  }

  Future<Set<int>> watchedIds() async {
    await progressSaved;
    final rows = await db
        .customSelect('SELECT asset_id FROM playback_progress WHERE finished=1')
        .get();
    return {for (final row in rows) row.read<int>('asset_id')};
  }

  Future<bool> isWatched(int id) async {
    await progressSaved;
    final row = await db
        .customSelect(
          'SELECT finished FROM playback_progress WHERE asset_id=?',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    return row != null && row.read<int>('finished') == 1;
  }

  Future<void> setWatched(
    int id,
    bool watched, {
    int duration = 0,
    bool syncRemote = true,
  }) async {
    final syncOn = syncRemote && await isSyncEnabled();
    final now = db.now;
    _markMutated('watched', '$id');
    final write = db.transaction(() async {
      await _writeWatchedStatement(id, watched, duration: duration, now: now);
      if (syncOn) {
        await _upsertOutbox('watched', '$id', {'watched': watched}, now);
      }
    });
    progressVersion++;
    progressSaved = write.catchError((Object _) {});
    await write;
    onWatchedChanged?.call();
    if (syncOn) {
      unawaited(_flushEntity('watched', '$id'));
    }
  }

  Future<void> _writeWatchedStatement(
    int id,
    bool watched, {
    int duration = 0,
    required int now,
  }) => watched
      ? db.customStatement(
          '''
          INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, updated_at)
          VALUES (?,0,?,1,?)
          ON CONFLICT(asset_id) DO UPDATE SET
            duration_ms = CASE WHEN playback_progress.duration_ms > 0 THEN playback_progress.duration_ms ELSE excluded.duration_ms END,
            finished = 1,
            updated_at = excluded.updated_at
          ''',
          [id, duration, now],
        )
      : db.customStatement(
          'UPDATE playback_progress SET finished=0, updated_at=? WHERE asset_id=?',
          [now, id],
        );

  Future<String?> subtitle(int id, SubtitleTrack track) async {
    try {
      final content = await api.read<String>(
        track.path,
        type: ResponseType.plain,
      );
      if (content == null || !content.trimLeft().startsWith('WEBVTT')) {
        throw const PeachFailure('字幕格式无效');
      }
      await db.customStatement(
        'INSERT OR REPLACE INTO subtitle_cache VALUES (?,?,?,?,?)',
        [id, track.id, track.name, content, db.now],
      );
      return content;
    } on PeachFailure catch (error) {
      if (!error.offline) rethrow;
      final cached = await cachedSubtitle(id, track.id);
      if (cached == null) rethrow;
      return cached['text'];
    }
  }

  Future<Map<String, String>?> cachedSubtitle(int id, String trackId) async {
    final row = await db
        .customSelect(
          'SELECT name, vtt_content FROM subtitle_cache WHERE asset_id=? AND track_id=?',
          variables: [Variable(id), Variable(trackId)],
        )
        .getSingleOrNull();
    if (row == null) return null;
    return {
      'id': trackId,
      'name': row.read<String>('name'),
      'text': row.read<String>('vtt_content'),
    };
  }

  Future<Set<String>> savedKeys(String kind) async {
    final rows = await db
        .customSelect(
          'SELECT work_key FROM saved_works WHERE kind=?',
          variables: [Variable(kind)],
        )
        .get();
    return {for (final row in rows) row.read<String>('work_key')};
  }

  Future<bool> saved(String kind, String key) async =>
      await db
          .customSelect(
            'SELECT 1 FROM saved_works WHERE kind=? AND work_key=?',
            variables: [Variable(kind), Variable(key)],
          )
          .getSingleOrNull() !=
      null;

  String _outboxKey(String kind, String key) =>
      kind == 'want' ? key.trim().toUpperCase() : key.trim();

  Future<bool> toggleSaved(
    String kind,
    String key,
    String title, {
    bool syncRemote = true,
  }) async {
    final syncOn = syncRemote && await isSyncEnabled();
    final now = db.now;
    final entityKey = _outboxKey(kind, key);
    if (entityKey.isNotEmpty) _markMutated(kind, entityKey);
    final added = await db.transaction(() async {
      final exists = await saved(kind, key);
      if (exists) {
        await db.customStatement(
          'DELETE FROM saved_works WHERE kind=? AND work_key=?',
          [kind, key],
        );
      } else {
        await db.customStatement(
          'INSERT OR REPLACE INTO saved_works VALUES (?,?,?)',
          [kind, key, title],
        );
      }
      final nextSaved = !exists;
      if (syncOn && entityKey.isNotEmpty) {
        await _upsertOutbox(kind, entityKey, {
          'saved': nextSaved,
          'code': key.trim(),
        }, now);
      }
      return nextSaved;
    });
    onSavedChanged?.call();
    if (syncOn && entityKey.isNotEmpty) {
      unawaited(_flushEntity(kind, entityKey));
    }
    return added;
  }

  Future<void> removeSaved(
    String kind,
    String key, {
    bool syncRemote = true,
  }) async {
    final syncOn = syncRemote && await isSyncEnabled();
    final now = db.now;
    final entityKey = _outboxKey(kind, key);
    if (entityKey.isNotEmpty) _markMutated(kind, entityKey);
    await db.transaction(() async {
      await db.customStatement(
        'DELETE FROM saved_works WHERE kind=? AND work_key=?',
        [kind, key],
      );
      if (syncOn && entityKey.isNotEmpty) {
        await _upsertOutbox(kind, entityKey, {
          'saved': false,
          'code': key.trim(),
        }, now);
      }
    });
    onSavedChanged?.call();
    if (syncOn && entityKey.isNotEmpty) {
      unawaited(_flushEntity(kind, entityKey));
    }
  }

  Future<({Json payload, String rawPayload, int updatedAt})?> _readOutbox(
    String domain,
    String entityKey,
  ) async {
    final row = await db
        .customSelect(
          'SELECT payload, updated_at FROM sync_outbox WHERE domain=? AND entity_key=?',
          variables: [Variable(domain), Variable(entityKey)],
        )
        .getSingleOrNull();
    if (row == null) return null;
    try {
      final raw = row.read<String>('payload');
      return (
        payload: object(jsonDecode(raw)),
        rawPayload: raw,
        updatedAt: row.read<int>('updated_at'),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _upsertOutbox(
    String domain,
    String entityKey,
    Json payload,
    int updatedAt,
  ) => db.customStatement(
    'INSERT OR REPLACE INTO sync_outbox VALUES (?,?,?,?)',
    [
      domain,
      entityKey,
      jsonEncode({...payload, 'ver': ++_outboxSeq}),
      updatedAt,
    ],
  );

  Future<void> _clearOutboxIfUnchanged(
    String domain,
    String entityKey,
    int updatedAt,
    String rawPayload,
  ) async {
    await db.customStatement(
      'DELETE FROM sync_outbox WHERE domain=? AND entity_key=? AND updated_at=? AND payload=?',
      [domain, entityKey, updatedAt, rawPayload],
    );
    _markMutated(domain, entityKey);
  }

  Future<Set<String>> _pendingOutboxKeys(String domain) async {
    final rows = await db
        .customSelect(
          'SELECT entity_key FROM sync_outbox WHERE domain=?',
          variables: [Variable(domain)],
        )
        .get();
    return {for (final r in rows) r.read<String>('entity_key')};
  }

  Future<int> pendingSyncCount() async {
    final row = await db
        .customSelect('SELECT COUNT(*) AS n FROM sync_outbox')
        .getSingle();
    return row.read<int>('n');
  }

  Future<T> _serialized<T>(String queueKey, Future<T> Function() task) {
    final prev = _entityQueues[queueKey] ?? Future<void>.value();
    final completer = Completer<T>();
    final next = prev.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await task());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    _entityQueues[queueKey] = next;
    unawaited(
      next.whenComplete(() {
        if (identical(_entityQueues[queueKey], next)) {
          _entityQueues.remove(queueKey);
        }
      }),
    );
    return completer.future;
  }

  bool _canWrite(int epoch) =>
      !_disposed && (_syncEnabledCache == true) && epoch == _syncEpoch;

  CancelToken _ensureCancelToken() {
    final current = _syncCancelToken;
    if (current != null && !current.isCancelled) return current;
    return _syncCancelToken = CancelToken();
  }

  Future<int> climaxCount(int id) async {
    final row = await db
        .customSelect(
          'SELECT count FROM asset_climax WHERE asset_id=?',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    return (row?.read<int>('count') ?? 0).clamp(0, 1 << 30);
  }

  Future<int> recordClimax(int id, {int delta = 1}) async {
    if (delta == 0) return climaxCount(id);
    final syncEnabled = await isSyncEnabled();
    final key = '$id';
    late int nextCount;
    var appliedDelta = 0;
    await db.transaction(() async {
      final row = await db
          .customSelect(
            'SELECT count FROM asset_climax WHERE asset_id=?',
            variables: [Variable(id)],
          )
          .getSingleOrNull();
      final current = (row?.read<int>('count') ?? 0).clamp(0, 1 << 30);
      nextCount = (current + delta).clamp(0, 1 << 30);
      appliedDelta = nextCount - current;
      if (appliedDelta == 0) return;
      final now = db.now;
      await db.customStatement(
        'INSERT OR REPLACE INTO asset_climax (asset_id, count, updated_at) VALUES (?,?,?)',
        [id, nextCount, now],
      );
      if (syncEnabled) {
        final existing = await _readOutbox('o', key);
        final prevDelta = integer(existing?.payload['delta']) ?? 0;
        final ambiguousStep = integer(existing?.payload['ambiguous_step']) ?? 0;
        final netDelta = prevDelta + appliedDelta;
        if (netDelta == 0 &&
            ambiguousStep == 0 &&
            !_inFlightClimaxKeys.contains(key)) {
          await db.customStatement(
            'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
            ['o', key],
          );
        } else {
          await _upsertOutbox('o', key, {
            'delta': netDelta,
            if (ambiguousStep != 0) 'ambiguous_step': ambiguousStep,
          }, now);
        }
      }
      _markMutated('o', key);
    });
    if (appliedDelta == 0) return nextCount;
    onClimaxChanged?.call();
    if (syncEnabled) {
      unawaited(_flushEntity('o', key));
    }
    return nextCount;
  }

  Future<void> _seedClimaxIfAbsent(int id, int remoteO, int startRev) async {
    final normalized = remoteO.clamp(0, 1 << 30);
    if (normalized <= 0) return;
    final key = '$id';
    var changed = false;
    await db.transaction(() async {
      if (_mutatedSince('o', key, startRev)) return;
      final row = await db
          .customSelect(
            'SELECT count FROM asset_climax WHERE asset_id=?',
            variables: [Variable(id)],
          )
          .getSingleOrNull();
      if (row == null) {
        await db.customStatement(
          'INSERT INTO asset_climax (asset_id, count, updated_at) VALUES (?,?,?)',
          [id, normalized, db.now],
        );
        changed = true;
      }
    });
    if (changed) onClimaxChanged?.call();
  }

  Future<ServerVersionInfo> fetchServerVersion() async {
    String currentVersion = '';
    String? latestVersion;
    String updateState = 'unchecked';
    String installation = '';
    bool readOnly = false;

    try {
      final data = await api.json('/api/client-updates');
      final runtime = object(data['runtime']);
      final release = object(data['release']);
      currentVersion = string(release['current_version']).isNotEmpty
          ? string(release['current_version'])
          : string(runtime['version']);
      final latest = string(release['latest_version']).trim();
      latestVersion = latest.isEmpty ? null : latest;
      final state = string(release['state']).trim();
      if (state.isNotEmpty) updateState = state;
      installation = string(release['installation_code']).trim();
    } catch (_) {
      // Older Peach servers may not expose /api/client-updates; fall back to /healthz.
    }

    if (currentVersion.isEmpty) {
      final health = await api.json('/healthz');
      currentVersion = string(health['version']).trim();
      readOnly = flag(health['ledger_read_only']);
    }
    if (currentVersion.isEmpty) {
      throw const PeachFailure('未能读取 Peach 服务器版本');
    }
    return ServerVersionInfo(
      currentVersion: currentVersion,
      latestVersion: latestVersion,
      updateState: updateState,
      installation: installation,
      readOnly: readOnly,
    );
  }

  Future<(_WriteOutcome, Json?)> _postJsonOutcome(
    String path,
    Json body, {
    required int epoch,
  }) async {
    if (!_canWrite(epoch)) return (_WriteOutcome.cancelled, null);
    try {
      final resp = await api.postJson(
        path,
        body,
        cancelToken: _ensureCancelToken(),
      );
      return (_WriteOutcome.ok, resp);
    } on PeachFailure catch (failure) {
      if (!_canWrite(epoch)) return (_WriteOutcome.cancelled, null);
      if (failure.status == 409) {
        _serverReadOnly = true;
        return (_WriteOutcome.readOnly, null);
      }
      if (failure.uncertain) {
        return (_WriteOutcome.uncertain, null);
      }
      return (_WriteOutcome.failed, null);
    } catch (_) {
      return (
        _canWrite(epoch) ? _WriteOutcome.failed : _WriteOutcome.cancelled,
        null,
      );
    }
  }

  Future<_WriteOutcome> _postOutcome(
    String path,
    Json body, {
    required int epoch,
  }) async {
    if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
    try {
      await api.postJson(path, body, cancelToken: _ensureCancelToken());
      return _WriteOutcome.ok;
    } on PeachFailure catch (failure) {
      if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
      if (failure.status == 409) {
        _serverReadOnly = true;
        return _WriteOutcome.readOnly;
      }
      return _WriteOutcome.failed;
    } catch (_) {
      return _canWrite(epoch) ? _WriteOutcome.failed : _WriteOutcome.cancelled;
    }
  }

  Future<_WriteOutcome> _putOutcome(
    String path,
    Json body, {
    Map<String, dynamic> params = const {},
    required int epoch,
  }) async {
    if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
    try {
      await api.putJson(
        path,
        body,
        params: params,
        cancelToken: _ensureCancelToken(),
      );
      return _WriteOutcome.ok;
    } on PeachFailure catch (failure) {
      if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
      if (failure.status == 409) {
        _serverReadOnly = true;
        return _WriteOutcome.readOnly;
      }
      return _WriteOutcome.failed;
    } catch (_) {
      return _canWrite(epoch) ? _WriteOutcome.failed : _WriteOutcome.cancelled;
    }
  }

  Future<_WriteOutcome> _ensureServerWatched(
    int id,
    bool targetWatched, {
    required int epoch,
  }) async {
    if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
    try {
      final data = await api.json('/api/item', {'id': '$id'});
      if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
      final feedback = string(data['feedback']);
      final serverSeen = feedback == 'seen';
      if (serverSeen == targetWatched ||
          (!targetWatched && feedback == 'dislike')) {
        return _WriteOutcome.ok;
      }
      return await _postOutcome('/api/feedback', {
        'id': id,
        'kind': 'seen',
      }, epoch: epoch);
    } catch (_) {
      return _canWrite(epoch) ? _WriteOutcome.failed : _WriteOutcome.cancelled;
    }
  }

  Future<_WriteOutcome> _ensureServerLater(
    int id,
    bool targetSaved, {
    required int epoch,
  }) async {
    if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
    try {
      final data = await api.json('/api/item', {'id': '$id'});
      if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
      final serverLater = flag(data['watch_later']);
      if (serverLater == targetSaved) return _WriteOutcome.ok;
      return await _postOutcome('/api/watch-later', {'id': id}, epoch: epoch);
    } catch (_) {
      return _canWrite(epoch) ? _WriteOutcome.failed : _WriteOutcome.cancelled;
    }
  }

  Future<_WriteOutcome> _ensureServerWant(
    String normCode,
    String rawCode,
    bool targetSaved, {
    required int epoch,
  }) async {
    if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
    if (targetSaved) {
      return _postOutcome('/api/wants', {
        'action': 'add',
        'code': rawCode,
      }, epoch: epoch);
    }
    try {
      final data = await api.json('/api/wants');
      if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
      final ids = [
        for (final item in objects(data['items']))
          if (string(item['code']).trim().toUpperCase() == normCode &&
              item['id'] is int)
            item['id'] as int,
      ];
      if (ids.isEmpty) return _WriteOutcome.ok;
      return await _postOutcome('/api/wants', {
        'action': 'remove',
        'ids': ids,
      }, epoch: epoch);
    } catch (_) {
      return _canWrite(epoch) ? _WriteOutcome.failed : _WriteOutcome.cancelled;
    }
  }

  Future<_WriteOutcome> _flushEntity(
    String domain,
    String entityKey, {
    int? requiredEpoch,
  }) => _serialized('$domain:$entityKey', () async {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (!await isSyncEnabled()) return _WriteOutcome.cancelled;
      final epoch = requiredEpoch ?? _syncEpoch;
      if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
      final entry = await _readOutbox(domain, entityKey);
      if (entry == null) return _WriteOutcome.ok;
      final payload = entry.payload;
      final rawPayload = entry.rawPayload;
      final updatedAt = entry.updatedAt;
      if (domain == 'play') {
        final id = int.tryParse(entityKey);
        if (id == null) {
          await _clearOutboxIfUnchanged(
            domain,
            entityKey,
            updatedAt,
            rawPayload,
          );
          return _WriteOutcome.ok;
        }
        while (true) {
          if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
          final current = await _readOutbox('play', entityKey);
          if (current == null) return _WriteOutcome.ok;
          final remaining = integer(current.payload['count']) ?? 0;
          if (remaining <= 0) {
            await _clearOutboxIfUnchanged(
              'play',
              entityKey,
              current.updatedAt,
              current.rawPayload,
            );
            return _WriteOutcome.ok;
          }
          final result = await _postOutcome('/api/play', {
            'id': id,
          }, epoch: epoch);
          if (result != _WriteOutcome.ok) return result;
          await db.transaction(() async {
            final latest = await _readOutbox('play', entityKey);
            if (latest == null) return;
            final nextCount = (integer(latest.payload['count']) ?? 1) - 1;
            if (nextCount <= 0) {
              await _clearOutboxIfUnchanged(
                'play',
                entityKey,
                latest.updatedAt,
                latest.rawPayload,
              );
            } else {
              await _upsertOutbox('play', entityKey, {
                'count': nextCount,
              }, latest.updatedAt);
            }
          });
        }
      }
      if (domain == 'o') {
        final id = int.tryParse(entityKey);
        if (id == null) {
          await _clearOutboxIfUnchanged(
            domain,
            entityKey,
            updatedAt,
            rawPayload,
          );
          return _WriteOutcome.ok;
        }
        var alignedClimax = false;
        var stepsSent = 0;
        const maxStepsPerFlush = 20;
        try {
          while (stepsSent < maxStepsPerFlush) {
            if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
            final current = await _readOutbox('o', entityKey);
            if (current == null) {
              return _WriteOutcome.ok;
            }
            final ambiguousStep =
                integer(current.payload['ambiguous_step']) ?? 0;
            if (ambiguousStep != 0) {
              // Prior single step dropped with uncertain server receipt: reconcile
              // via GET while preserving any remaining unsent delta.
              try {
                final item = await api.json('/api/item', {'id': '$id'});
                if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
                final serverO = _nonNegativeInt(item['o_count']);
                if (serverO == null) return _WriteOutcome.failed;
                await db.transaction(() async {
                  final latest = await _readOutbox('o', entityKey);
                  if (latest == null) return;
                  final remainingAfter = integer(latest.payload['delta']) ?? 0;
                  final targetLocal = (serverO + remainingAfter).clamp(
                    0,
                    1 << 30,
                  );
                  await db.customStatement(
                    'INSERT OR REPLACE INTO asset_climax (asset_id, count, updated_at) VALUES (?,?,?)',
                    [id, targetLocal, db.now],
                  );
                  alignedClimax = true;
                  if (remainingAfter == 0) {
                    await _clearOutboxIfUnchanged(
                      'o',
                      entityKey,
                      latest.updatedAt,
                      latest.rawPayload,
                    );
                  } else {
                    await _upsertOutbox('o', entityKey, {
                      'delta': remainingAfter,
                    }, latest.updatedAt);
                  }
                  _markMutated('o', entityKey);
                });
                continue;
              } catch (_) {
                return _canWrite(epoch)
                    ? _WriteOutcome.failed
                    : _WriteOutcome.cancelled;
              }
            }
            final remaining = integer(current.payload['delta']) ?? 0;
            if (remaining == 0) {
              await _clearOutboxIfUnchanged(
                'o',
                entityKey,
                current.updatedAt,
                current.rawPayload,
              );
              return _WriteOutcome.ok;
            }
            final step = remaining > 0 ? 1 : -1;
            _inFlightClimaxKeys.add(entityKey);
            try {
              final (result, resp) = await _postJsonOutcome('/api/feedback', {
                'id': id,
                'kind': step > 0 ? 'o' : 'o-undo',
              }, epoch: epoch);
              if (result == _WriteOutcome.uncertain) {
                await db.transaction(() async {
                  final latest = await _readOutbox('o', entityKey);
                  if (latest == null) return;
                  final currentDelta = integer(latest.payload['delta']) ?? step;
                  await _upsertOutbox('o', entityKey, {
                    'delta': currentDelta - step,
                    'ambiguous_step': step,
                  }, latest.updatedAt);
                  _markMutated('o', entityKey);
                });
                return _WriteOutcome.failed;
              }
              if (result != _WriteOutcome.ok) {
                await db.transaction(() async {
                  final latest = await _readOutbox('o', entityKey);
                  if (latest != null &&
                      (integer(latest.payload['ambiguous_step']) ?? 0) == 0 &&
                      (integer(latest.payload['delta']) ?? 0) == 0) {
                    await _clearOutboxIfUnchanged(
                      'o',
                      entityKey,
                      latest.updatedAt,
                      latest.rawPayload,
                    );
                  }
                });
                return result;
              }
              stepsSent++;
              final serverO = _nonNegativeInt(resp?['o_count']);
              await db.transaction(() async {
                final latest = await _readOutbox('o', entityKey);
                final currentDelta = integer(latest?.payload['delta']) ?? step;
                final nextDelta = currentDelta - step;
                if (nextDelta == 0) {
                  if (latest != null) {
                    await _clearOutboxIfUnchanged(
                      'o',
                      entityKey,
                      latest.updatedAt,
                      latest.rawPayload,
                    );
                  }
                  if (serverO != null) {
                    final clamped = serverO.clamp(0, 1 << 30);
                    await db.customStatement(
                      'INSERT OR REPLACE INTO asset_climax (asset_id, count, updated_at) VALUES (?,?,?)',
                      [id, clamped, db.now],
                    );
                    alignedClimax = true;
                  }
                  _markMutated('o', entityKey);
                } else {
                  await _upsertOutbox('o', entityKey, {
                    'delta': nextDelta,
                  }, latest?.updatedAt ?? db.now);
                  _markMutated('o', entityKey);
                }
              });
            } finally {
              _inFlightClimaxKeys.remove(entityKey);
            }
          }
          return await _readOutbox('o', entityKey) == null
              ? _WriteOutcome.ok
              : _WriteOutcome.pending;
        } finally {
          _inFlightClimaxKeys.remove(entityKey);
          if (alignedClimax) onClimaxChanged?.call();
        }
      }
      if (domain == 'progress') {
        final id = int.tryParse(entityKey);
        if (id == null) {
          await _clearOutboxIfUnchanged(
            domain,
            entityKey,
            updatedAt,
            rawPayload,
          );
          return _WriteOutcome.ok;
        }
        final posMs = integer(payload['position_ms']) ?? 0;
        final durMs = integer(payload['duration_ms']) ?? 0;
        final finished = flag(payload['finished']);
        final totalDelta = integer(payload['delta_ms']) ?? 0;
        const maxDeltaMs = 86400 * 1000;
        final chunkDelta = totalDelta.clamp(0, maxDeltaMs);
        final seconds = finished ? 0.0 : (posMs / 1000).clamp(0.0, 604800.0);
        final putRes = await _putOutcome(
          '/api/player/memory',
          {
            'position': {'seconds': seconds, 'updated_at': updatedAt},
          },
          params: {'video': 'item:$id'},
          epoch: epoch,
        );
        if (putRes != _WriteOutcome.ok) return putRes;
        final actRes = await _postOutcome('/api/activity', {
          'id': id,
          'position': (posMs / 1000).clamp(0.0, 604800.0),
          'duration': (durMs / 1000).clamp(0.0, 604800.0),
          'delta': chunkDelta / 1000,
          'ended': finished,
          'seeks': 0,
        }, epoch: epoch);
        if (actRes != _WriteOutcome.ok) return actRes;
        await db.transaction(() async {
          final latest = await _readOutbox('progress', entityKey);
          if (latest == null) return;
          final latestDelta = integer(latest.payload['delta_ms']) ?? 0;
          final nextDelta = latestDelta > chunkDelta
              ? latestDelta - chunkDelta
              : 0;
          if (latest.updatedAt == updatedAt &&
              latest.rawPayload == rawPayload &&
              nextDelta == 0) {
            await _clearOutboxIfUnchanged(
              'progress',
              entityKey,
              updatedAt,
              rawPayload,
            );
          } else {
            await _upsertOutbox('progress', entityKey, {
              ...latest.payload,
              'delta_ms': nextDelta,
            }, latest.updatedAt);
            _markMutated('progress', entityKey);
          }
        });
        if (await _readOutbox(domain, entityKey) == null) {
          return _WriteOutcome.ok;
        }
        continue;
      }
      late final _WriteOutcome outcome;
      if (domain == 'watched') {
        final id = int.tryParse(entityKey);
        outcome = id == null
            ? _WriteOutcome.ok
            : await _ensureServerWatched(
                id,
                flag(payload['watched']),
                epoch: epoch,
              );
      } else if (domain == 'later') {
        final id = int.tryParse(entityKey);
        outcome = id == null
            ? _WriteOutcome.ok
            : await _ensureServerLater(
                id,
                flag(payload['saved']),
                epoch: epoch,
              );
      } else if (domain == 'want') {
        final code = string(payload['code']).isNotEmpty
            ? string(payload['code'])
            : entityKey;
        outcome = await _ensureServerWant(
          entityKey,
          code,
          flag(payload['saved']),
          epoch: epoch,
        );
      } else {
        outcome = _WriteOutcome.ok;
      }
      if (outcome != _WriteOutcome.ok) return outcome;
      await _clearOutboxIfUnchanged(domain, entityKey, updatedAt, rawPayload);
      if (await _readOutbox(domain, entityKey) == null) {
        return _WriteOutcome.ok;
      }
    }
    return await _readOutbox(domain, entityKey) == null
        ? _WriteOutcome.ok
        : _WriteOutcome.pending;
  });

  Future<void> _mirrorCatalogSeen(List<Json> rows, int startRev) async {
    final candidates = <int, int>{};
    for (final row in rows) {
      final id = row['id'];
      if (id is! int) continue;
      if (string(row['feedback']) == 'seen') {
        candidates[id] = milliseconds(row['duration']);
      }
    }
    if (candidates.isEmpty) return;
    var changed = false;
    await db.transaction(() async {
      final pendingWatched = await _pendingOutboxKeys('watched');
      final existingRows = await db
          .customSelect(
            'SELECT asset_id FROM playback_progress WHERE finished=1',
          )
          .get();
      final existingWatched = {
        for (final r in existingRows) r.read<int>('asset_id'),
      };
      for (final entry in candidates.entries) {
        final key = '${entry.key}';
        if (pendingWatched.contains(key) ||
            _mutatedSince('watched', key, startRev)) {
          continue;
        }
        if (!existingWatched.contains(entry.key)) changed = true;
        await db.customStatement(
          '''
          INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, updated_at)
          VALUES (?,0,?,1,?)
          ON CONFLICT(asset_id) DO UPDATE SET
            duration_ms = CASE WHEN playback_progress.duration_ms > 0 THEN playback_progress.duration_ms ELSE excluded.duration_ms END,
            finished = 1
          ''',
          [entry.key, entry.value, db.now],
        );
      }
    });
    if (changed) {
      progressVersion++;
      onWatchedChanged?.call();
    }
  }

  Future<void> _mirrorDetailState(
    int id,
    Asset asset,
    Json data,
    int startRev,
  ) async {
    final key = '$id';
    var watchedChanged = false;
    var savedChanged = false;
    var climaxChanged = false;
    await db.transaction(() async {
      if (data.containsKey('o_count') &&
          !_mutatedSince('o', key, startRev) &&
          await _readOutbox('o', key) == null) {
        final parsedO = _nonNegativeInt(data['o_count']);
        if (parsedO != null) {
          final remoteO = parsedO.clamp(0, 1 << 30);
          final row = await db
              .customSelect(
                'SELECT count FROM asset_climax WHERE asset_id=?',
                variables: [Variable(id)],
              )
              .getSingleOrNull();
          final localO = row?.read<int>('count');
          if (localO != remoteO && (remoteO > 0 || localO != null)) {
            await db.customStatement(
              'INSERT OR REPLACE INTO asset_climax (asset_id, count, updated_at) VALUES (?,?,?)',
              [id, remoteO, db.now],
            );
            climaxChanged = true;
          }
        }
      }
      if (data.containsKey('feedback') &&
          !_mutatedSince('watched', key, startRev) &&
          await _readOutbox('watched', key) == null) {
        final remoteSeen = string(data['feedback']) == 'seen';
        final row = await db
            .customSelect(
              'SELECT finished FROM playback_progress WHERE asset_id=?',
              variables: [Variable(id)],
            )
            .getSingleOrNull();
        final localWatched = row != null && row.read<int>('finished') == 1;
        if (remoteSeen && !localWatched) {
          await _writeWatchedStatement(
            id,
            true,
            duration: milliseconds(asset.duration),
            now: db.now,
          );
          watchedChanged = true;
        } else if (!remoteSeen && localWatched && !_serverReadOnly) {
          await _writeWatchedStatement(id, false, now: db.now);
          watchedChanged = true;
        }
      }
      if (data.containsKey('watch_later') &&
          !_mutatedSince('later', key, startRev) &&
          await _readOutbox('later', key) == null) {
        final remoteLater = flag(data['watch_later']);
        final localLater = await saved('later', key);
        if (remoteLater && !localLater) {
          await db.customStatement(
            'INSERT OR REPLACE INTO saved_works VALUES (?,?,?)',
            ['later', key, asset.title],
          );
          savedChanged = true;
        } else if (!remoteLater && localLater && !_serverReadOnly) {
          await db.customStatement(
            'DELETE FROM saved_works WHERE kind=? AND work_key=?',
            ['later', key],
          );
          savedChanged = true;
        }
      }
    });
    if (watchedChanged) {
      progressVersion++;
      onWatchedChanged?.call();
    }
    if (savedChanged) {
      onSavedChanged?.call();
    }
    if (climaxChanged) {
      onClimaxChanged?.call();
    }
  }

  Future<({List<Json> matched, Set<int> explicitAbsentIds, bool truncated})>
  _fetchAllStateItems(String state, {int? epoch}) async {
    final matched = <Json>[];
    final explicitAbsentIds = <int>{};
    var truncated = false;
    for (int page = 0; page < 10; page++) {
      if (epoch != null && !_canWrite(epoch)) {
        throw const PeachFailure('Peach 同步已关闭');
      }
      final data = await api.json('/api/items', {
        'state': state,
        'limit': '200',
        'count': '0',
        'offset': '${page * 200}',
      });
      if (epoch != null && !_canWrite(epoch)) {
        throw const PeachFailure('Peach 同步已关闭');
      }
      final batch = objects(data['items']);
      for (final row in batch) {
        final id = row['id'];
        if (state == 'seen' && row.containsKey('feedback')) {
          if (string(row['feedback']) == 'seen') {
            matched.add(row);
          } else if (id is int) {
            explicitAbsentIds.add(id);
          }
          continue;
        }
        if (state == 'later' && row.containsKey('watch_later')) {
          if (flag(row['watch_later'])) {
            matched.add(row);
          } else if (id is int) {
            explicitAbsentIds.add(id);
          }
          continue;
        }
        if (state == 'flagged' && row.containsKey('o_count')) {
          final parsedO = _nonNegativeInt(row['o_count']);
          if (parsedO == null) continue;
          if (parsedO > 0) {
            matched.add(row);
          } else if (id is int) {
            explicitAbsentIds.add(id);
          }
          continue;
        }
        matched.add(row);
      }
      final hasMore = flag(data['has_more']);
      if (!hasMore || batch.isEmpty) break;
      if (page == 9 && hasMore) truncated = true;
    }
    return (
      matched: matched,
      explicitAbsentIds: explicitAbsentIds,
      truncated: truncated,
    );
  }

  Future<void> _cacheLibraryRows(List<Json> rows) async {
    if (rows.isEmpty) return;
    await db.transaction(() async {
      for (final row in rows) {
        if (row['id'] is! int) continue;
        final item = Asset.fromJson(row);
        await db.customStatement(
          'INSERT OR REPLACE INTO library_cache VALUES (?,?,?,?,?,?,?,?,?,?,?,?)',
          [
            item.id,
            item.code,
            item.title,
            item.coverKey,
            item.hasCover ? 1 : 0,
            string(row['cover_version']),
            milliseconds(item.duration),
            item.width,
            item.height,
            item.releaseDate,
            jsonEncode(item.toJson()),
            db.now,
          ],
        );
      }
    });
  }

  Future<int> pullSaved(String kind) async {
    if (!await isSyncEnabled()) return 0;
    final startRev = _localRev;
    try {
      if (kind == 'want') {
        final data = await api.json('/api/wants');
        var pulled = 0;
        await db.transaction(() async {
          final pending = await _pendingOutboxKeys('want');
          final local = await savedKeys('want');
          final localNorm = {for (final k in local) k.trim().toUpperCase()};
          for (final item in objects(data['items'])) {
            final code = string(item['code']).trim();
            if (code.isEmpty) continue;
            final norm = code.toUpperCase();
            if (pending.contains(norm) ||
                _mutatedSince('want', norm, startRev)) {
              continue;
            }
            if (localNorm.add(norm)) {
              final title = string(item['title']).isNotEmpty
                  ? string(item['title'])
                  : code;
              await db.customStatement(
                'INSERT OR REPLACE INTO saved_works VALUES (?,?,?)',
                ['want', code, title],
              );
              pulled++;
            }
          }
        });
        if (pulled > 0) onSavedChanged?.call();
        return pulled;
      }
      if (kind == 'later') {
        final fetched = await _fetchAllStateItems('later');
        final rows = fetched.matched;
        await _cacheLibraryRows(rows);
        var pulled = 0;
        await db.transaction(() async {
          final pending = await _pendingOutboxKeys('later');
          final local = await savedKeys('later');
          for (final row in rows) {
            final id = row['id'];
            if (id is! int) continue;
            final key = '$id';
            if (pending.contains(key) ||
                _mutatedSince('later', key, startRev)) {
              continue;
            }
            if (!local.contains(key)) {
              final item = Asset.fromJson(row);
              await db.customStatement(
                'INSERT OR REPLACE INTO saved_works VALUES (?,?,?)',
                ['later', key, item.title],
              );
              pulled++;
            }
          }
        });
        if (pulled > 0) onSavedChanged?.call();
        return pulled;
      }
    } catch (_) {
      // Passive pull is best-effort.
    }
    return 0;
  }

  Future<SyncReport> syncWithPeach() async {
    if (!await isSyncEnabled()) {
      throw const PeachFailure('请先开启「同步观影记录到 Peach」');
    }
    final epoch = _syncEpoch;
    final inflight = _activeSync;
    if (inflight != null && _activeSyncEpoch == epoch) {
      return inflight;
    }
    final future = _runSyncWithPeach(epoch);
    _activeSync = future;
    _activeSyncEpoch = epoch;
    try {
      return await future;
    } finally {
      if (identical(_activeSync, future)) {
        _activeSync = null;
      }
    }
  }

  Future<bool> syncQuietly() async {
    if (!await isSyncEnabled()) return false;
    try {
      await syncWithPeach();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<SyncReport> _runSyncWithPeach(int epoch) async {
    _serverReadOnly = false;
    final lastSyncMs =
        int.tryParse(await db.setting('last_sync_at') ?? '') ?? 0;
    final hadSyncedBefore = lastSyncMs > 0;
    var pulledWants = 0,
        pushedWants = 0,
        pulledLater = 0,
        pushedLater = 0,
        pulledWatched = 0,
        pushedWatched = 0,
        pulledProgress = 0,
        pushedProgress = 0,
        pulledClimax = 0,
        pushedClimax = 0,
        pushedPlays = 0,
        failedWrites = 0;
    var reconciledLater = false,
        reconciledWatched = false,
        reconciledClimax = false;

    try {
      // Phase 1: Flush all persisted pending outbox intents first (strictly under startup epoch).
      final flushedWantCodes = <String>{};
      final flushedLaterKeys = <String>{};
      final flushedWatchedIds = <int>{};
      final flushedProgressIds = <int>{};
      final flushedClimaxIds = <int>{};
      final outboxRows = await db
          .customSelect(
            'SELECT domain, entity_key FROM sync_outbox ORDER BY updated_at ASC',
          )
          .get();
      for (final row in outboxRows) {
        if (!_canWrite(epoch) || _serverReadOnly) break;
        final domain = row.read<String>('domain');
        final entityKey = row.read<String>('entity_key');
        final outcome = await _flushEntity(
          domain,
          entityKey,
          requiredEpoch: epoch,
        );
        if (outcome == _WriteOutcome.ok) {
          switch (domain) {
            case 'want':
              flushedWantCodes.add(entityKey);
              pushedWants++;
            case 'later':
              flushedLaterKeys.add(entityKey);
              pushedLater++;
            case 'watched':
              final id = int.tryParse(entityKey);
              if (id != null) flushedWatchedIds.add(id);
              pushedWatched++;
            case 'progress':
              final id = int.tryParse(entityKey);
              if (id != null) flushedProgressIds.add(id);
              pushedProgress++;
            case 'play':
              pushedPlays++;
            case 'o':
              final id = int.tryParse(entityKey);
              if (id != null) flushedClimaxIds.add(id);
              pushedClimax++;
          }
        } else if (outcome == _WriteOutcome.failed ||
            outcome == _WriteOutcome.pending) {
          failedWrites++;
        }
      }

      if (!_canWrite(epoch)) {
        throw const PeachFailure('Peach 同步已关闭');
      }

      // Phase 2: Wants merge.
      final wantStartRev = _localRev;
      final remoteWantsData = await api.json('/api/wants');
      if (!_canWrite(epoch)) throw const PeachFailure('Peach 同步已关闭');
      final remoteWantCodes = <String>{};
      var localWantMap = <String, String>{};
      await db.transaction(() async {
        final pendingWants = await _pendingOutboxKeys('want');
        final localWantRows = await db
            .customSelect(
              'SELECT work_key, title FROM saved_works WHERE kind=?',
              variables: [const Variable('want')],
            )
            .get();
        localWantMap = {
          for (final r in localWantRows)
            r.read<String>('work_key').trim().toUpperCase(): r.read<String>(
              'work_key',
            ),
        };
        for (final item in objects(remoteWantsData['items'])) {
          final code = string(item['code']).trim();
          if (code.isEmpty) continue;
          final norm = code.toUpperCase();
          remoteWantCodes.add(norm);
          if (pendingWants.contains(norm) ||
              _mutatedSince('want', norm, wantStartRev)) {
            continue;
          }
          if (!localWantMap.containsKey(norm)) {
            final title = string(item['title']).isNotEmpty
                ? string(item['title'])
                : code;
            await db.customStatement(
              'INSERT OR REPLACE INTO saved_works VALUES (?,?,?)',
              ['want', code, title],
            );
            pulledWants++;
          }
        }
      });
      for (final entry in localWantMap.entries) {
        if (!_canWrite(epoch) || _serverReadOnly) break;
        if (flushedWantCodes.contains(entry.key) ||
            remoteWantCodes.contains(entry.key) ||
            entry.value.isEmpty) {
          continue;
        }
        final outcome = await _serialized('want:${entry.key}', () async {
          if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
          if (await _readOutbox('want', entry.key) != null) {
            return _WriteOutcome.pending;
          }
          final currentLocal = await savedKeys('want');
          final stillPresent = currentLocal.any(
            (k) => k.trim().toUpperCase() == entry.key,
          );
          if (!stillPresent) return _WriteOutcome.cancelled;
          return _ensureServerWant(
            entry.key,
            entry.value.trim(),
            true,
            epoch: epoch,
          );
        });
        if (outcome == _WriteOutcome.ok) {
          pushedWants++;
        } else if (outcome == _WriteOutcome.failed) {
          failedWrites++;
        }
      }

      // Phase 3: Watch Later merge (per-item verified & live-state checked).
      final laterStartRev = _localRev;
      final laterFetched = await _fetchAllStateItems('later', epoch: epoch);
      final remoteLaterRows = laterFetched.matched;
      if (!_canWrite(epoch)) throw const PeachFailure('Peach 同步已关闭');
      await _cacheLibraryRows(remoteLaterRows);
      final remoteLaterIds = <int>{};
      var localLaterKeys = <String>{};
      await db.transaction(() async {
        final pendingLater = await _pendingOutboxKeys('later');
        localLaterKeys = await savedKeys('later');
        for (final row in remoteLaterRows) {
          final id = row['id'];
          if (id is! int) continue;
          remoteLaterIds.add(id);
          final key = '$id';
          if (pendingLater.contains(key) ||
              _mutatedSince('later', key, laterStartRev)) {
            continue;
          }
          if (!localLaterKeys.contains(key)) {
            final item = Asset.fromJson(row);
            await db.customStatement(
              'INSERT OR REPLACE INTO saved_works VALUES (?,?,?)',
              ['later', key, item.title],
            );
            pulledLater++;
          }
        }
        if (hadSyncedBefore &&
            !_serverReadOnly &&
            laterFetched.explicitAbsentIds.isNotEmpty) {
          for (final id in laterFetched.explicitAbsentIds) {
            final key = '$id';
            if (!localLaterKeys.contains(key) ||
                flushedLaterKeys.contains(key) ||
                pendingLater.contains(key) ||
                _mutatedSince('later', key, laterStartRev)) {
              continue;
            }
            await db.customStatement(
              'DELETE FROM saved_works WHERE kind=? AND work_key=?',
              ['later', key],
            );
            localLaterKeys.remove(key);
            reconciledLater = true;
          }
        }
      });
      if (!(laterFetched.truncated &&
          laterFetched.explicitAbsentIds.isNotEmpty)) {
        for (final key in localLaterKeys) {
          if (!_canWrite(epoch) || _serverReadOnly) break;
          final id = int.tryParse(key);
          if (id == null ||
              flushedLaterKeys.contains(key) ||
              remoteLaterIds.contains(id)) {
            continue;
          }
          final outcome = await _serialized('later:$id', () async {
            if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
            if (await _readOutbox('later', key) != null) {
              return _WriteOutcome.pending;
            }
            if (!await saved('later', key)) return _WriteOutcome.cancelled;
            return _ensureServerLater(id, true, epoch: epoch);
          });
          if (outcome == _WriteOutcome.ok) {
            pushedLater++;
          } else if (outcome == _WriteOutcome.failed) {
            failedWrites++;
          }
        }
      }

      // Phase 4: Watched / Seen merge (per-item verified & live-state checked).
      final watchedStartRev = _localRev;
      final seenFetched = await _fetchAllStateItems('seen', epoch: epoch);
      final remoteSeenRows = seenFetched.matched;
      if (!_canWrite(epoch)) throw const PeachFailure('Peach 同步已关闭');
      await _cacheLibraryRows(remoteSeenRows);
      final remoteSeenIds = <int>{};
      var localWatchedIds = <int>{};
      await db.transaction(() async {
        final pendingWatched = await _pendingOutboxKeys('watched');
        final existingRows = await db
            .customSelect(
              'SELECT asset_id, updated_at FROM playback_progress WHERE finished=1',
            )
            .get();
        final localWatchedUpdatedAt = <int, int>{
          for (final r in existingRows)
            r.read<int>('asset_id'): r.read<int>('updated_at'),
        };
        localWatchedIds = localWatchedUpdatedAt.keys.toSet();
        for (final row in remoteSeenRows) {
          final id = row['id'];
          if (id is! int) continue;
          remoteSeenIds.add(id);
          final key = '$id';
          if (pendingWatched.contains(key) ||
              _mutatedSince('watched', key, watchedStartRev)) {
            continue;
          }
          if (!localWatchedIds.contains(id)) {
            await db.customStatement(
              '''
              INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, updated_at)
              VALUES (?,0,?,1,?)
              ON CONFLICT(asset_id) DO UPDATE SET
                duration_ms = CASE WHEN playback_progress.duration_ms > 0 THEN playback_progress.duration_ms ELSE excluded.duration_ms END,
                finished = 1
              ''',
              [id, milliseconds(row['duration']), db.now],
            );
            pulledWatched++;
          }
        }
        if (hadSyncedBefore &&
            !_serverReadOnly &&
            seenFetched.explicitAbsentIds.isNotEmpty) {
          for (final id in seenFetched.explicitAbsentIds) {
            final key = '$id';
            final updatedAt = localWatchedUpdatedAt[id];
            if (updatedAt == null ||
                updatedAt > lastSyncMs ||
                flushedWatchedIds.contains(id) ||
                pendingWatched.contains(key) ||
                _mutatedSince('watched', key, watchedStartRev)) {
              continue;
            }
            // Clear false watched flag while preserving BOTH position_ms and updated_at.
            await db.customStatement(
              'UPDATE playback_progress SET finished=0 WHERE asset_id=?',
              [id],
            );
            localWatchedIds.remove(id);
            reconciledWatched = true;
          }
        }
      });
      if (!(seenFetched.truncated &&
          seenFetched.explicitAbsentIds.isNotEmpty)) {
        for (final id in localWatchedIds) {
          if (!_canWrite(epoch) || _serverReadOnly) break;
          if (flushedWatchedIds.contains(id) || remoteSeenIds.contains(id)) {
            continue;
          }
          final outcome = await _serialized('watched:$id', () async {
            if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
            if (await _readOutbox('watched', '$id') != null) {
              return _WriteOutcome.pending;
            }
            if (!await isWatched(id)) return _WriteOutcome.cancelled;
            return _ensureServerWatched(id, true, epoch: epoch);
          });
          if (outcome == _WriteOutcome.ok) {
            pushedWatched++;
          } else if (outcome == _WriteOutcome.failed) {
            failedWrites++;
          }
        }
      }

      // Phase 4b: Climax (o_count) merge.
      final climaxStartRev = _localRev;
      final climaxFetched = await _fetchAllStateItems('flagged', epoch: epoch);
      if (!_canWrite(epoch)) throw const PeachFailure('Peach 同步已关闭');
      final remoteClimax = <int, int>{};
      for (final row in climaxFetched.matched) {
        final id = row['id'];
        final count = integer(row['o_count']) ?? 0;
        if (id is int && count > 0) {
          remoteClimax[id] = count;
        }
      }
      var localClimaxMap = <int, ({int count, int updatedAt})>{};
      await db.transaction(() async {
        final pendingClimax = await _pendingOutboxKeys('o');
        final existingRows = await db
            .customSelect(
              'SELECT asset_id, count, updated_at FROM asset_climax',
            )
            .get();
        localClimaxMap = {
          for (final r in existingRows)
            r.read<int>('asset_id'): (
              count: r.read<int>('count'),
              updatedAt: r.read<int>('updated_at'),
            ),
        };
        for (final entry in remoteClimax.entries) {
          final id = entry.key;
          final remoteO = entry.value;
          final key = '$id';
          if (pendingClimax.contains(key) ||
              _mutatedSince('o', key, climaxStartRev)) {
            continue;
          }
          final local = localClimaxMap[id];
          if (local == null ||
              local.count < remoteO ||
              (hadSyncedBefore &&
                  local.updatedAt <= lastSyncMs &&
                  local.count != remoteO)) {
            await db.customStatement(
              'INSERT OR REPLACE INTO asset_climax (asset_id, count, updated_at) VALUES (?,?,?)',
              [id, remoteO, db.now],
            );
            localClimaxMap[id] = (count: remoteO, updatedAt: db.now);
            pulledClimax++;
          }
        }
        if (hadSyncedBefore &&
            !_serverReadOnly &&
            climaxFetched.explicitAbsentIds.isNotEmpty) {
          for (final id in climaxFetched.explicitAbsentIds) {
            final key = '$id';
            final local = localClimaxMap[id];
            if (local == null ||
                local.count == 0 ||
                local.updatedAt > lastSyncMs ||
                flushedClimaxIds.contains(id) ||
                pendingClimax.contains(key) ||
                _mutatedSince('o', key, climaxStartRev)) {
              continue;
            }
            await db.customStatement(
              'UPDATE asset_climax SET count=0 WHERE asset_id=?',
              [id],
            );
            localClimaxMap[id] = (count: 0, updatedAt: local.updatedAt);
            reconciledClimax = true;
          }
        }
      });
      // Reconcile previously-synced positive local counts omitted from strict `flagged` list.
      if (hadSyncedBefore && !_serverReadOnly && !climaxFetched.truncated) {
        var verifiedZeroChecks = 0;
        for (final entry in localClimaxMap.entries) {
          if (!_canWrite(epoch) || verifiedZeroChecks >= 20) break;
          final id = entry.key;
          final local = entry.value;
          final key = '$id';
          if (local.count <= 0 ||
              local.updatedAt > lastSyncMs ||
              remoteClimax.containsKey(id) ||
              climaxFetched.explicitAbsentIds.contains(id) ||
              flushedClimaxIds.contains(id) ||
              _mutatedSince('o', key, climaxStartRev) ||
              await _readOutbox('o', key) != null) {
            continue;
          }
          verifiedZeroChecks++;
          try {
            final item = await api.json('/api/item', {'id': '$id'});
            if (!_canWrite(epoch)) break;
            final serverO = _nonNegativeInt(item['o_count']);
            if (serverO == null) continue;
            final clamped = serverO.clamp(0, 1 << 30);
            await db.transaction(() async {
              if (_mutatedSince('o', key, climaxStartRev) ||
                  await _readOutbox('o', key) != null) {
                return;
              }
              if (clamped != local.count) {
                await db.customStatement(
                  'UPDATE asset_climax SET count=? WHERE asset_id=?',
                  [clamped, id],
                );
                reconciledClimax = true;
              }
            });
          } catch (_) {
            // Non-fatal verification check; retry on next sync.
          }
        }
      }

      if (!hadSyncedBefore &&
          !(climaxFetched.truncated &&
              climaxFetched.explicitAbsentIds.isNotEmpty)) {
        for (final entry in localClimaxMap.entries) {
          if (!_canWrite(epoch) || _serverReadOnly) break;
          final id = entry.key;
          final key = '$id';
          final localCount = entry.value.count;
          if (localCount <= 0 || flushedClimaxIds.contains(id)) continue;
          final remoteO = remoteClimax[id] ?? 0;
          if (localCount <= remoteO) continue;
          final outcome = await _serialized('o:$id', () async {
            if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
            if (await _readOutbox('o', key) != null) {
              return _WriteOutcome.pending;
            }
            final liveCount = await climaxCount(id);
            final item = await api.json('/api/item', {'id': '$id'});
            if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
            final serverO = _nonNegativeInt(item['o_count']);
            if (serverO == null) return _WriteOutcome.failed;
            final diff = liveCount - serverO.clamp(0, 1 << 30);
            if (diff <= 0) return _WriteOutcome.ok;
            await db.transaction(() async {
              if (await _readOutbox('o', key) != null) return;
              await _upsertOutbox('o', key, {'delta': diff}, db.now);
              _markMutated('o', key);
            });
            return _WriteOutcome.pending;
          });
          if (outcome == _WriteOutcome.pending) {
            final flushed = await _flushEntity('o', key, requiredEpoch: epoch);
            if (flushed == _WriteOutcome.ok) {
              pushedClimax++;
            } else if (flushed == _WriteOutcome.failed) {
              failedWrites++;
            }
          } else if (outcome == _WriteOutcome.ok) {
            pushedClimax++;
          } else if (outcome == _WriteOutcome.failed) {
            failedWrites++;
          }
        }
      }

      // Phase 5: Resume Positions merge (per-ID lookup + SQLite timestamp guard).
      final progressStartRev = _localRev;
      final recentData = await api.json('/api/player/recent');
      if (!_canWrite(epoch)) throw const PeachFailure('Peach 同步已关闭');
      final remoteRecent =
          <
            int,
            ({int positionMs, int updatedAt, int durationMs, Asset asset})
          >{};
      for (final row in objects(recentData['items'])) {
        if (row['kind'] != 'item' || row['id'] is! int) continue;
        final id = row['id'] as int;
        final posMs = remotePositionMs(row['position']);
        final updatedAt = remotePositionUpdatedAt(row['position']);
        remoteRecent[id] = (
          positionMs: posMs,
          updatedAt: updatedAt,
          durationMs: milliseconds(row['duration']),
          asset: Asset.fromJson(row),
        );
      }
      for (final entry in remoteRecent.entries) {
        final id = entry.key;
        final r = entry.value;
        if (r.positionMs <= 0) continue;
        final key = '$id';
        var applied = false;
        await db.transaction(() async {
          if (_mutatedSince('progress', key, progressStartRev) ||
              _mutatedSince('watched', key, progressStartRev) ||
              await _readOutbox('progress', key) != null ||
              await _readOutbox('watched', key) != null) {
            return;
          }
          final row = await db
              .customSelect(
                'SELECT position_ms, finished, updated_at FROM playback_progress WHERE asset_id=?',
                variables: [Variable(id)],
              )
              .getSingleOrNull();
          final remoteTs = r.updatedAt > 0 ? r.updatedAt : db.now;
          if (row != null &&
              (row.read<int>('finished') == 1 ||
                  row.read<int>('updated_at') >= remoteTs ||
                  row.read<int>('position_ms') == r.positionMs)) {
            return;
          }
          await db.customStatement(
            '''
            INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, updated_at)
            VALUES (?,?,?,0,?)
            ON CONFLICT(asset_id) DO UPDATE SET
              position_ms = excluded.position_ms,
              duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE playback_progress.duration_ms END,
              updated_at = excluded.updated_at
            WHERE playback_progress.finished = 0 AND excluded.updated_at > playback_progress.updated_at
            ''',
            [id, r.positionMs, r.durationMs, remoteTs],
          );
          applied = true;
        });
        if (applied) {
          await db.recordPlay(id, r.positionMs, r.asset.title);
          pulledProgress++;
        }
      }

      final localProgressRows = await db
          .customSelect(
            'SELECT asset_id FROM playback_progress ORDER BY updated_at DESC LIMIT 30',
          )
          .get();
      for (final r in localProgressRows) {
        if (!_canWrite(epoch) || _serverReadOnly) break;
        final id = r.read<int>('asset_id');
        if (flushedProgressIds.contains(id)) continue;
        final outcome = await _serialized('progress:$id', () async {
          if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
          if (await _readOutbox('progress', '$id') != null) {
            return _WriteOutcome.pending;
          }
          final live = await localProgress(id);
          if (live == null || (live.positionMs <= 0 && !live.finished)) {
            return _WriteOutcome.cancelled;
          }
          final remote = remoteRecent[id];
          final localUpdatedAt = live.updatedAt > 0 ? live.updatedAt : db.now;
          if (remote != null && remote.updatedAt >= localUpdatedAt) {
            return _WriteOutcome.cancelled;
          }
          final durRow = await db
              .customSelect(
                'SELECT duration_ms FROM playback_progress WHERE asset_id=?',
                variables: [Variable(id)],
              )
              .getSingleOrNull();
          final durMs = durRow?.read<int>('duration_ms') ?? 0;
          final seconds = live.finished
              ? 0.0
              : (live.positionMs / 1000).clamp(0.0, 604800.0);
          final putRes = await _putOutcome(
            '/api/player/memory',
            {
              'position': {'seconds': seconds, 'updated_at': localUpdatedAt},
            },
            params: {'video': 'item:$id'},
            epoch: epoch,
          );
          if (putRes != _WriteOutcome.ok) return putRes;
          return _postOutcome('/api/activity', {
            'id': id,
            'position': (live.positionMs / 1000).clamp(0.0, 604800.0),
            'duration': (durMs / 1000).clamp(0.0, 604800.0),
            'delta': 0.0,
            'ended': live.finished,
            'seeks': 0,
          }, epoch: epoch);
        });
        if (outcome == _WriteOutcome.ok) {
          pushedProgress++;
        } else if (outcome == _WriteOutcome.failed) {
          failedWrites++;
        }
      }

      if (!_canWrite(epoch)) {
        throw const PeachFailure('Peach 同步已关闭');
      }
      if (!_serverReadOnly && failedWrites == 0) {
        await db.transaction(() async {
          final countRow = await db
              .customSelect('SELECT COUNT(*) AS n FROM sync_outbox')
              .getSingle();
          if (countRow.read<int>('n') == 0 && _canWrite(epoch)) {
            await db.setSetting('last_sync_at', '${db.now}');
          }
        });
      }
      return SyncReport(
        pulledWatched: pulledWatched,
        pushedWatched: pushedWatched,
        pulledLater: pulledLater,
        pushedLater: pushedLater,
        pulledWants: pulledWants,
        pushedWants: pushedWants,
        pulledProgress: pulledProgress,
        pushedProgress: pushedProgress,
        pulledClimax: pulledClimax,
        pushedClimax: pushedClimax,
        pushedPlays: pushedPlays,
        failedWrites: failedWrites,
        readOnly: _serverReadOnly,
      );
    } on PeachFailure {
      final hasProgress =
          pulledWants +
              pulledLater +
              pulledWatched +
              pulledProgress +
              pulledClimax +
              pushedWants +
              pushedLater +
              pushedWatched +
              pushedProgress +
              pushedClimax +
              pushedPlays +
              failedWrites >
          0;
      if (!_canWrite(epoch) || !hasProgress) rethrow;
      return SyncReport(
        pulledWatched: pulledWatched,
        pushedWatched: pushedWatched,
        pulledLater: pulledLater,
        pushedLater: pushedLater,
        pulledWants: pulledWants,
        pushedWants: pushedWants,
        pulledProgress: pulledProgress,
        pushedProgress: pushedProgress,
        pulledClimax: pulledClimax,
        pushedClimax: pushedClimax,
        pushedPlays: pushedPlays,
        failedWrites: failedWrites + 1,
        readOnly: _serverReadOnly,
      );
    } finally {
      progressVersion++;
      if (pulledWatched > 0 || pulledProgress > 0 || reconciledWatched) {
        onWatchedChanged?.call();
      }
      if (pulledWants > 0 || pulledLater > 0 || reconciledLater) {
        onSavedChanged?.call();
      }
      if (pulledClimax > 0 || reconciledClimax) {
        onClimaxChanged?.call();
      }
    }
  }
}
