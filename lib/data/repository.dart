import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
    this.code,
    this.offline = false,
    this.uncertain = false,
  });
  final String message;
  final int? status;
  final String? code;
  final bool offline;
  final bool uncertain;
  @override
  String toString() => message;
}

bool _isTlsCertificateError(DioException error) {
  if (error.type == DioExceptionType.badCertificate) return true;
  final inner = error.error;
  return inner is HandshakeException || inner is TlsException;
}

const _tlsCertificateMessage = 'HTTPS 证书校验失败，请确认反代已配置受信任证书与完整证书链';

bool _isProvenPreSendFailure(DioException error) {
  if (error.type == DioExceptionType.connectionTimeout ||
      _isTlsCertificateError(error)) {
    return true;
  }
  if (error.type == DioExceptionType.connectionError &&
      error.error is SocketException) {
    final msg = '${error.error}'.toLowerCase();
    return msg.contains('connection refused') ||
        msg.contains('failed host lookup') ||
        msg.contains('network is unreachable') ||
        msg.contains('no route to host') ||
        msg.contains('host is down');
  }
  return false;
}

int? _nonNegativeInt(Object? value) =>
    value is int && value >= 0 ? value : null;

double? _nonNegativeDouble(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value.toDouble() : null;

/// Peach fresh items expose explicit JSON `null` for counters like
/// `play_seconds`, `seek_count`, and `o_count`, which Peach treats as 0.
/// Distinguish present `null` (-> 0) from absent or malformed fields (-> null).
int? _itemCounterInt(Json map, String key) {
  if (!map.containsKey(key)) return null;
  final value = map[key];
  if (value == null) return 0;
  return _nonNegativeInt(value);
}

double? _itemCounterDouble(Json map, String key) {
  if (!map.containsKey(key)) return null;
  final value = map[key];
  if (value == null) return 0.0;
  return _nonNegativeDouble(value);
}

double? _ratioDouble(Object? value) =>
    value is num && value.isFinite && value >= 0 && value <= 1.0
    ? value.toDouble()
    : null;

String? _extractErrorCode(Object? data) {
  if (data is Map) {
    final code = string(data['code']).trim();
    if (code.isNotEmpty) return code;
  }
  return null;
}

class PeachApi {
  PeachApi(this.server, String token, {this.connectionId})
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
              : validateWrite(
                  request.method,
                  request.uri.path,
                  request.data,
                  params: request.uri.queryParameters,
                );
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
  final String? connectionId;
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
      if (_isTlsCertificateError(error)) {
        throw const PeachFailure(_tlsCertificateMessage, offline: true);
      }
      final status = error.response?.statusCode;
      final code = _extractErrorCode(error.response?.data);
      throw switch (status) {
        401 => PeachFailure('Token 无效，请在设置中重新填写', status: 401, code: code),
        404 => PeachFailure('服务端没有找到该资源', status: 404, code: code),
        409 => PeachFailure('Peach 当前为只读模式，已保留在本机', status: 409, code: code),
        null => const PeachFailure(offlineMessage, offline: true),
        _ => PeachFailure(
          'Peach 请求失败（HTTP $status）',
          status: status,
          code: code,
          offline: status >= 500,
        ),
      };
    }
  }

  /// 流式读取受字节上限约束的文本响应，防止无 Content-Length 的超大分块响应撑爆内存。
  Future<String?> readBoundedText(
    String path, {
    Map<String, dynamic> params = const {},
    required int maxBytes,
    required String overflowMessage,
  }) async {
    final raw = await read<Object>(
      path,
      params: params,
      type: ResponseType.stream,
    );
    if (raw == null) return null;
    if (raw is String) {
      if (utf8.encode(raw).length > maxBytes) {
        throw PeachFailure(overflowMessage);
      }
      return raw;
    }
    if (raw is ResponseBody) {
      final headerLen = int.tryParse(
        raw.headers[HttpHeaders.contentLengthHeader]?.first ?? '',
      );
      if (headerLen != null && headerLen > maxBytes) {
        unawaited(raw.stream.listen((_) {}).cancel());
        throw PeachFailure(overflowMessage);
      }
      final buffer = BytesBuilder(copy: false);
      final completer = Completer<String>();
      var total = 0;
      late final StreamSubscription<Uint8List> sub;
      sub = raw.stream.listen(
        (chunk) {
          total += chunk.length;
          if (total > maxBytes) {
            unawaited(sub.cancel());
            if (!completer.isCompleted) {
              completer.completeError(PeachFailure(overflowMessage));
            }
            return;
          }
          buffer.add(chunk);
        },
        onError: (Object error, StackTrace stack) {
          if (!completer.isCompleted) {
            completer.completeError(
              error is PeachFailure
                  ? error
                  : const PeachFailure(offlineMessage, offline: true),
              stack,
            );
          }
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.complete(
              utf8.decode(buffer.takeBytes(), allowMalformed: true),
            );
          }
        },
        cancelOnError: true,
      );
      return completer.future;
    }
    return '$raw';
  }

  static const _allowedPostPaths = {
    '/api/play',
    '/api/activity',
    '/api/watch-later',
    '/api/wants',
    '/api/feedback',
    '/api/preference',
  };
  static const _allowedPutPaths = {
    '/api/player/memory',
    '/api/subtitles/memory',
  };

  bool Function() writeGate = () => false;

  static final _subtitleMemoryVideoKey = RegExp(r'^item:[1-9][0-9]*$');

  static bool _isValidSubtitleOffsetKey(String key) =>
      key.isNotEmpty &&
      key.length <= 1024 &&
      (key.startsWith('native:') ||
          key.startsWith('sidecar:') ||
          key.startsWith('file:') ||
          key.startsWith('subtitlecat:'));

  static String _stripBom(String text) =>
      text.startsWith('\uFEFF') ? text.substring(1) : text;

  static String? validateWrite(
    String method,
    String path,
    Object? data, {
    Map<String, dynamic> params = const {},
  }) {
    final body = data is Map ? data : null;
    if (method == 'POST') {
      if (!_allowedPostPaths.contains(path)) {
        return '该写入接口不在 PeachCine 的观影同步范围内';
      }
      if (path == '/api/feedback') {
        if (body == null || body['id'] is! int || (body['id'] as int) <= 0) {
          return '反馈操作缺少有效的作品标识';
        }
        final kind = body['kind'];
        if (kind == 'seen' ||
            kind == 'dislike' ||
            kind == 'o' ||
            kind == 'o-undo') {
          if (body.length != 2 ||
              !body.containsKey('id') ||
              !body.containsKey('kind')) {
            return '该反馈操作包含不允许的字段';
          }
        } else if (kind == 'rate') {
          if (body.length != 3 ||
              !body.containsKey('id') ||
              !body.containsKey('kind') ||
              !body.containsKey('value')) {
            return '该评分操作包含不允许的字段';
          }
          final value = body['value'];
          if (value is! int || value < 0 || value > 100) {
            return '评分值超出有效范围（0–100）';
          }
        } else {
          return '该反馈操作不在 PeachCine 的观影同步范围内';
        }
      }
      if (path == '/api/preference') {
        if (body == null ||
            body.length != 2 ||
            body['id'] is! int ||
            (body['id'] as int) <= 0 ||
            body['liked'] is! bool) {
          return '该偏好操作不在 PeachCine 的观影同步范围内';
        }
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
      if (path == '/api/subtitles/memory') {
        final video = params['video'];
        if (video is! String || !_subtitleMemoryVideoKey.hasMatch(video)) {
          return '字幕记忆 video 参数无效';
        }
        if (body == null || body.isEmpty) {
          return '字幕记忆数据无效';
        }
        const allowedKeys = {'selected', 'track', 'subtitle_offsets'};
        if (body.keys.any((k) => !allowedKeys.contains(k))) {
          return '字幕记忆包含不允许的字段';
        }
        if (body.containsKey('selected')) {
          final selected = body['selected'];
          if (selected != null &&
              (selected is! String ||
                  selected.isEmpty ||
                  selected.length > 1024)) {
            return '字幕选择标识无效';
          }
        }
        if (body.containsKey('track')) {
          final selected = body['selected'];
          if (selected is! String || selected.isEmpty) {
            return '上传字幕轨道时必须指定非空 selected';
          }
          final track = body['track'];
          if (track is! Map ||
              track.length != 3 ||
              !track.containsKey('key') ||
              !track.containsKey('name') ||
              !track.containsKey('text')) {
            return '字幕轨道结构无效';
          }
          final tKey = track['key'];
          final tName = track['name'];
          final tText = track['text'];
          if (tKey is! String ||
              tKey != selected ||
              tName is! String ||
              tName.isEmpty ||
              tName.length > 512 ||
              tText is! String ||
              !_stripBom(tText).startsWith('WEBVTT')) {
            return '字幕轨道内容无效';
          }
        }
        if (body.containsKey('subtitle_offsets')) {
          final offsets = body['subtitle_offsets'];
          if (offsets is! Map) {
            return '字幕偏移结构无效';
          }
          for (final entry in offsets.entries) {
            if (entry.key is! String ||
                !_isValidSubtitleOffsetKey(entry.key as String) ||
                entry.value is! int ||
                (entry.value as int).abs() > 60000) {
              return '字幕偏移值无效';
            }
          }
        }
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

  static bool _isAdditivePost(String method, String path, Json body) {
    if (method != 'POST') return false;
    if (path == '/api/play' || path == '/api/activity') return true;
    if (path == '/api/feedback') {
      final kind = body['kind'];
      return kind == 'o' || kind == 'o-undo';
    }
    return false;
  }

  Future<Json> _sendJson(
    String method,
    String path,
    Json body, {
    Map<String, dynamic> params = const {},
    CancelToken? cancelToken,
  }) async {
    final uri = server.resolve(path);
    final target = params.isEmpty
        ? uri
        : uri.replace(queryParameters: {...uri.queryParameters, ...params});
    final violation = validateWrite(
      method,
      target.path,
      body,
      params: target.queryParameters,
    );
    if (violation != null) {
      throw PeachFailure(violation);
    }
    if (!writeGate()) {
      throw const PeachFailure('Peach 同步已关闭');
    }
    try {
      final response = await _dio.requestUri<Object>(
        target,
        data: body,
        cancelToken: cancelToken,
        options: Options(method: method, contentType: Headers.jsonContentType),
      );
      final value = response.data;
      if (value is! Json) {
        throw const PeachFailure('服务器响应与 Peach API 不匹配', uncertain: true);
      }
      if (_isAdditivePost(method, uri.path, body)) {
        // Verified upstream Peach contract (945ae9b): additive POST endpoints
        // (/api/play, /api/activity, /api/feedback o/o-undo) return HTTP 2xx
        // with {"ok": true, ...} and no error field on confirmed success. Any
        // other 2xx body (including error, ok:false, or contradictory fields)
        // cannot prove the server did not already commit the mutation.
        if (value['ok'] == true && value['error'] == null) {
          return value;
        }
        throw PeachFailure(
          value['error'] != null || value['ok'] == false
              ? 'Peach 未能处理此请求'
              : '服务器响应与 Peach API 不匹配',
          code: _extractErrorCode(value),
          uncertain: true,
        );
      }
      if (value['error'] != null || value['ok'] == false) {
        throw PeachFailure('Peach 未能处理此请求', code: _extractErrorCode(value));
      }
      // Verified upstream Peach contract (945ae9b): all allowed POST endpoints
      // (/api/play, /api/activity, /api/feedback, /api/watch-later, /api/wants)
      // return {"ok": true, ...}. Unexpected JSON objects such as {} must never
      // confirm a write.
      if (method == 'POST' && value['ok'] != true) {
        throw const PeachFailure('服务器响应与 Peach API 不匹配', uncertain: true);
      }
      return value;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        throw const PeachFailure('Peach 同步已取消', uncertain: true);
      }
      if (_isTlsCertificateError(error)) {
        throw const PeachFailure(
          _tlsCertificateMessage,
          offline: true,
          uncertain: false,
        );
      }
      final status = error.response?.statusCode;
      if (status == null) {
        throw PeachFailure(
          offlineMessage,
          offline: true,
          uncertain: !_isProvenPreSendFailure(error),
        );
      }
      throw switch (status) {
        401 => const PeachFailure('Token 无效，请在设置中重新填写', status: 401),
        404 => const PeachFailure('服务端没有找到该资源', status: 404),
        409 => const PeachFailure('Peach 当前为只读模式，已保留在本机', status: 409),
        400 || 403 || 405 || 413 || 415 || 422 => PeachFailure(
          'Peach 同步失败（HTTP $status）',
          status: status,
          code: _extractErrorCode(error.response?.data),
        ),
        _ => PeachFailure(
          'Peach 同步失败（HTTP $status）',
          status: status,
          offline: status >= 500,
          uncertain: true,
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
      throw PeachFailure('Peach 未能处理此请求', code: _extractErrorCode(value));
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
final watchStatsVersionProvider = StateProvider<int>((_) => 0);

final repoProvider = Provider<Repository>((ref) {
  final repo = Repository(
    ref.watch(connectionProvider).value!,
    ref.watch(dbProvider),
    onWatchedChanged: () => ref.read(watchedVersionProvider.notifier).state++,
    onSavedChanged: () => ref.read(savedVersionProvider.notifier).state++,
    onClimaxChanged: () => ref.read(climaxVersionProvider.notifier).state++,
    onWatchStatsChanged: () =>
        ref.read(watchStatsVersionProvider.notifier).state++,
  );
  ref.onDispose(repo.dispose);
  return repo;
});

class Connection extends AsyncNotifier<PeachApi?> {
  static const _storage = FlutterSecureStorage();
  static const altServerSettingKey = 'alt_server_url';
  static const activeTokenKeySetting = 'active_token_key';
  static const lastDisconnectedOriginKey = 'last_disconnected_origin';
  static const lastDisconnectedFingerprintKey = 'last_disconnected_fingerprint';
  static const pendingDeletedTokenKeysSetting = 'pending_deleted_token_keys';
  PeachDatabase get _db => ref.read(dbProvider);
  PeachApi? _current;
  Future<void> _opChain = Future<void>.value();
  int _connectionGen = 0;
  int _tokenSeq = 0;

  String _identityFingerprint(ServerAddress address, String token) =>
      sha256.convert(utf8.encode('${address.canonicalUrl}\n$token')).toString();

  Future<void> _appendPendingDeletedTokenKeysTx(Iterable<String> keys) async {
    final cleaned = keys.map((k) => k.trim()).where((k) => k.isNotEmpty);
    if (cleaned.isEmpty) return;
    final raw = (await _db.setting(pendingDeletedTokenKeysSetting)) ?? '';
    final merged = <String>{};
    if (raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is String && item.trim().isNotEmpty) {
              merged.add(item.trim());
            }
          }
        }
      } catch (_) {}
    }
    merged.addAll(cleaned);
    await _db.setSetting(
      pendingDeletedTokenKeysSetting,
      jsonEncode(merged.toList()),
    );
  }

  Future<void> _removePendingDeletedTokenKeys(Iterable<String> keys) async {
    final toRemove = keys
        .map((k) => k.trim())
        .where((k) => k.isNotEmpty)
        .toSet();
    if (toRemove.isEmpty) return;
    final raw = (await _db.setting(pendingDeletedTokenKeysSetting)) ?? '';
    if (raw.isEmpty) return;
    final remaining = <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        for (final item in decoded) {
          if (item is String) {
            final k = item.trim();
            if (k.isNotEmpty && !toRemove.contains(k)) {
              remaining.add(k);
            }
          }
        }
      }
    } catch (_) {
      return;
    }
    await _db.setSetting(
      pendingDeletedTokenKeysSetting,
      remaining.isEmpty ? '' : jsonEncode(remaining),
    );
  }

  Future<void> _drainPendingTokenDeletions() async {
    final raw = (await _db.setting(pendingDeletedTokenKeysSetting)) ?? '';
    if (raw.isEmpty) return;
    final activeKey = (await _db.setting(activeTokenKeySetting))?.trim() ?? '';
    final keys = <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        for (final item in decoded) {
          if (item is String && item.trim().isNotEmpty) {
            keys.add(item.trim());
          }
        }
      }
    } catch (_) {
      await _db.setSetting(pendingDeletedTokenKeysSetting, '');
      return;
    }
    if (keys.isEmpty) {
      await _db.setSetting(pendingDeletedTokenKeysSetting, '');
      return;
    }
    final remaining = <String>[];
    for (final key in keys) {
      if (key == activeKey) continue;
      try {
        await _storage.delete(key: key);
      } catch (_) {
        remaining.add(key);
      }
    }
    await _db.setSetting(
      pendingDeletedTokenKeysSetting,
      remaining.isEmpty ? '' : jsonEncode(remaining),
    );
  }

  String _legacyKey(ServerAddress address) =>
      'app.peachcine.android.token.${address.display}';

  String _altTokenKey(ServerAddress address) =>
      'app.peachcine.android.alt_token.${address.display}';

  String _versionedTokenKey(ServerAddress address) =>
      'app.peachcine.android.token.${address.display}.${_db.now}.${++_tokenSeq}';

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opChain = _opChain.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  Future<void> _wipeLocalUserStateTx() async {
    await _db.clearCache();
    for (final table in [
      'playback_progress',
      'play_history',
      'play_titles',
      'saved_works',
      'search_history',
      'sync_outbox',
      'asset_climax',
      'asset_watch_stats',
      'asset_feedback',
      'subtitle_cache',
    ]) {
      await _db.customStatement('DELETE FROM $table');
    }
    await _db.customStatement(
      "DELETE FROM settings WHERE key IN ('last_sync_at','sync_readonly_paused') OR key LIKE 'peach_watch_stats_cache%' OR key LIKE 'subtitle.%' OR key LIKE 'subtitle_offset.%'",
    );
    await _db.setSetting('peach_sync', 'false');
  }

  @override
  Future<PeachApi?> build() async {
    ref.onDispose(() => _current?.close());
    await _drainPendingTokenDeletions();
    final row = await _db
        .customSelect('SELECT host, port, scheme FROM server_config WHERE id=1')
        .getSingleOrNull();
    if (row == null) return null;
    final rawScheme = row.read<String>('scheme').trim().toLowerCase();
    final server = ServerAddress(
      row.read<String>('host'),
      row.read<int>('port'),
      scheme: rawScheme == 'https' ? 'https' : 'http',
    );
    final activeKey = (await _db.setting(activeTokenKeySetting))?.trim() ?? '';
    String? token;
    String? effectiveKey;
    if (activeKey.isNotEmpty) {
      token = await _storage.read(key: activeKey);
      if (token != null) effectiveKey = activeKey;
    }
    if (token == null) {
      token = await _storage.read(key: _legacyKey(server));
      if (token != null && activeKey.isEmpty) effectiveKey = null;
    }
    return token == null
        ? null
        : (_current = PeachApi(server, token, connectionId: effectiveKey));
  }

  Future<ServerAddress?> alternateServer() async {
    final raw = (await _db.setting(altServerSettingKey))?.trim() ?? '';
    if (raw.isEmpty) return null;
    try {
      return ServerAddress.parse(raw);
    } catch (_) {
      return null;
    }
  }

  Future<Set<String>> _pendingDeletedTokenKeys() async {
    final raw = (await _db.setting(pendingDeletedTokenKeysSetting)) ?? '';
    if (raw.isEmpty) return const {};
    final keys = <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        for (final item in decoded) {
          if (item is String && item.trim().isNotEmpty) {
            keys.add(item.trim());
          }
        }
      }
    } catch (_) {}
    return keys;
  }

  Future<bool> hasAlternateToken(ServerAddress alt) async {
    final altKey = _altTokenKey(alt);
    if ((await _pendingDeletedTokenKeys()).contains(altKey)) return false;
    final saved = await _storage.read(key: altKey);
    return saved != null && saved.isNotEmpty;
  }

  /// 配置或清除备用地址。每个源必须使用独立凭据，绝不向备用源发送当前连接的 Token。
  Future<void> saveAlternateServer(
    ServerAddress? alt, {
    String? token,
  }) => _serialized(() async {
    final current = _current?.server;
    final prevAlt = await alternateServer();
    if (alt == null) {
      await _db.setSetting(altServerSettingKey, '');
      if (prevAlt != null) {
        await _storage.delete(key: _altTokenKey(prevAlt));
      }
      return;
    }
    if (current != null && alt == current) {
      throw const FormatException('备用地址不能与当前连接地址相同');
    }
    final trimmedToken = token?.trim() ?? '';
    if (trimmedToken.isNotEmpty) {
      await test(alt, trimmedToken);
      final altKey = _altTokenKey(alt);
      await _storage.write(key: altKey, value: trimmedToken);
      // 若同一备用地址的旧 key 曾因删除失败留在待删队列，写入新凭据后必须移出待删队列
      await _removePendingDeletedTokenKeys([altKey]);
    } else {
      final altKey = _altTokenKey(alt);
      final pendingDelete = (await _pendingDeletedTokenKeys()).contains(altKey);
      final existing = pendingDelete ? null : await _storage.read(key: altKey);
      if (existing == null || existing.isEmpty) {
        throw const FormatException('请为备用地址输入独立访问 Token');
      }
    }
    await _db.setSetting(altServerSettingKey, alt.canonicalUrl);
    if (prevAlt != null && prevAlt != alt) {
      await _storage.delete(key: _altTokenKey(prevAlt));
    }
  });

  /// 切换到已配置的备用地址：仅使用备用地址独立保存的 Token，切换时撤销旧写授权并隔离本地状态。
  Future<ServerAddress> switchToAlternateServer() => _serialized(() async {
    final previous = _current;
    if (previous == null) {
      throw const PeachFailure('请先连接 Peach 服务器');
    }
    final alt = await alternateServer();
    if (alt == null) {
      throw const PeachFailure('尚未配置备用地址');
    }
    if (alt == previous.server) {
      throw const PeachFailure('备用地址与当前地址相同');
    }
    final altTokenKey = _altTokenKey(alt);
    final altToken = (await _pendingDeletedTokenKeys()).contains(altTokenKey)
        ? null
        : await _storage.read(key: altTokenKey);
    if (altToken == null || altToken.isEmpty) {
      throw const PeachFailure('备用地址缺少独立 Token，请先点击该项配置');
    }
    final prevActiveKey =
        (await _db.setting(activeTokenKeySetting))?.trim() ?? '';
    final prevToken = prevActiveKey.isNotEmpty
        ? await _storage.read(key: prevActiveKey)
        : await _storage.read(key: _legacyKey(previous.server));

    final startGen = _connectionGen;
    await test(alt, altToken);
    if (startGen != _connectionGen) {
      throw const PeachFailure('连接配置已变更，请重试切换');
    }

    final newActiveKey = _versionedTokenKey(alt);
    await _storage.write(key: newActiveKey, value: altToken);
    if (prevToken != null && prevToken.isNotEmpty) {
      final prevAltKey = _altTokenKey(previous.server);
      await _storage.write(key: prevAltKey, value: prevToken);
      await _removePendingDeletedTokenKeys([prevAltKey]);
    }

    _connectionGen++;
    previous.writeGate = () => false;
    await _db.transaction(() async {
      await _db.customStatement('DELETE FROM image_cache');
      await _wipeLocalUserStateTx();
      await _db.customStatement(
        'INSERT OR REPLACE INTO server_config VALUES (1,?,?,?,?)',
        [alt.host, alt.port, alt.scheme, _db.now],
      );
      await _db.setSetting(activeTokenKeySetting, newActiveKey);
      await _db.setSetting(altServerSettingKey, previous.server.canonicalUrl);
    });
    state = AsyncData(
      _current = PeachApi(alt, altToken, connectionId: newActiveKey),
    );
    previous.close();
    if (prevActiveKey.isNotEmpty && prevActiveKey != newActiveKey) {
      await _storage.delete(key: prevActiveKey);
    }
    await _storage.delete(key: _legacyKey(previous.server));
    return alt;
  });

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

  Future<void> save(
    ServerAddress server,
    String token,
  ) => _serialized(() async {
    final startGen = _connectionGen;
    await test(server, token);
    if (startGen != _connectionGen) {
      throw const PeachFailure('连接配置已变更，请重试保存');
    }
    final previous = _current;
    final config = await _db
        .customSelect('SELECT host, port, scheme FROM server_config WHERE id=1')
        .getSingleOrNull();
    final old = config == null
        ? previous?.server
        : ServerAddress(
            config.read<String>('host'),
            config.read<int>('port'),
            scheme:
                config.read<String>('scheme').trim().toLowerCase() == 'https'
                ? 'https'
                : 'http',
          );
    final prevActiveKey =
        (await _db.setting(activeTokenKeySetting))?.trim() ?? '';
    final lastDisconnectedOrigin =
        (await _db.setting(lastDisconnectedOriginKey))?.trim() ?? '';
    final lastDisconnectedFingerprint =
        (await _db.setting(lastDisconnectedFingerprintKey))?.trim() ?? '';
    final oldToken = prevActiveKey.isNotEmpty
        ? await _storage.read(key: prevActiveKey)
        : (old == null ? null : await _storage.read(key: _legacyKey(old)));
    final changed =
        (old != null && old != server) ||
        (old == null &&
            lastDisconnectedOrigin.isNotEmpty &&
            lastDisconnectedOrigin != server.canonicalUrl);
    // 同地址下只要旧凭据缺失或与新凭据不同（含退出后重连同一地址但 Token 指纹不一致或缺失），即视为身份未确认，必须隔离旧状态与授权
    final disconnectedSameOriginUnverified =
        !changed &&
        old == null &&
        (lastDisconnectedOrigin.isNotEmpty ||
            lastDisconnectedFingerprint.isNotEmpty) &&
        (lastDisconnectedFingerprint.isEmpty ||
            lastDisconnectedFingerprint != _identityFingerprint(server, token));
    final tokenChanged =
        (!changed && old != null && (oldToken == null || oldToken != token)) ||
        disconnectedSameOriginUnverified;
    final prevAlt = await alternateServer();

    // 先将新凭据写入独立版本化 key，由数据库事务原子激活，避免进程中途退出导致新 Token 组合旧授权/旧数据
    final newActiveKey = _versionedTokenKey(server);
    await _storage.write(key: newActiveKey, value: token);

    _connectionGen++;
    if (previous != null && (changed || tokenChanged)) {
      previous.writeGate = () => false;
    }
    final keysToDelete = <String>[
      if (prevActiveKey.isNotEmpty && prevActiveKey != newActiveKey)
        prevActiveKey,
      if (old != null) _legacyKey(old),
      if ((changed || tokenChanged) && prevAlt != null) _altTokenKey(prevAlt),
    ];
    await _db.transaction(() async {
      await _db.customStatement('DELETE FROM image_cache');
      if (changed || tokenChanged) {
        // 切换服务器或同地址换 Token（身份变化/无法确认）时，彻底隔离旧账号的本地用户表、同步授权与备用连接配置
        await _wipeLocalUserStateTx();
        await _db.setSetting(altServerSettingKey, '');
      }
      await _db.customStatement(
        'INSERT OR REPLACE INTO server_config VALUES (1,?,?,?,?)',
        [server.host, server.port, server.scheme, _db.now],
      );
      await _db.setSetting(activeTokenKeySetting, newActiveKey);
      await _db.setSetting(lastDisconnectedOriginKey, '');
      await _db.setSetting(lastDisconnectedFingerprintKey, '');
      await _appendPendingDeletedTokenKeysTx(keysToDelete);
    });
    state = AsyncData(
      _current = PeachApi(server, token, connectionId: newActiveKey),
    );
    previous?.close();
    await _drainPendingTokenDeletions();
  });

  /// 断开当前服务器连接并清除当前登录凭据；可选是否一并清空本机缓存、观影历史与备用地址。
  Future<void> disconnect({
    bool clearLocalData = false,
  }) => _serialized(() async {
    final previous = _current;
    final config = await _db
        .customSelect('SELECT host, port, scheme FROM server_config WHERE id=1')
        .getSingleOrNull();
    final activeServer =
        previous?.server ??
        (config == null
            ? null
            : ServerAddress(
                config.read<String>('host'),
                config.read<int>('port'),
                scheme:
                    config.read<String>('scheme').trim().toLowerCase() ==
                        'https'
                    ? 'https'
                    : 'http',
              ));
    final prevActiveKey =
        (await _db.setting(activeTokenKeySetting))?.trim() ?? '';
    final prevAlt = await alternateServer();
    String? activeToken;
    if (!clearLocalData && activeServer != null) {
      try {
        activeToken = prevActiveKey.isNotEmpty
            ? await _storage.read(key: prevActiveKey)
            : await _storage.read(key: _legacyKey(activeServer));
      } catch (_) {
        activeToken = null;
      }
    }

    final keysToDelete = <String>[
      if (prevActiveKey.isNotEmpty) prevActiveKey,
      if (activeServer != null) _legacyKey(activeServer),
      if (clearLocalData && prevAlt != null) _altTokenKey(prevAlt),
    ];

    _connectionGen++;
    if (previous != null) {
      previous.writeGate = () => false;
    }
    await _db.transaction(() async {
      await _db.customStatement('DELETE FROM server_config WHERE id=1');
      await _db.setSetting(activeTokenKeySetting, '');
      await _db.setSetting('peach_sync', 'false');
      // 无论是否清空本机历史，退出时一律清空待同步队列与只读熔断，防止跨会话误写入
      await _db.customStatement('DELETE FROM sync_outbox');
      await _db.customStatement(
        "DELETE FROM settings WHERE key IN ('last_sync_at','sync_readonly_paused')",
      );
      if (clearLocalData) {
        await _db.customStatement('DELETE FROM image_cache');
        await _wipeLocalUserStateTx();
        await _db.setSetting(altServerSettingKey, '');
        await _db.setSetting(lastDisconnectedOriginKey, '');
        await _db.setSetting(lastDisconnectedFingerprintKey, '');
      } else if (activeServer != null) {
        await _db.setSetting(
          lastDisconnectedOriginKey,
          activeServer.canonicalUrl,
        );
        await _db.setSetting(
          lastDisconnectedFingerprintKey,
          activeToken != null && activeToken.isNotEmpty
              ? _identityFingerprint(activeServer, activeToken)
              : '',
        );
      }
      await _appendPendingDeletedTokenKeysTx(keysToDelete);
    });
    _current = null;
    state = const AsyncData(null);
    previous?.close();
    await _drainPendingTokenDeletions();
  });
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
    this.pulledWatchStats = 0,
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
      pulledWatchStats,
      pushedPlays,
      failedWrites;
  final bool readOnly;

  int get pulledTotal =>
      pulledWatched +
      pulledLater +
      pulledWants +
      pulledProgress +
      pulledClimax +
      pulledWatchStats;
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
    this.onWatchStatsChanged,
  }) {
    api.writeGate = () =>
        !_disposed &&
        (_syncEnabledCache ?? false) &&
        (!_serverReadOnly || _isActiveManualProbe());
  }
  final PeachApi api;
  final PeachDatabase db;
  final void Function()? onWatchedChanged;
  final void Function()? onSavedChanged;
  final void Function()? onClimaxChanged;
  final void Function()? onWatchStatsChanged;

  static const _maxCachedImages = 120;
  static const _maxMissingImages = 500;
  static const _missingImageTtl = Duration(minutes: 5);
  final LinkedHashMap<String, Uint8List> _imageCache = LinkedHashMap();
  final Map<String, Future<Uint8List?>> _pendingImages = {};
  final LinkedHashMap<String, DateTime> _missingImages = LinkedHashMap();
  int progressVersion = 0;

  bool _disposed = false;
  bool? _syncEnabledCache;
  static final _manualProbeZoneKey = Object();
  bool _serverReadOnly = false;
  bool _readOnlyProbeAllowed = false;
  int _manualProbeGen = 0;

  bool _isActiveManualProbe() {
    if (!_readOnlyProbeAllowed) return false;
    final token = Zone.current[_manualProbeZoneKey];
    return token is int && token == _manualProbeGen;
  }

  bool get _writesPausedByReadOnly =>
      _serverReadOnly && !_isActiveManualProbe();
  int _remoteWatchFetchSeq = 0;
  final Map<int, int> _appliedRemotePlaySeq = {};
  final Map<int, int> _appliedRemoteActivitySeq = {};
  final Map<int, int> _appliedRemoteOSeq = {};
  final Set<int> _inFlightProgressAssetIds = {};
  String get _serverKey => api.server.display;
  String get _watchStatsCacheKey => 'peach_watch_stats_cache.$_serverKey';
  bool _isStaleRemotePlay(int id, int fetchSeq) =>
      (_appliedRemotePlaySeq[id] ?? 0) > fetchSeq;
  bool _isStaleRemoteActivity(int id, int fetchSeq) =>
      (_appliedRemoteActivitySeq[id] ?? 0) > fetchSeq;
  bool _isStaleRemoteO(int id, int fetchSeq) =>
      (_appliedRemoteOSeq[id] ?? 0) > fetchSeq;
  bool _matchesServerOutbox(Json payload) {
    final sk = string(payload['server_key']);
    return sk.isEmpty || sk == _serverKey;
  }

  Future<bool> _isActiveServerTx() async {
    if (_disposed) return false;
    final row = await db
        .customSelect('SELECT host, port, scheme FROM server_config WHERE id=1')
        .getSingleOrNull();
    final activeRow = await db
        .customSelect("SELECT value FROM settings WHERE key='active_token_key'")
        .getSingleOrNull();
    final boundId = api.connectionId?.trim() ?? '';
    if (row == null) {
      // 若曾通过 Connection 建立过真实会话（含退出后 active_token_key 被清空），无配置行时一律拒绝旧会话落库
      if (boundId.isNotEmpty || activeRow != null) return false;
      return true;
    }
    final rowScheme = row.read<String>('scheme').trim().toLowerCase();
    final normScheme = rowScheme == 'https' ? 'https' : 'http';
    if (row.read<String>('host') != api.server.host ||
        row.read<int>('port') != api.server.port ||
        normScheme != api.server.scheme) {
      return false;
    }
    final activeKey = activeRow?.read<String>('value').trim() ?? '';
    if (activeKey != boundId) return false;
    return true;
  }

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
    final roPaused = (await db.setting('sync_readonly_paused')) == 'true';
    if (_disposed) return false;
    if (roPaused) _serverReadOnly = true;
    return _syncEnabledCache ??= loaded;
  }

  Future<void> setSyncEnabled(bool enabled) async {
    var committed = false;
    var roPaused = false;
    await db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      roPaused = (await db.setting('sync_readonly_paused')) == 'true';
      if (!enabled) {
        await db.setSetting('last_sync_at', '');
      }
      await db.setSetting('peach_sync', '$enabled');
      committed = true;
    });
    if (!committed || _disposed) return;
    _syncEnabledCache = enabled;
    _syncEpoch++;
    if (enabled) {
      // 仅开关切换不解除服务端 409 只读熔断，须由手动同步探活成功后再恢复
      _serverReadOnly = roPaused;
    } else {
      _syncCancelToken?.cancel('sync_disabled');
      _syncCancelToken = null;
    }
  }

  void _clearServerReadOnly() {
    if (!_serverReadOnly) return;
    _serverReadOnly = false;
    _readOnlyProbeAllowed = false;
    unawaited(
      db.setSetting('sync_readonly_paused', 'false').catchError((Object _) {}),
    );
  }

  void _latchServerReadOnly() {
    if (_serverReadOnly) return;
    _serverReadOnly = true;
    unawaited(
      db.setSetting('sync_readonly_paused', 'true').catchError((Object _) {}),
    );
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
      if (_disposed) return CatalogPage(data);
      final page = CatalogPage(data);
      await db.transaction(() async {
        if (!await _isActiveServerTx()) return;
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
    final fetchSeq = ++_remoteWatchFetchSeq;
    try {
      final data = await api.json('/api/item', {'id': '$id'});
      if (_disposed) {
        final asset = Asset.fromJson(data);
        return (detail: AssetDetail(asset, data), cached: false);
      }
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
        'o_count': (_itemCounterInt(data, 'o_count') ?? 0).clamp(0, 1 << 30),
        if (data.containsKey('liked')) 'liked': flag(data['liked']),
        if (data.containsKey('feedback')) 'feedback': string(data['feedback']),
        if (data.containsKey('rating'))
          'rating': (integer(data['rating']) ?? 0).clamp(0, 100),
        if (_itemCounterInt(data, 'play_count') != null)
          'play_count': _itemCounterInt(data, 'play_count'),
        if (_itemCounterDouble(data, 'play_seconds') != null)
          'play_seconds': _itemCounterDouble(data, 'play_seconds'),
        if (_itemCounterInt(data, 'seek_count') != null)
          'seek_count': _itemCounterInt(data, 'seek_count'),
        if (_ratioDouble(data['max_reached']) != null)
          'max_reached': _ratioDouble(data['max_reached']),
        if (_ratioDouble(data['leave_ratio']) != null)
          'leave_ratio': _ratioDouble(data['leave_ratio']),
      };
      await db.customStatement(
        'INSERT OR REPLACE INTO item_detail_cache VALUES (?,?,?)',
        [id, jsonEncode(sanitized), db.now],
      );
      if (await isSyncEnabled()) {
        await _mirrorDetailState(id, asset, data, startRev, fetchSeq);
      } else {
        if (data.containsKey('o_count')) {
          await _seedClimaxIfAbsent(
            id,
            integer(data['o_count']) ?? 0,
            startRev,
          );
        }
        await _seedFeedbackIfAbsent(id, data, startRev, fetchSeq);
        await _seedWatchStatsIfAbsent(id, asset, data, startRev, fetchSeq);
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

  Future<
    ({int positionMs, int updatedAt, bool finished, bool checkpointFinished})?
  >
  localProgress(int id) async {
    await progressSaved;
    final row = await db
        .customSelect(
          'SELECT position_ms, updated_at, finished, checkpoint_finished FROM playback_progress WHERE asset_id=?',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    if (row == null) return null;
    return (
      positionMs: row.read<int>('position_ms'),
      updatedAt: row.read<int>('updated_at'),
      finished: row.read<int>('finished') == 1,
      checkpointFinished: row.read<int>('checkpoint_finished') == 1,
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
    if (_disposed) return;
    final syncOn = await isSyncEnabled();
    if (_disposed) return;
    final now = db.now;
    _markMutated('play', '$id');
    var written = false;
    await db.transaction(() async {
      if (!await _isActiveServerTx()) return;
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
      await db.customStatement(
        '''
        INSERT INTO asset_watch_stats
          (server_key, asset_id, local_play_count, last_played_at, updated_at)
        VALUES (?,?,?,?,?)
        ON CONFLICT(server_key, asset_id) DO UPDATE SET
          local_play_count = asset_watch_stats.local_play_count + excluded.local_play_count,
          last_played_at = MAX(asset_watch_stats.last_played_at, excluded.last_played_at),
          updated_at = excluded.updated_at
        ''',
        [_serverKey, id, syncOn ? 0 : 1, now, now],
      );
      if (syncOn) {
        final prev = await _readOutbox('play', '$id');
        final count = (integer(prev?.payload['count']) ?? 0) + 1;
        final ambCount = integer(prev?.payload['ambiguous_count']) ?? 0;
        final ambBase = integer(prev?.payload['ambiguous_base_plays']);
        await _upsertOutbox('play', '$id', {
          'count': count,
          if (ambCount > 0) 'ambiguous_count': ambCount,
          if (ambCount > 0 && ambBase != null) 'ambiguous_base_plays': ambBase,
        }, now);
      }
      written = true;
    });
    if (!written || _disposed) return;
    onWatchStatsChanged?.call();
    if (syncOn) {
      unawaited(_flushEntity('play', '$id'));
    }
  }

  Future<void> savePosition(
    int id,
    int position,
    int duration,
    bool finished, {
    bool ended = false,
    bool syncRemote = false,
    int deltaMs = 0,
    int seeks = 0,
  }) {
    if (_disposed) return Future<void>.value();
    final now = db.now;
    final safeDeltaMs = deltaMs > 0 ? deltaMs : 0;
    final safeSeeks = seeks > 0 ? seeks : 0;
    final durSec = duration > 0 ? duration / 1000.0 : 0.0;
    final ratio = ended
        ? 1.0
        : (duration > 0 ? (position / duration).clamp(0.0, 1.0) : null);
    _markMutated('progress', '$id');
    if (finished) _markMutated('watched', '$id');
    var written = false;
    var shouldFlushProgress = false;
    var shouldFlushWatched = false;
    final write = db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      final syncOn = await isSyncEnabled();
      if (_disposed) return;
      final prevOutbox = syncOn ? await _readOutbox('progress', '$id') : null;
      final checkpointNow = (prevOutbox != null && now <= prevOutbox.updatedAt)
          ? prevOutbox.updatedAt + 1
          : now;
      await db.customStatement(
        '''
        INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, checkpoint_finished, updated_at)
        VALUES (?,?,?,?,?,?)
        ON CONFLICT(asset_id) DO UPDATE SET
          position_ms = excluded.position_ms,
          duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE playback_progress.duration_ms END,
          finished = CASE WHEN excluded.finished = 1 THEN 1 ELSE playback_progress.finished END,
          checkpoint_finished = excluded.checkpoint_finished,
          updated_at = excluded.updated_at
        ''',
        [
          id,
          position,
          duration,
          finished ? 1 : 0,
          finished ? 1 : 0,
          checkpointNow,
        ],
      );
      await db.customStatement(
        '''
        INSERT INTO asset_watch_stats
          (server_key, asset_id, local_play_seconds, local_seek_count,
           local_max_reached, local_leave_ratio, duration_seconds, last_played_at, updated_at)
        VALUES (?,?,?,?,?,?,?,?,?)
        ON CONFLICT(server_key, asset_id) DO UPDATE SET
          local_play_seconds = asset_watch_stats.local_play_seconds + excluded.local_play_seconds,
          local_seek_count = asset_watch_stats.local_seek_count + excluded.local_seek_count,
          local_max_reached = MAX(asset_watch_stats.local_max_reached, excluded.local_max_reached),
          local_leave_ratio = COALESCE(excluded.local_leave_ratio, asset_watch_stats.local_leave_ratio),
          duration_seconds = CASE
            WHEN excluded.duration_seconds > 0 THEN excluded.duration_seconds
            ELSE asset_watch_stats.duration_seconds
          END,
          last_played_at = MAX(asset_watch_stats.last_played_at, excluded.last_played_at),
          updated_at = excluded.updated_at
        ''',
        [
          _serverKey,
          id,
          syncOn ? 0.0 : safeDeltaMs / 1000.0,
          syncOn ? 0 : safeSeeks,
          syncOn ? 0.0 : (ratio ?? 0.0),
          syncOn ? null : ratio,
          durSec,
          checkpointNow,
          checkpointNow,
        ],
      );
      if (syncOn &&
          (syncRemote ||
              safeDeltaMs > 0 ||
              safeSeeks > 0 ||
              prevOutbox != null)) {
        final prev = prevOutbox;
        final prevDelta = integer(prev?.payload['delta_ms']) ?? 0;
        final prevSeeks = integer(prev?.payload['seeks']) ?? 0;
        final prevAmbDelta = integer(prev?.payload['ambiguous_delta_ms']) ?? 0;
        final prevAmbSeeks = integer(prev?.payload['ambiguous_seeks']) ?? 0;
        final prevAmbBaseSecs = prev?.payload['ambiguous_base_secs'];
        final prevAmbBaseSeeks = integer(prev?.payload['ambiguous_base_seeks']);
        final prevFinished = flag(prev?.payload['finished']);
        final prevEnded = flag(prev?.payload['ended']);
        await _upsertOutbox('progress', '$id', {
          'position_ms': position,
          'duration_ms': duration,
          'checkpoint_finished': finished,
          'finished': prevFinished || finished,
          'ended': prevEnded || ended,
          'delta_ms': prevDelta + safeDeltaMs,
          'seeks': prevSeeks + safeSeeks,
          if (prevAmbDelta > 0) 'ambiguous_delta_ms': prevAmbDelta,
          if (prevAmbSeeks > 0) 'ambiguous_seeks': prevAmbSeeks,
          if ((prevAmbDelta > 0 || prevAmbSeeks > 0) && prevAmbBaseSecs is num)
            'ambiguous_base_secs': prevAmbBaseSecs.toDouble(),
          if ((prevAmbDelta > 0 || prevAmbSeeks > 0) &&
              prevAmbBaseSeeks != null)
            'ambiguous_base_seeks': prevAmbBaseSeeks,
        }, checkpointNow);
        if (finished) {
          await db.customStatement(
            'UPDATE asset_feedback SET disliked=0, updated_at=? WHERE server_key=? AND asset_id=? AND disliked=1',
            [checkpointNow, _serverKey, id],
          );
          await db.customStatement(
            'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
            ['dislike', '$id'],
          );
        }
        if (syncRemote) {
          shouldFlushProgress = true;
          if (finished) {
            await _upsertOutbox('watched', '$id', {
              'watched': true,
              'feedback': 'seen',
            }, checkpointNow);
            shouldFlushWatched = true;
          }
        }
      } else if (finished) {
        await db.customStatement(
          'UPDATE asset_feedback SET disliked=0, updated_at=? WHERE server_key=? AND asset_id=? AND disliked=1',
          [checkpointNow, _serverKey, id],
        );
        await db.customStatement(
          'DELETE FROM sync_outbox WHERE domain IN (?,?) AND entity_key=?',
          ['watched', 'dislike', '$id'],
        );
      }
      written = true;
    });
    progressVersion++;
    progressSaved = write
        .then((_) {
          if (!written || _disposed) return;
          if (finished) onWatchedChanged?.call();
          if (safeDeltaMs > 0 || safeSeeks > 0 || finished || ended) {
            onWatchStatsChanged?.call();
          }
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

  Future<AssetWatchStats?> assetWatchStats(int id) async {
    await progressSaved;
    final row = await db
        .customSelect(
          '''
          SELECT asset_id, remote_play_count, remote_play_seconds, remote_seek_count,
                 remote_max_reached, remote_leave_ratio,
                 local_play_count, local_play_seconds, local_seek_count,
                 local_max_reached, local_leave_ratio,
                 duration_seconds, last_played_at, updated_at
          FROM asset_watch_stats
          WHERE server_key=? AND asset_id=?
          ''',
          variables: [Variable(_serverKey), Variable(id)],
        )
        .getSingleOrNull();
    final playOutbox = await _readOutbox('play', '$id');
    final progressOutbox = await _readOutbox('progress', '$id');
    final pendingPlays =
        (integer(playOutbox?.payload['count']) ?? 0) +
        (integer(playOutbox?.payload['ambiguous_count']) ?? 0);
    final pendingDeltaMs =
        (integer(progressOutbox?.payload['delta_ms']) ?? 0) +
        (integer(progressOutbox?.payload['ambiguous_delta_ms']) ?? 0);
    final pendingSeeks =
        (integer(progressOutbox?.payload['seeks']) ?? 0) +
        (integer(progressOutbox?.payload['ambiguous_seeks']) ?? 0);
    double? pendingRatio;
    if (progressOutbox != null) {
      final pEnded = flag(progressOutbox.payload['ended']);
      final pPos = integer(progressOutbox.payload['position_ms']) ?? 0;
      final pDur = integer(progressOutbox.payload['duration_ms']) ?? 0;
      if (pEnded) {
        pendingRatio = 1.0;
      } else if (pDur > 0) {
        pendingRatio = (pPos / pDur).clamp(0.0, 1.0);
      }
    }
    if (row == null &&
        pendingPlays == 0 &&
        pendingDeltaMs == 0 &&
        pendingSeeks == 0 &&
        pendingRatio == null) {
      return null;
    }
    final remotePlays = row?.read<int>('remote_play_count') ?? 0;
    final remoteSecs = row?.read<double>('remote_play_seconds') ?? 0.0;
    final remoteSeeks = row?.read<int>('remote_seek_count') ?? 0;
    final remoteMax = row?.read<double>('remote_max_reached') ?? 0.0;
    final remoteLeave = row?.readNullable<double>('remote_leave_ratio');
    final localPlays = row?.read<int>('local_play_count') ?? 0;
    final localSecs = row?.read<double>('local_play_seconds') ?? 0.0;
    final localSeeks = row?.read<int>('local_seek_count') ?? 0;
    final localMax = row?.read<double>('local_max_reached') ?? 0.0;
    final localLeave = row?.readNullable<double>('local_leave_ratio');
    var maxReached = remoteMax > localMax ? remoteMax : localMax;
    if (pendingRatio != null && pendingRatio > maxReached) {
      maxReached = pendingRatio;
    }
    final stats = AssetWatchStats(
      assetId: id,
      playCount: remotePlays + localPlays + pendingPlays,
      playSeconds: remoteSecs + localSecs + (pendingDeltaMs / 1000.0),
      seekCount: remoteSeeks + localSeeks + pendingSeeks,
      maxReached: maxReached,
      leaveRatio: pendingRatio ?? remoteLeave ?? localLeave,
      durationSeconds: row?.read<double>('duration_seconds') ?? 0.0,
      lastPlayedAt: row?.read<int>('last_played_at') ?? 0,
      updatedAt: row?.read<int>('updated_at') ?? 0,
    );
    return stats.hasData ? stats : null;
  }

  Future<LocalWatchSummary> localWatchSummary() async {
    await progressSaved;
    return db.transaction(() async {
      final playOutboxRows = await db
          .customSelect(
            "SELECT entity_key, payload FROM sync_outbox WHERE domain='play'",
          )
          .get();
      final pendingPlaysById = <int, int>{};
      for (final r in playOutboxRows) {
        final id = int.tryParse(r.read<String>('entity_key'));
        if (id == null) continue;
        try {
          final payload = object(jsonDecode(r.read<String>('payload')));
          if (!_matchesServerOutbox(payload)) continue;
          final count =
              (integer(payload['count']) ?? 0) +
              (integer(payload['ambiguous_count']) ?? 0);
          if (count > 0) pendingPlaysById[id] = count;
        } catch (_) {}
      }
      final progressOutboxRows = await db
          .customSelect(
            "SELECT entity_key, payload FROM sync_outbox WHERE domain='progress'",
          )
          .get();
      final pendingDeltaById = <int, int>{};
      final unsentDeltaById = <int, int>{};
      final pendingSeeksById = <int, int>{};
      final pendingRatioById = <int, double>{};
      var totalUnsentMs = 0;
      for (final r in progressOutboxRows) {
        final id = int.tryParse(r.read<String>('entity_key'));
        if (id == null) continue;
        try {
          final payload = object(jsonDecode(r.read<String>('payload')));
          if (!_matchesServerOutbox(payload)) continue;
          final rawUnsentMs = integer(payload['delta_ms']) ?? 0;
          final ambDeltaMs = integer(payload['ambiguous_delta_ms']) ?? 0;
          final deltaMs = rawUnsentMs + ambDeltaMs;
          final seeks =
              (integer(payload['seeks']) ?? 0) +
              (integer(payload['ambiguous_seeks']) ?? 0);
          if (deltaMs > 0) {
            pendingDeltaById[id] = deltaMs;
          }
          if (rawUnsentMs > 0 && !_inFlightProgressAssetIds.contains(id)) {
            unsentDeltaById[id] = rawUnsentMs;
            totalUnsentMs += rawUnsentMs;
          }
          if (seeks > 0) pendingSeeksById[id] = seeks;
          final pEnded = flag(payload['ended']);
          final pPos = integer(payload['position_ms']) ?? 0;
          final pDur = integer(payload['duration_ms']) ?? 0;
          if (pEnded) {
            pendingRatioById[id] = 1.0;
          } else if (pDur > 0) {
            pendingRatioById[id] = (pPos / pDur).clamp(0.0, 1.0);
          }
        } catch (_) {}
      }

      final rows = await db
          .customSelect(
            '''
            SELECT
              w.asset_id,
              w.remote_play_count,
              w.remote_play_seconds,
              w.remote_seek_count,
              w.remote_max_reached,
              w.local_play_count,
              w.local_play_seconds,
              w.local_seek_count,
              w.local_max_reached,
              w.duration_seconds,
              w.last_played_at,
              w.updated_at,
              COALESCE(l.title, t.title, '作品 ' || w.asset_id) AS title,
              l.code,
              l.cover_code,
              COALESCE(l.has_cover, 0) AS has_cover,
              COALESCE(c.count, 0) AS o_count
            FROM asset_watch_stats w
            LEFT JOIN library_cache l ON l.asset_id = w.asset_id
            LEFT JOIN play_titles t ON t.asset_id = w.asset_id
            LEFT JOIN asset_climax c ON c.asset_id = w.asset_id
            WHERE w.server_key=?
            ORDER BY w.last_played_at DESC, w.updated_at DESC
            ''',
            variables: [Variable(_serverKey)],
          )
          .get();

      var playedCount = 0;
      var totalPlaySeconds = 0.0;
      var confirmedTotalPlaySeconds = 0.0;
      var localOnlyPlaySeconds = 0.0;
      var totalSeekCount = 0;
      var skimmedCount = 0;
      final replayBuckets = <int, int>{};
      final recent = <LocalRecentWatchItem>[];
      final seenIds = <int>{};

      for (final row in rows) {
        final id = row.read<int>('asset_id');
        seenIds.add(id);
        final plays =
            row.read<int>('remote_play_count') +
            row.read<int>('local_play_count') +
            (pendingPlaysById[id] ?? 0);
        final remoteSecs = row.read<double>('remote_play_seconds');
        final localOnlySecs = row.read<double>('local_play_seconds');
        final unsentSecs = (unsentDeltaById[id] ?? 0) / 1000.0;
        final secs =
            remoteSecs + localOnlySecs + ((pendingDeltaById[id] ?? 0) / 1000.0);
        final confirmedSecs = remoteSecs + localOnlySecs + unsentSecs;
        final seeks =
            row.read<int>('remote_seek_count') +
            row.read<int>('local_seek_count') +
            (pendingSeeksById[id] ?? 0);
        final remoteMax = row.read<double>('remote_max_reached');
        final localMax = row.read<double>('local_max_reached');
        final pendingRatio = pendingRatioById[id] ?? 0.0;
        var maxReached = remoteMax > localMax ? remoteMax : localMax;
        if (pendingRatio > maxReached) maxReached = pendingRatio;
        final durSec = row.read<double>('duration_seconds');
        if (plays <= 0 && secs <= 0 && maxReached <= 0 && seeks <= 0) {
          continue;
        }
        playedCount++;
        totalPlaySeconds += secs;
        confirmedTotalPlaySeconds += confirmedSecs;
        localOnlyPlaySeconds += localOnlySecs;
        totalSeekCount += seeks;
        if (durSec > 0 &&
            secs > 0 &&
            maxReached > 0.6 &&
            (secs / durSec) < (maxReached - 0.25)) {
          skimmedCount++;
        }
        if (plays > 0) {
          replayBuckets[plays] = (replayBuckets[plays] ?? 0) + 1;
        }
        if (recent.length < 12) {
          final hasCover = row.read<int>('has_cover') == 1;
          final coverKey =
              (row.readNullable<String>('cover_code') ??
                      row.readNullable<String>('code'))
                  ?.trim();
          final coverPath = hasCover && coverKey != null && coverKey.isNotEmpty
              ? Uri(
                  path: '/cover',
                  queryParameters: {'code': coverKey, 'thumb': '2'},
                ).toString()
              : null;
          recent.add(
            LocalRecentWatchItem(
              assetId: id,
              title: row.read<String>('title'),
              code: row.readNullable<String>('code'),
              coverPath: coverPath,
              playCount: plays,
              playSeconds: secs,
              remotePlaySeconds: remoteSecs,
              localOnlyPlaySeconds: localOnlySecs,
              unsentPlaySeconds: unsentSecs,
              durationSeconds: durSec,
              maxReached: maxReached,
              seekCount: seeks,
              oCount: row.read<int>('o_count'),
              lastPlayedAt: row.read<int>('last_played_at'),
            ),
          );
        }
      }

      for (final id in {
        ...pendingPlaysById.keys,
        ...pendingDeltaById.keys,
        ...pendingSeeksById.keys,
      }) {
        if (seenIds.contains(id)) continue;
        final plays = pendingPlaysById[id] ?? 0;
        final secs = (pendingDeltaById[id] ?? 0) / 1000.0;
        final unsentSecs = (unsentDeltaById[id] ?? 0) / 1000.0;
        final seeks = pendingSeeksById[id] ?? 0;
        if (plays <= 0 && secs <= 0 && seeks <= 0) continue;
        playedCount++;
        totalPlaySeconds += secs;
        confirmedTotalPlaySeconds += unsentSecs;
        totalSeekCount += seeks;
        if (plays > 0) {
          replayBuckets[plays] = (replayBuckets[plays] ?? 0) + 1;
        }
      }

      final watchedRow = await db
          .customSelect(
            'SELECT COUNT(*) AS n FROM playback_progress WHERE finished=1',
          )
          .getSingle();
      final climaxRow = await db
          .customSelect('SELECT COALESCE(SUM(count), 0) AS n FROM asset_climax')
          .getSingle();
      final sortedReplayKeys = replayBuckets.keys.toList()..sort();
      return LocalWatchSummary(
        playedCount: playedCount,
        watchedCount: watchedRow.read<int>('n'),
        totalPlaySeconds: totalPlaySeconds,
        confirmedTotalPlaySeconds: confirmedTotalPlaySeconds,
        localOnlyPlaySeconds: localOnlyPlaySeconds,
        unsentPlaySeconds: totalUnsentMs / 1000.0,
        totalSeekCount: totalSeekCount,
        totalClimaxCount: climaxRow.read<int>('n'),
        skimmedCount: skimmedCount,
        recent: recent,
        replays: [
          for (final k in sortedReplayKeys)
            (plays: k, count: replayBuckets[k]!),
        ],
      );
    });
  }

  Future<Json?> cachedRemoteWatchStats() async {
    final raw = await db.setting(_watchStatsCacheKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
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
    if (_disposed) return;
    final syncOn = syncRemote && await isSyncEnabled();
    final epoch = _syncEpoch;
    if (_disposed) return;
    final now = db.now;
    _markMutated('watched', '$id');
    var written = false;
    final write = db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      await _writeWatchedStatement(id, watched, duration: duration, now: now);
      if (watched) {
        await db.customStatement(
          'UPDATE asset_feedback SET disliked=0, updated_at=? WHERE server_key=? AND asset_id=? AND disliked=1',
          [now, _serverKey, id],
        );
      }
      await db.customStatement(
        'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
        ['dislike', '$id'],
      );
      if (syncOn) {
        await _upsertOutbox('watched', '$id', {
          'watched': watched,
          'feedback': watched ? 'seen' : 'none',
        }, now);
      } else {
        await db.customStatement(
          'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
          ['watched', '$id'],
        );
      }
      written = true;
    });
    progressVersion++;
    progressSaved = write.catchError((Object _) {});
    await write;
    if (!written || _disposed) return;
    onWatchedChanged?.call();
    if (syncOn) {
      unawaited(_flushEntity('watched', '$id', requiredEpoch: epoch));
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
          INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, checkpoint_finished, updated_at)
          VALUES (?,0,?,1,1,?)
          ON CONFLICT(asset_id) DO UPDATE SET
            duration_ms = CASE WHEN playback_progress.duration_ms > 0 THEN playback_progress.duration_ms ELSE excluded.duration_ms END,
            finished = 1,
            updated_at = excluded.updated_at
          ''',
          [id, duration, now],
        )
      : db.customStatement(
          'UPDATE playback_progress SET finished=0, checkpoint_finished=0, updated_at=? WHERE asset_id=?',
          [now, id],
        );

  static final _subtitleIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,1600}$');
  static const _subtitleLanguages = {'zh', 'en'};

  static PeachFailure _mapSubtitleFailure(PeachFailure error) {
    if (error.status == 404) {
      return const PeachFailure(
        '当前 Peach 服务端暂不支持在线字幕搜索，请升级服务端后重试',
        status: 404,
      );
    }
    return switch (error.code) {
      'errors.subtitleSearch.unreachable' => const PeachFailure(
        '无法连接在线字幕源，请检查 Peach 服务端网络或代理设置',
      ),
      'errors.subtitleSearch.queryInvalid' => const PeachFailure(
        '请输入 3～200 个字符的关键词（如番号或片名）',
      ),
      'errors.subtitleSearch.searchPageMissing' => const PeachFailure(
        '在线字幕源页面结构异常，请稍后重试',
      ),
      'errors.subtitleSearch.fileMissing' => const PeachFailure(
        '该字幕文件暂不可用，请尝试其他结果',
      ),
      'errors.subtitleSearch.noTimeline' => const PeachFailure(
        '该字幕缺少有效时间轴，无法加载',
      ),
      'errors.subtitleSearch.fileTooLarge' ||
      'errors.subtitleSearch.responseTooLarge' => const PeachFailure(
        '字幕文件过大，无法加载',
      ),
      'errors.subtitleSearch.formatUnsupported' => const PeachFailure(
        '暂不支持该字幕格式',
      ),
      'errors.subtitleSearch.idInvalid' ||
      'errors.subtitleSearch.urlUnsupported' => const PeachFailure(
        '在线字幕地址无效，请重新搜索',
      ),
      _ => error,
    };
  }

  static PeachFailure _mapOnlineCatalogFailure(PeachFailure error) {
    if (error.status == 404) {
      return const PeachFailure(
        '当前 Peach 服务端暂不支持在线作品目录，请升级服务端后重试',
        status: 404,
      );
    }
    return switch (error.code) {
      'api.feeds.catalogUnavailable' => const PeachFailure(
        '在线作品目录暂时无法访问，请检查 Peach 服务端网络或代理设置',
      ),
      'errors.feeds.dmmActressIdDigits' => const PeachFailure('出演者标识无效'),
      _ => error,
    };
  }

  static bool _isGenericNotFoundMessage(String message) =>
      message.isEmpty || message == '服务端没有找到该资源' || message.startsWith('HTTP ');

  static PeachFailure _mapJavDetailFailure(PeachFailure error) {
    if (error.status == 404) {
      if (!_isGenericNotFoundMessage(error.message)) {
        return error;
      }
      return const PeachFailure('未找到该作品的在线详情，或当前服务端未开启该接口', status: 404);
    }
    return error;
  }

  /// 读取 Peach 服务端已关注的女优（来自只读 `GET /api/feeds` 订阅源清单）。
  /// 同名去重时优先保留带有效 `entityId` 的记录。
  Future<List<FollowedActress>> followedActresses() async {
    if (_disposed || !await _isActiveServerTx()) return const [];
    try {
      final data = await api.json('/api/feeds');
      if (_disposed || !await _isActiveServerTx()) return const [];
      final candidates = <FollowedActress>[];
      for (final row in objects(data['sources'])) {
        final item = FollowedActress.fromJson(row);
        if (item.name.isEmpty || !item.enabled) continue;
        candidates.add(item);
      }
      // 带 entityId 的记录排前，同名去重时优先保留可跳转人物主页的条目。
      candidates.sort((a, b) {
        final aHas = (a.entityId ?? 0) > 0 ? 0 : 1;
        final bHas = (b.entityId ?? 0) > 0 ? 0 : 1;
        return aHas.compareTo(bHas);
      });
      final result = <FollowedActress>[];
      final seenEntity = <int>{};
      final seenNames = <String>{};
      for (final item in candidates) {
        final entityId = item.entityId;
        if (entityId != null && entityId > 0) {
          if (!seenEntity.add(entityId)) continue;
        }
        final normName = item.name.toLowerCase();
        if (!seenNames.add(normName)) continue;
        result.add(item);
      }
      return result;
    } catch (_) {
      return const [];
    }
  }

  final _appliedRemoteFeedbackSeq = <int, int>{};

  Future<AssetFeedbackState> feedbackState(int assetId) async {
    if (_disposed) return const AssetFeedbackState();
    final row = await db
        .customSelect(
          'SELECT liked, disliked, rating FROM asset_feedback WHERE server_key=? AND asset_id=?',
          variables: [Variable(_serverKey), Variable(assetId)],
        )
        .getSingleOrNull();
    if (row == null) return const AssetFeedbackState();
    return AssetFeedbackState(
      liked: row.read<int>('liked') == 1,
      disliked: row.read<int>('disliked') == 1,
      rating: row.read<int>('rating').clamp(0, 100),
    );
  }

  Future<AssetFeedbackState> setLiked(
    int assetId,
    bool liked, {
    bool syncRemote = true,
  }) async {
    if (_disposed) return AssetFeedbackState(liked: liked);
    final syncOn = syncRemote && await isSyncEnabled();
    final epoch = _syncEpoch;
    if (_disposed) return AssetFeedbackState(liked: liked);
    final key = '$assetId';
    _markMutated('like', key);
    final now = db.now;
    var written = false;
    await db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      await db.customStatement(
        '''
        INSERT INTO asset_feedback (server_key, asset_id, liked, disliked, rating, updated_at)
        VALUES (?,?,?,0,0,?)
        ON CONFLICT(server_key, asset_id) DO UPDATE SET
          liked = excluded.liked,
          updated_at = excluded.updated_at
        ''',
        [_serverKey, assetId, liked ? 1 : 0, now],
      );
      if (syncOn) {
        await _upsertOutbox('like', key, {'liked': liked}, now);
      } else {
        await db.customStatement(
          'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
          ['like', key],
        );
      }
      written = true;
    });
    if (written && syncOn && !_disposed) {
      unawaited(_flushEntity('like', key, requiredEpoch: epoch));
    }
    return feedbackState(assetId);
  }

  Future<AssetFeedbackState> setDisliked(
    int assetId,
    bool disliked, {
    bool syncRemote = true,
  }) async {
    if (_disposed) return AssetFeedbackState(disliked: disliked);
    final syncOn = syncRemote && await isSyncEnabled();
    final epoch = _syncEpoch;
    if (_disposed) return AssetFeedbackState(disliked: disliked);
    final key = '$assetId';
    _markMutated('watched', key);
    final now = db.now;
    var written = false;
    final write = db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      await db.customStatement(
        '''
        INSERT INTO asset_feedback (server_key, asset_id, liked, disliked, rating, updated_at)
        VALUES (?,?,0,?,0,?)
        ON CONFLICT(server_key, asset_id) DO UPDATE SET
          disliked = excluded.disliked,
          updated_at = excluded.updated_at
        ''',
        [_serverKey, assetId, disliked ? 1 : 0, now],
      );
      if (disliked) {
        await _writeWatchedStatement(assetId, false, now: now);
      }
      await db.customStatement(
        'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
        ['dislike', key],
      );
      if (syncOn) {
        await _upsertOutbox('watched', key, {
          'watched': false,
          'feedback': disliked ? 'dislike' : 'none',
        }, now);
      } else {
        await db.customStatement(
          'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
          ['watched', key],
        );
      }
      written = true;
    });
    if (disliked) {
      progressVersion++;
      progressSaved = write.catchError((Object _) {});
    }
    await write;
    if (written && !_disposed) {
      if (disliked) onWatchedChanged?.call();
      if (syncOn) {
        unawaited(_flushEntity('watched', key, requiredEpoch: epoch));
      }
    }
    return feedbackState(assetId);
  }

  Future<AssetFeedbackState> setRating(
    int assetId,
    int rating, {
    bool syncRemote = true,
  }) async {
    final clamped = rating.clamp(0, 100);
    if (_disposed) return AssetFeedbackState(rating: clamped);
    final syncOn = syncRemote && await isSyncEnabled();
    final epoch = _syncEpoch;
    if (_disposed) return AssetFeedbackState(rating: clamped);
    final key = '$assetId';
    _markMutated('rate', key);
    final now = db.now;
    var written = false;
    await db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      await db.customStatement(
        '''
        INSERT INTO asset_feedback (server_key, asset_id, liked, disliked, rating, updated_at)
        VALUES (?,?,0,0,?,?)
        ON CONFLICT(server_key, asset_id) DO UPDATE SET
          rating = excluded.rating,
          updated_at = excluded.updated_at
        ''',
        [_serverKey, assetId, clamped, now],
      );
      if (syncOn) {
        await _upsertOutbox('rate', key, {'value': clamped}, now);
      } else {
        await db.customStatement(
          'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
          ['rate', key],
        );
      }
      written = true;
    });
    if (written && syncOn && !_disposed) {
      unawaited(_flushEntity('rate', key, requiredEpoch: epoch));
    }
    return feedbackState(assetId);
  }

  /// 同步外挂字幕选择与时间轴偏移到 Peach（`PUT /api/subtitles/memory`）。
  /// 同步关闭时清除同字段的旧待发队列，避免重新开启同步后旧队列覆盖较新的本机操作。
  Future<void> syncSubtitleMemory(
    int assetId, {
    String? selected,
    bool includeSelected = false,
    Map<String, String>? track,
    Map<String, int>? offsets,
  }) async {
    if (assetId <= 0 || _disposed) return;
    final syncOn = await isSyncEnabled();
    final epoch = _syncEpoch;
    if (_disposed) return;
    final body = <String, dynamic>{};
    if (includeSelected) {
      final clean = (selected == null || selected.isEmpty || selected == 'off')
          ? null
          : selected;
      body['selected'] = clean;
      if (clean != null && track != null) {
        final rawText = track['text'] ?? '';
        final text = PeachApi._stripBom(rawText);
        final name = track['name'] ?? '';
        if (text.startsWith('WEBVTT') && name.isNotEmpty) {
          body['track'] = {'key': clean, 'name': name, 'text': text};
        }
      }
    }
    final validOffsets = <String, int>{};
    if (offsets != null && offsets.isNotEmpty) {
      for (final entry in offsets.entries) {
        final k = entry.key;
        if (PeachApi._isValidSubtitleOffsetKey(k)) {
          validOffsets[k] = entry.value.clamp(-60000, 60000);
        }
      }
      if (validOffsets.isNotEmpty) {
        body['subtitle_offsets'] = validOffsets;
      }
    }
    if (body.isEmpty) return;
    final key = '$assetId';
    _markMutated('subtitle', key);
    final now = db.now;
    var written = false;
    await db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      final existing = await _readOutbox('subtitle', key);
      if (!syncOn) {
        if (existing == null) return;
        final cleaned = <String, dynamic>{
          if (existing.payload.containsKey('selected'))
            'selected': existing.payload['selected'],
          if (existing.payload.containsKey('track'))
            'track': existing.payload['track'],
          if (existing.payload['subtitle_offsets'] is Map)
            'subtitle_offsets': Map<String, dynamic>.from(
              existing.payload['subtitle_offsets'] as Map,
            ),
        };
        if (includeSelected) {
          cleaned.remove('selected');
          cleaned.remove('track');
        }
        if (validOffsets.isNotEmpty && cleaned['subtitle_offsets'] is Map) {
          final map = cleaned['subtitle_offsets'] as Map<String, dynamic>;
          for (final k in validOffsets.keys) {
            map.remove(k);
          }
          if (map.isEmpty) cleaned.remove('subtitle_offsets');
        }
        if (cleaned.isEmpty) {
          await db.customStatement(
            'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
            ['subtitle', key],
          );
        } else {
          await _upsertOutbox('subtitle', key, cleaned, now);
        }
        return;
      }
      final merged = <String, dynamic>{
        if (existing != null && existing.payload.containsKey('selected'))
          'selected': existing.payload['selected'],
        if (existing != null && existing.payload.containsKey('track'))
          'track': existing.payload['track'],
        if (existing != null && existing.payload['subtitle_offsets'] is Map)
          'subtitle_offsets': Map<String, dynamic>.from(
            existing.payload['subtitle_offsets'] as Map,
          ),
      };
      if (includeSelected) {
        // 显式换轨或关闭时先清除旧 track，防止旧在线 VTT 残留配对新 selected。
        merged.remove('track');
        merged['selected'] = body['selected'];
        if (body.containsKey('track')) {
          merged['track'] = body['track'];
        }
      }
      if (validOffsets.isNotEmpty) {
        final existingOffsets = merged['subtitle_offsets'] is Map
            ? Map<String, dynamic>.from(merged['subtitle_offsets'] as Map)
            : <String, dynamic>{};
        merged['subtitle_offsets'] = {...existingOffsets, ...validOffsets};
      }
      await _upsertOutbox('subtitle', key, merged, now);
      written = true;
    });
    if (written && syncOn && !_disposed) {
      unawaited(_flushEntity('subtitle', key, requiredEpoch: epoch));
    }
  }

  /// 查询某作品在 `sync_outbox` 中尚未发出的字幕记忆字段，用于保护本机待发修改不被远端回拉覆盖。
  Future<({bool hasSelected, Set<String> offsetKeys})>
  pendingSubtitleOutboxFields(int assetId) async {
    if (assetId <= 0 || _disposed) {
      return (hasSelected: false, offsetKeys: const <String>{});
    }
    final entry = await _readOutbox('subtitle', '$assetId');
    if (entry == null) {
      return (hasSelected: false, offsetKeys: const <String>{});
    }
    final hasSelected = entry.payload.containsKey('selected');
    final offsetKeys = <String>{};
    if (entry.payload['subtitle_offsets'] is Map) {
      for (final k in (entry.payload['subtitle_offsets'] as Map).keys) {
        if (k is String) offsetKeys.add(k);
      }
    }
    return (hasSelected: hasSelected, offsetKeys: offsetKeys);
  }

  /// 读取单部作品在 Peach 端保存的字幕记忆（显式开关态、已选字幕、轨道清单与偏移表）。
  Future<
    ({
      bool explicit,
      String? selected,
      Map<String, int> offsets,
      List<({String id, String name, String src})> tracks,
    })
  >
  fetchRemoteSubtitleMemory(int assetId) async {
    if (assetId <= 0 || _disposed) {
      return (
        explicit: false,
        selected: null,
        offsets: const <String, int>{},
        tracks: const <({String id, String name, String src})>[],
      );
    }
    final data = await api.json('/api/subtitles/memory', {
      'video': 'item:$assetId',
    });
    final explicit = data.containsKey('selection_explicit')
        ? flag(data['selection_explicit'])
        : data['selected'] != null;
    final selected = string(data['selected']).trim();
    final offsets = <String, int>{};
    final rawOffsets = object(data['subtitle_offsets']);
    for (final entry in rawOffsets.entries) {
      final v = integer(entry.value);
      if (v != null) {
        offsets[entry.key] = v.clamp(-60000, 60000);
      }
    }
    final tracks = <({String id, String name, String src})>[];
    for (final row in objects(data['tracks'])) {
      final id = string(row['key']).trim();
      final name = string(row['name']).trim();
      final src = string(row['src']).trim();
      if (id.isNotEmpty &&
          src.startsWith('/api/subtitles/memory/track/') &&
          !src.contains('..')) {
        tracks.add((id: id, name: name.isEmpty ? id : name, src: src));
      }
    }
    return (
      explicit: explicit,
      selected: selected.isEmpty ? null : selected,
      offsets: offsets,
      tracks: tracks,
    );
  }

  /// 拉取 Peach 字幕记忆中保存的在线字幕 VTT 正文（同源只读 GET）。
  Future<String?> fetchRemoteSubtitleTrackText(String src) async {
    if (_disposed ||
        !src.startsWith('/api/subtitles/memory/track/') ||
        src.contains('..')) {
      return null;
    }
    if (!await _isActiveServerTx()) return null;
    try {
      final text = await api.read<String>(src, type: ResponseType.plain);
      if (_disposed || !await _isActiveServerTx() || text == null) return null;
      final clean = PeachApi._stripBom(text);
      return clean.startsWith('WEBVTT') ? clean : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _seedFeedbackIfAbsent(
    int id,
    Json data,
    int startRev,
    int fetchSeq,
  ) async {
    if (_disposed) return;
    if (!data.containsKey('liked') &&
        !data.containsKey('feedback') &&
        !data.containsKey('rating')) {
      return;
    }
    final key = '$id';
    if (_mutatedSince('like', key, startRev) ||
        _mutatedSince('watched', key, startRev) ||
        _mutatedSince('rate', key, startRev)) {
      return;
    }
    await db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      if (fetchSeq < (_appliedRemoteFeedbackSeq[id] ?? 0)) return;
      final existing = await db
          .customSelect(
            'SELECT 1 FROM asset_feedback WHERE server_key=? AND asset_id=?',
            variables: [Variable(_serverKey), Variable(id)],
          )
          .getSingleOrNull();
      if (existing != null) return;
      final watchedRow = await db
          .customSelect(
            'SELECT finished FROM playback_progress WHERE asset_id=?',
            variables: [Variable(id)],
          )
          .getSingleOrNull();
      final localWatched =
          watchedRow != null && watchedRow.read<int>('finished') == 1;
      final liked = flag(data['liked']);
      final disliked =
          !localWatched && string(data['feedback']).trim() == 'dislike';
      final rating = (integer(data['rating']) ?? 0).clamp(0, 100);
      _appliedRemoteFeedbackSeq[id] = fetchSeq;
      if (!liked && !disliked && rating == 0) return;
      await db.customStatement(
        'INSERT OR IGNORE INTO asset_feedback (server_key, asset_id, liked, disliked, rating, updated_at) VALUES (?,?,?,?,?,?)',
        [_serverKey, id, liked ? 1 : 0, disliked ? 1 : 0, rating, db.now],
      );
    });
  }

  Future<OnlineCatalogPage> onlineCatalog({
    required String performer,
    String actress = '',
    int page = 1,
  }) async {
    final name = performer.trim();
    final actressId = actress.trim();
    if (name.isEmpty && actressId.isEmpty) {
      throw const PeachFailure('缺少出演者信息，无法查询在线作品');
    }
    if (_disposed || !await _isActiveServerTx()) {
      throw const PeachFailure('服务器已切换，在线作品加载已取消');
    }
    try {
      final data = await api.json('/api/jav/catalog', {
        if (name.isNotEmpty) 'performer': name,
        if (actressId.isNotEmpty) 'actress': actressId,
        'page': '${page.clamp(1, 500)}',
      });
      if (_disposed || !await _isActiveServerTx()) {
        throw const PeachFailure('服务器已切换，在线作品加载已取消');
      }
      return OnlineCatalogPage.fromJson(data);
    } on PeachFailure catch (error) {
      throw _mapOnlineCatalogFailure(error);
    }
  }

  Future<JavWorkDetail> javDetail(String code, {bool refresh = false}) async {
    final clean = code.trim();
    if (clean.isEmpty) {
      throw const PeachFailure('缺少作品番号');
    }
    if (_disposed || !await _isActiveServerTx()) {
      throw const PeachFailure('服务器已切换，作品详情加载已取消');
    }
    try {
      final data = await api.json('/api/jav/detail', {
        'code': clean,
        'part': 'metadata',
        if (refresh) 'refresh': '1',
      });
      if (_disposed || !await _isActiveServerTx()) {
        throw const PeachFailure('服务器已切换，作品详情加载已取消');
      }
      return JavWorkDetail.fromJson(data, fallbackCode: clean);
    } on PeachFailure catch (error) {
      throw _mapJavDetailFailure(error);
    }
  }

  Future<JavPreviewResult> javPreview(String code) async {
    final clean = code.trim();
    if (clean.isEmpty) {
      return const JavPreviewResult(state: 'missing', message: '缺少作品番号');
    }
    if (_disposed || !await _isActiveServerTx()) {
      throw const PeachFailure('服务器已切换，预告查询已取消');
    }
    try {
      final data = await api.json('/api/jav/detail', {
        'code': clean,
        'part': 'preview',
      });
      if (_disposed || !await _isActiveServerTx()) {
        throw const PeachFailure('服务器已切换，预告查询已取消');
      }
      return JavPreviewResult.fromJson(data);
    } on PeachFailure catch (error) {
      if (error.status == 404) {
        final msg = !_isGenericNotFoundMessage(error.message)
            ? error.message
            : '当前作品暂无预告片，或服务端未开启预告接口';
        return JavPreviewResult(state: 'unavailable', message: msg);
      }
      rethrow;
    }
  }

  /// 按规范化番号（忽略大小写与首尾空白）批量查询本机缓存中已入库的馆藏资产 ID。
  Future<Map<String, int>> libraryAssetIdsByCodes(
    Iterable<String> codes,
  ) async {
    final normalized = {
      for (final code in codes)
        if (normalizeWorkCode(code).isNotEmpty) normalizeWorkCode(code),
    };
    if (normalized.isEmpty || _disposed || !await _isActiveServerTx()) {
      return const {};
    }
    final list = normalized.toList();
    final marks = List.filled(list.length, '?').join(',');
    final rows = await db
        .customSelect(
          'SELECT asset_id, code FROM library_cache WHERE UPPER(TRIM(code)) IN ($marks)',
          variables: [for (final c in list) Variable(c)],
        )
        .get();
    final result = <String, int>{};
    for (final row in rows) {
      final key = normalizeWorkCode(row.readNullable<String>('code') ?? '');
      if (key.isNotEmpty) {
        result.putIfAbsent(key, () => row.read<int>('asset_id'));
      }
    }
    return result;
  }

  /// 查询单部作品是否已入库（默认优先本机缓存；显式刷新时跳过缓存直查只读 `/api/items` 精确核对番号）。
  Future<int?> findLibraryAssetIdByCode(
    String code, {
    bool bypassCache = false,
  }) async {
    final norm = normalizeWorkCode(code);
    if (norm.isEmpty || _disposed || !await _isActiveServerTx()) return null;
    if (!bypassCache) {
      final cached = await libraryAssetIdsByCodes([norm]);
      if (cached.containsKey(norm)) return cached[norm];
    }
    try {
      final data = await api.json('/api/items', {
        'q': code.trim(),
        'limit': '30',
        'offset': '0',
      });
      if (_disposed || !await _isActiveServerTx()) return null;
      for (final row in objects(data['items'])) {
        final asset = Asset.fromJson(row);
        if (asset.code != null && normalizeWorkCode(asset.code!) == norm) {
          return asset.id;
        }
      }
    } catch (_) {
      // Best-effort lookup; offline or unavailable server stays null.
    }
    return null;
  }

  Future<({List<OnlineSubtitleHit> results, bool more, String source})>
  searchOnlineSubtitles(
    String query, {
    int offset = 0,
    String language = 'zh',
  }) async {
    final trimmed = query.trim();
    if (trimmed.length < 3 || trimmed.length > 200) {
      throw const PeachFailure('请输入 3～200 个字符的关键词（如番号或片名）');
    }
    if (offset < 0 || offset >= 60 || offset % 6 != 0) {
      throw const PeachFailure('分页参数无效');
    }
    if (_disposed || !await _isActiveServerTx()) {
      throw const PeachFailure('服务器已切换，字幕搜索已取消');
    }
    final lang = _subtitleLanguages.contains(language) ? language : 'zh';
    try {
      final data = await api.json('/api/subtitles/search', {
        'q': trimmed,
        'offset': '$offset',
        'language': lang,
      });
      if (_disposed || !await _isActiveServerTx()) {
        throw const PeachFailure('服务器已切换，字幕搜索已取消');
      }
      final source = string(data['source']).trim().isEmpty
          ? 'SubtitleCat'
          : string(data['source']).trim();
      final results = <OnlineSubtitleHit>[];
      for (final row in objects(data['results'])) {
        final hit = OnlineSubtitleHit.fromJson(row, source: source);
        if (hit.id.isNotEmpty && _subtitleIdPattern.hasMatch(hit.id)) {
          results.add(hit);
        }
      }
      return (results: results, more: flag(data['more']), source: source);
    } on PeachFailure catch (error) {
      throw _mapSubtitleFailure(error);
    }
  }

  Future<List<OnlineSubtitleFile>> onlineSubtitleFiles(
    String subtitleId, {
    String language = 'zh',
  }) async {
    final id = subtitleId.trim();
    if (!_subtitleIdPattern.hasMatch(id)) {
      throw const PeachFailure('在线字幕标识无效，请重新搜索');
    }
    if (_disposed || !await _isActiveServerTx()) {
      throw const PeachFailure('服务器已切换，字幕加载已取消');
    }
    final lang = _subtitleLanguages.contains(language) ? language : 'zh';
    try {
      final data = await api.json('/api/subtitles/subtitlecat/$id', {
        'language': lang,
      });
      if (_disposed || !await _isActiveServerTx()) {
        throw const PeachFailure('服务器已切换，字幕加载已取消');
      }
      return objects(data['files'])
          .map(OnlineSubtitleFile.fromJson)
          .where((f) => f.playable && f.index >= 0)
          .toList();
    } on PeachFailure catch (error) {
      throw _mapSubtitleFailure(error);
    }
  }

  static const maxOnlineSubtitleBytes = 2 * 1024 * 1024;
  static const subtitleCacheQuotaBytes = 20 * 1024 * 1024;

  Future<void> _pruneSubtitleCacheTx() async {
    final used = await db
        .customSelect(
          'SELECT COALESCE(SUM(LENGTH(CAST(vtt_content AS BLOB)) + LENGTH(CAST(name AS BLOB))), 0) AS n FROM subtitle_cache',
        )
        .getSingle();
    if (used.read<int>('n') <= subtitleCacheQuotaBytes) return;
    await db.customStatement(
      '''
      DELETE FROM subtitle_cache WHERE rowid IN (
        SELECT rid FROM (
          SELECT rowid AS rid,
                 SUM(LENGTH(CAST(vtt_content AS BLOB)) + LENGTH(CAST(name AS BLOB)))
                   OVER (ORDER BY updated_at DESC, rowid DESC) AS running_bytes
          FROM subtitle_cache
        ) WHERE running_bytes > ?
      )
      ''',
      [subtitleCacheQuotaBytes],
    );
  }

  Future<({SubtitleTrack track, String text})> downloadOnlineSubtitle(
    int assetId,
    String subtitleId,
    OnlineSubtitleFile file, {
    String language = 'zh',
    String displayName = '',
  }) async {
    final id = subtitleId.trim();
    if (!_subtitleIdPattern.hasMatch(id) || file.index < 0) {
      throw const PeachFailure('在线字幕标识无效，请重新搜索');
    }
    if (_disposed || !await _isActiveServerTx()) {
      throw const PeachFailure('服务器已切换，字幕加载已取消');
    }
    final lang = _subtitleLanguages.contains(language) ? language : 'zh';
    try {
      final content = await api.readBoundedText(
        '/api/subtitles/subtitlecat/$id/${file.index}',
        params: {'language': lang},
        maxBytes: maxOnlineSubtitleBytes,
        overflowMessage: '在线字幕文件超过 2 MB 上限，已取消加载',
      );
      if (_disposed) {
        throw const PeachFailure('服务器已切换，字幕加载已取消');
      }
      if (!isValidWebVtt(content)) {
        throw const PeachFailure('字幕格式无效');
      }
      final validContent = content!;
      final trackId = 'online:$id:${file.index}:$lang';
      final langLabel = subtitleLanguageLabel(file.language);
      final name = displayName.trim().isNotEmpty
          ? '${displayName.trim()} · $langLabel'
          : (file.name.isNotEmpty ? file.name : '在线字幕 · $langLabel');
      var written = false;
      await db.transaction(() async {
        if (!await _isActiveServerTx()) return;
        await db.customStatement(
          'INSERT OR REPLACE INTO subtitle_cache VALUES (?,?,?,?,?)',
          [assetId, trackId, name, validContent, db.now],
        );
        await _pruneSubtitleCacheTx();
        written = true;
      });
      if (!written || _disposed) {
        throw const PeachFailure('服务器已切换，字幕加载已取消');
      }
      return (
        track: SubtitleTrack.cached(id: trackId, name: name),
        text: validContent,
      );
    } on PeachFailure catch (error) {
      throw _mapSubtitleFailure(error);
    }
  }

  Future<List<SubtitleTrack>> cachedOnlineSubtitles(int assetId) async {
    if (_disposed || !await _isActiveServerTx()) return const [];
    final rows = await db
        .customSelect(
          '''
          SELECT track_id, name
          FROM subtitle_cache
          WHERE asset_id=? AND track_id LIKE 'online:%'
          ORDER BY updated_at DESC
          ''',
          variables: [Variable(assetId)],
        )
        .get();
    if (_disposed || !await _isActiveServerTx()) return const [];
    return [
      for (final row in rows)
        SubtitleTrack.cached(
          id: row.read<String>('track_id'),
          name: row.read<String>('name'),
        ),
    ];
  }

  Future<String?> subtitle(int id, SubtitleTrack track) async {
    if (_disposed || !await _isActiveServerTx()) return null;
    if (track.isCachedOnline || track.path.isEmpty) {
      final cached = await cachedSubtitle(id, track.id);
      if (_disposed || !await _isActiveServerTx()) return null;
      if (cached == null) throw const PeachFailure('本机字幕缓存已失效，请重新搜索');
      return cached['text'];
    }
    try {
      final content = await api.readBoundedText(
        track.path,
        maxBytes: maxOnlineSubtitleBytes,
        overflowMessage: '外挂字幕文件超过 2 MB 上限，已取消加载',
      );
      if (_disposed) return null;
      if (content == null || !isValidWebVtt(content)) {
        throw const PeachFailure('字幕格式无效');
      }
      var written = false;
      await db.transaction(() async {
        if (!await _isActiveServerTx()) return;
        await db.customStatement(
          'INSERT OR REPLACE INTO subtitle_cache VALUES (?,?,?,?,?)',
          [id, track.id, track.name, content, db.now],
        );
        await _pruneSubtitleCacheTx();
        written = true;
      });
      if (!written || _disposed) return null;
      return content;
    } on PeachFailure catch (error) {
      if (_disposed || !await _isActiveServerTx()) return null;
      if (!error.offline) rethrow;
      final cached = await cachedSubtitle(id, track.id);
      if (_disposed || !await _isActiveServerTx()) return null;
      if (cached == null) rethrow;
      return cached['text'];
    }
  }

  Future<Map<String, String>?> cachedSubtitle(int id, String trackId) async {
    if (_disposed || !await _isActiveServerTx()) return null;
    final row = await db
        .customSelect(
          'SELECT name, vtt_content FROM subtitle_cache WHERE asset_id=? AND track_id=?',
          variables: [Variable(id), Variable(trackId)],
        )
        .getSingleOrNull();
    if (row == null || _disposed || !await _isActiveServerTx()) return null;
    // 命中缓存时刷新访问时间，使 20 MB 配额按最近访问顺序淘汰
    unawaited(
      db
          .customStatement(
            'UPDATE subtitle_cache SET updated_at=? WHERE asset_id=? AND track_id=?',
            [db.now, id, trackId],
          )
          .catchError((Object _) {}),
    );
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

  Future<List<String>> _matchingWantKeys(String key) async {
    final norm = normalizeWorkCode(key);
    if (norm.isEmpty) return const [];
    final rows = await db
        .customSelect(
          'SELECT work_key FROM saved_works WHERE kind=?',
          variables: [const Variable('want')],
        )
        .get();
    return [
      for (final row in rows)
        if (normalizeWorkCode(row.read<String>('work_key')) == norm)
          row.read<String>('work_key'),
    ];
  }

  Future<bool> saved(String kind, String key) async {
    if (kind == 'want') {
      return (await _matchingWantKeys(key)).isNotEmpty;
    }
    return await db
            .customSelect(
              'SELECT 1 FROM saved_works WHERE kind=? AND work_key=?',
              variables: [Variable(kind), Variable(key)],
            )
            .getSingleOrNull() !=
        null;
  }

  String _outboxKey(String kind, String key) =>
      kind == 'want' ? normalizeWorkCode(key) : key.trim();

  Future<bool> toggleSaved(
    String kind,
    String key,
    String title, {
    bool syncRemote = true,
  }) async {
    if (_disposed) return false;
    final syncOn = syncRemote && await isSyncEnabled();
    if (_disposed) return false;
    final now = db.now;
    final entityKey = _outboxKey(kind, key);
    if (entityKey.isNotEmpty) _markMutated(kind, entityKey);
    var written = false;
    final added = await db.transaction(() async {
      if (!await _isActiveServerTx()) return false;
      final wantMatches = kind == 'want'
          ? await _matchingWantKeys(key)
          : const <String>[];
      final exists = kind == 'want'
          ? wantMatches.isNotEmpty
          : await saved(kind, key);
      if (exists) {
        if (kind == 'want') {
          for (final matched in wantMatches) {
            await db.customStatement(
              'DELETE FROM saved_works WHERE kind=? AND work_key=?',
              [kind, matched],
            );
          }
        } else {
          await db.customStatement(
            'DELETE FROM saved_works WHERE kind=? AND work_key=?',
            [kind, key],
          );
        }
      } else {
        final storedKey = kind == 'want' && entityKey.isNotEmpty
            ? entityKey
            : key;
        await db.customStatement(
          'INSERT OR REPLACE INTO saved_works VALUES (?,?,?)',
          [kind, storedKey, title],
        );
      }
      final nextSaved = !exists;
      if (syncOn && entityKey.isNotEmpty) {
        await _upsertOutbox(kind, entityKey, {
          'saved': nextSaved,
          'code': kind == 'want' ? entityKey : key.trim(),
        }, now);
      }
      written = true;
      return nextSaved;
    });
    if (!written || _disposed) return added;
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
    if (_disposed) return;
    final syncOn = syncRemote && await isSyncEnabled();
    if (_disposed) return;
    final now = db.now;
    final entityKey = _outboxKey(kind, key);
    if (entityKey.isNotEmpty) _markMutated(kind, entityKey);
    var written = false;
    await db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      if (kind == 'want') {
        final matches = await _matchingWantKeys(key);
        for (final matched in matches) {
          await db.customStatement(
            'DELETE FROM saved_works WHERE kind=? AND work_key=?',
            [kind, matched],
          );
        }
      } else {
        await db.customStatement(
          'DELETE FROM saved_works WHERE kind=? AND work_key=?',
          [kind, key],
        );
      }
      if (syncOn && entityKey.isNotEmpty) {
        await _upsertOutbox(kind, entityKey, {
          'saved': false,
          'code': kind == 'want' ? entityKey : key.trim(),
        }, now);
      }
      written = true;
    });
    if (!written || _disposed) return;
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
      final parsed = object(jsonDecode(raw));
      if (!_matchesServerOutbox(parsed)) return null;
      return (
        payload: parsed,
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
      jsonEncode({...payload, 'server_key': _serverKey, 'ver': ++_outboxSeq}),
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
          'SELECT entity_key, payload FROM sync_outbox WHERE domain=?',
          variables: [Variable(domain)],
        )
        .get();
    final keys = <String>{};
    for (final r in rows) {
      try {
        final parsed = object(jsonDecode(r.read<String>('payload')));
        if (!_matchesServerOutbox(parsed)) continue;
      } catch (_) {}
      keys.add(r.read<String>('entity_key'));
    }
    return keys;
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
    if (_disposed || delta == 0) return climaxCount(id);
    final syncEnabled = await isSyncEnabled();
    if (_disposed) return climaxCount(id);
    final key = '$id';
    var nextCount = 0;
    var appliedDelta = 0;
    await db.transaction(() async {
      if (!await _isActiveServerTx()) return;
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
        final ambiguousBaseO = integer(existing?.payload['ambiguous_base_o']);
        final legacyAmbStep =
            integer(existing?.payload['legacy_ambiguous_step']) ?? 0;
        final netDelta = prevDelta + appliedDelta;
        if (netDelta == 0 &&
            ambiguousStep == 0 &&
            legacyAmbStep == 0 &&
            !_inFlightClimaxKeys.contains(key)) {
          await db.customStatement(
            'DELETE FROM sync_outbox WHERE domain=? AND entity_key=?',
            ['o', key],
          );
        } else {
          await _upsertOutbox('o', key, {
            'delta': netDelta,
            if (ambiguousStep != 0) 'ambiguous_step': ambiguousStep,
            if (ambiguousStep != 0 && ambiguousBaseO != null)
              'ambiguous_base_o': ambiguousBaseO,
            if (legacyAmbStep != 0) 'legacy_ambiguous_step': legacyAmbStep,
          }, now);
        }
      }
      _markMutated('o', key);
    });
    if (appliedDelta == 0 || _disposed) return nextCount;
    onClimaxChanged?.call();
    if (syncEnabled) {
      unawaited(_flushEntity('o', key));
    }
    return nextCount;
  }

  Future<void> _seedClimaxIfAbsent(int id, int remoteO, int startRev) async {
    if (_disposed) return;
    final normalized = remoteO.clamp(0, 1 << 30);
    if (normalized <= 0) return;
    final key = '$id';
    var changed = false;
    await db.transaction(() async {
      if (!await _isActiveServerTx() || _mutatedSince('o', key, startRev)) {
        return;
      }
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
    if (changed && !_disposed) onClimaxChanged?.call();
  }

  Future<void> _seedWatchStatsIfAbsent(
    int id,
    Asset asset,
    Json data,
    int startRev,
    int fetchSeq,
  ) async {
    if (_disposed) return;
    final remotePlays = _itemCounterInt(data, 'play_count');
    final remoteSecs = _itemCounterDouble(data, 'play_seconds');
    final remoteSeeks = _itemCounterInt(data, 'seek_count');
    final remoteMax = _ratioDouble(data['max_reached']);
    final remoteLeave = _ratioDouble(data['leave_ratio']);
    if (remotePlays == null &&
        remoteSecs == null &&
        remoteSeeks == null &&
        remoteMax == null &&
        remoteLeave == null) {
      return;
    }
    if ((remotePlays ?? 0) == 0 &&
        (remoteSecs ?? 0) == 0 &&
        (remoteSeeks ?? 0) == 0 &&
        (remoteMax ?? 0) == 0) {
      return;
    }
    final key = '$id';
    var changed = false;
    await db.transaction(() async {
      if (!await _isActiveServerTx() ||
          _mutatedSince('progress', key, startRev) ||
          _mutatedSince('play', key, startRev)) {
        return;
      }
      final acceptPlay =
          remotePlays != null && !_isStaleRemotePlay(id, fetchSeq);
      final acceptAct =
          (remoteSecs != null ||
              remoteSeeks != null ||
              remoteMax != null ||
              remoteLeave != null) &&
          !_isStaleRemoteActivity(id, fetchSeq);
      if (!acceptPlay && !acceptAct) return;
      final existing = await db
          .customSelect(
            'SELECT asset_id FROM asset_watch_stats WHERE server_key=? AND asset_id=?',
            variables: [Variable(_serverKey), Variable(id)],
          )
          .getSingleOrNull();
      if (existing == null) {
        final durSec = (asset.duration ?? 0).toDouble();
        final now = db.now;
        await db.customStatement(
          '''
          INSERT INTO asset_watch_stats
            (server_key, asset_id, remote_play_count, remote_play_seconds, remote_seek_count,
             remote_max_reached, remote_leave_ratio, duration_seconds, last_played_at, updated_at)
          VALUES (?,?,?,?,?,?,?,?,?,?)
          ''',
          [
            _serverKey,
            id,
            acceptPlay ? remotePlays : 0,
            acceptAct ? (remoteSecs ?? 0.0) : 0.0,
            acceptAct ? (remoteSeeks ?? 0) : 0,
            acceptAct ? (remoteMax ?? 0.0) : 0.0,
            acceptAct ? remoteLeave : null,
            durSec > 0 ? durSec : 0.0,
            0,
            now,
          ],
        );
        if (acceptPlay) _appliedRemotePlaySeq[id] = fetchSeq;
        if (acceptAct) _appliedRemoteActivitySeq[id] = fetchSeq;
        changed = true;
      }
    });
    if (changed && !_disposed) onWatchStatsChanged?.call();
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
    final isManualProbe = _isActiveManualProbe();
    if (_serverReadOnly && !isManualProbe) {
      return (_WriteOutcome.readOnly, null);
    }
    try {
      final resp = await api.postJson(
        path,
        body,
        cancelToken: _ensureCancelToken(),
      );
      if (isManualProbe && _isActiveManualProbe()) _clearServerReadOnly();
      return (_WriteOutcome.ok, resp);
    } on PeachFailure catch (failure) {
      if (!_canWrite(epoch)) return (_WriteOutcome.cancelled, null);
      if (failure.status == 409) {
        _readOnlyProbeAllowed = false;
        _latchServerReadOnly();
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
    final isManualProbe = _isActiveManualProbe();
    if (_serverReadOnly && !isManualProbe) {
      return _WriteOutcome.readOnly;
    }
    try {
      await api.postJson(path, body, cancelToken: _ensureCancelToken());
      if (isManualProbe && _isActiveManualProbe()) _clearServerReadOnly();
      return _WriteOutcome.ok;
    } on PeachFailure catch (failure) {
      if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
      if (failure.status == 409) {
        _readOnlyProbeAllowed = false;
        _latchServerReadOnly();
        return _WriteOutcome.readOnly;
      }
      if (failure.uncertain) {
        return _WriteOutcome.uncertain;
      }
      return _WriteOutcome.failed;
    } catch (_) {
      return _canWrite(epoch) ? _WriteOutcome.failed : _WriteOutcome.cancelled;
    }
  }

  Future<(_WriteOutcome, Json?)> _putJsonOutcome(
    String path,
    Json body, {
    Map<String, dynamic> params = const {},
    required int epoch,
    bool Function(Json resp)? verifyReceipt,
  }) async {
    if (!_canWrite(epoch)) return (_WriteOutcome.cancelled, null);
    final isManualProbe = _isActiveManualProbe();
    if (_serverReadOnly && !isManualProbe) {
      return (_WriteOutcome.readOnly, null);
    }
    try {
      final resp = await api.putJson(
        path,
        body,
        params: params,
        cancelToken: _ensureCancelToken(),
      );
      if (verifyReceipt != null && !verifyReceipt(resp)) {
        return (_WriteOutcome.failed, null);
      }
      if (isManualProbe && _isActiveManualProbe()) _clearServerReadOnly();
      return (_WriteOutcome.ok, resp);
    } on PeachFailure catch (failure) {
      if (!_canWrite(epoch)) return (_WriteOutcome.cancelled, null);
      if (failure.status == 409) {
        _readOnlyProbeAllowed = false;
        _latchServerReadOnly();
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

  /// Parse and verify Peach's `PUT /api/player/memory` response (`_memory_payload`).
  /// Returns null when the response does not confirm a valid position or returns
  /// a timestamp strictly older than the outgoing checkpoint.
  ({bool authoritativeServer, double seconds, int updatedAt})?
  _verifyMemoryPutResponse(
    Json? resp, {
    required double sentSeconds,
    required int sentUpdatedAt,
  }) {
    if (resp == null || resp['position'] is! Map) return null;
    final pos = object(resp['position']);
    final respSeconds = _nonNegativeDouble(pos['seconds']);
    final respUpdatedAt = _nonNegativeInt(pos['updated_at']);
    if (respSeconds == null || respUpdatedAt == null || respUpdatedAt <= 0) {
      return null;
    }
    if (respUpdatedAt < sentUpdatedAt) {
      return null;
    }
    if (respUpdatedAt == sentUpdatedAt &&
        (respSeconds - sentSeconds).abs() <= 0.05) {
      return (
        authoritativeServer: false,
        seconds: respSeconds,
        updatedAt: respUpdatedAt,
      );
    }
    // Peach's SubtitleMemory.patch ignores older/equal-timestamp position updates
    // and returns HTTP 200 with its authoritative unchanged position.
    return (
      authoritativeServer: true,
      seconds: respSeconds,
      updatedAt: respUpdatedAt,
    );
  }

  bool _outboxCheckpointFinished(Json payload) {
    if (payload['checkpoint_finished'] != null) {
      return flag(payload['checkpoint_finished']);
    }
    return flag(payload['finished']) &&
        (integer(payload['position_ms']) ?? 0) <= 0;
  }

  Future<_WriteOutcome> _ensureServerLiked(
    int id,
    bool liked, {
    required int epoch,
  }) =>
      _postOutcome('/api/preference', {'id': id, 'liked': liked}, epoch: epoch);

  Future<_WriteOutcome> _ensureServerFeedback(
    int id,
    Json payload, {
    required int epoch,
  }) async {
    if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
    final rawTarget = string(payload['feedback']);
    final target =
        (rawTarget == 'seen' || rawTarget == 'dislike' || rawTarget == 'none')
        ? rawTarget
        : (flag(payload['watched']) ? 'seen' : 'none');
    try {
      final data = await api.json('/api/item', {'id': '$id'});
      if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
      final current = string(data['feedback']);
      if (target == 'seen') {
        if (current == 'seen') return _WriteOutcome.ok;
        return await _postOutcome('/api/feedback', {
          'id': id,
          'kind': 'seen',
        }, epoch: epoch);
      }
      if (target == 'dislike') {
        if (current == 'dislike') return _WriteOutcome.ok;
        return await _postOutcome('/api/feedback', {
          'id': id,
          'kind': 'dislike',
        }, epoch: epoch);
      }
      // target == 'none': 仅清除当前服务端上的 seen 或 dislike。
      if (current == 'seen' || current == 'dislike') {
        return await _postOutcome('/api/feedback', {
          'id': id,
          'kind': current,
        }, epoch: epoch);
      }
      return _WriteOutcome.ok;
    } catch (_) {
      return _canWrite(epoch) ? _WriteOutcome.failed : _WriteOutcome.cancelled;
    }
  }

  Future<_WriteOutcome> _ensureServerRating(
    int id,
    int value, {
    required int epoch,
  }) => _postOutcome('/api/feedback', {
    'id': id,
    'kind': 'rate',
    'value': value.clamp(0, 100),
  }, epoch: epoch);

  Future<_WriteOutcome> _ensureServerSubtitleMemory(
    int id,
    Json payload, {
    required int epoch,
  }) async {
    if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
    final body = <String, dynamic>{
      if (payload.containsKey('selected')) 'selected': payload['selected'],
      if (payload.containsKey('track') && payload['track'] is Map)
        'track': payload['track'],
      if (payload.containsKey('subtitle_offsets') &&
          payload['subtitle_offsets'] is Map)
        'subtitle_offsets': payload['subtitle_offsets'],
    };
    if (body.isEmpty) return _WriteOutcome.ok;
    final (outcome, _) = await _putJsonOutcome(
      '/api/subtitles/memory',
      body,
      params: {'video': 'item:$id'},
      epoch: epoch,
    );
    if (outcome == _WriteOutcome.ok ||
        outcome == _WriteOutcome.readOnly ||
        outcome == _WriteOutcome.cancelled) {
      return outcome;
    }
    // 若合并载荷包含选轨/VTT 与偏移且提交失败，尝试独立提交偏移避免连带丢失。
    if (body.containsKey('subtitle_offsets') &&
        (body.containsKey('selected') || body.containsKey('track'))) {
      final (offsetOutcome, _) = await _putJsonOutcome(
        '/api/subtitles/memory',
        {'subtitle_offsets': body['subtitle_offsets']},
        params: {'video': 'item:$id'},
        epoch: epoch,
      );
      if (offsetOutcome == _WriteOutcome.readOnly ||
          offsetOutcome == _WriteOutcome.cancelled) {
        return offsetOutcome;
      }
      if (offsetOutcome == _WriteOutcome.ok) {
        // 仅移除本次已成功发送且值未变化的偏移项，保留在途期间新入队的偏移与未成功的选轨项。
        final sentOffsets = Map<String, dynamic>.from(
          body['subtitle_offsets'] as Map,
        );
        await db.transaction(() async {
          if (!await _isActiveServerTx()) return;
          final latest = await _readOutbox('subtitle', '$id');
          if (latest == null) return;
          final remaining = <String, dynamic>{
            if (latest.payload.containsKey('selected'))
              'selected': latest.payload['selected'],
            if (latest.payload.containsKey('track'))
              'track': latest.payload['track'],
          };
          if (latest.payload['subtitle_offsets'] is Map) {
            final latestOffsets = Map<String, dynamic>.from(
              latest.payload['subtitle_offsets'] as Map,
            );
            for (final entry in sentOffsets.entries) {
              if (latestOffsets[entry.key] == entry.value) {
                latestOffsets.remove(entry.key);
              }
            }
            if (latestOffsets.isNotEmpty) {
              remaining['subtitle_offsets'] = latestOffsets;
            }
          }
          if (remaining.isNotEmpty) {
            await _upsertOutbox('subtitle', '$id', remaining, latest.updatedAt);
          }
        });
      }
    }
    return outcome;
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

  // Revoke trust in legacy `ambiguous_position_updated_at` (set pre-validation);
  // only `position_pushed_at` written after `_verifyMemoryPutResponse` counts.
  int? _pushedPositionAt(Json payload) =>
      integer(payload['position_pushed_at']);

  bool _isPositionPushed(Json payload, int updatedAt) {
    final pushedAt = _pushedPositionAt(payload);
    return pushedAt != null && pushedAt >= updatedAt;
  }

  Future<_WriteOutcome> _syncResumeCheckpoint(
    int id,
    String entityKey, {
    required int epoch,
  }) async {
    for (var i = 0; i < 3; i++) {
      if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
      final current = await _readOutbox('progress', entityKey);
      if (current == null) return _WriteOutcome.ok;
      if (_isPositionPushed(current.payload, current.updatedAt)) {
        return _WriteOutcome.ok;
      }
      final posMs = integer(current.payload['position_ms']) ?? 0;
      final checkpointFinished = _outboxCheckpointFinished(current.payload);
      final seconds = checkpointFinished
          ? 0.0
          : (posMs / 1000).clamp(0.0, 604800.0);
      final (putRes, putResp) = await _putJsonOutcome(
        '/api/player/memory',
        {
          'position': {'seconds': seconds, 'updated_at': current.updatedAt},
        },
        params: {'video': 'item:$id'},
        epoch: epoch,
        verifyReceipt: (resp) =>
            _verifyMemoryPutResponse(
              resp,
              sentSeconds: seconds,
              sentUpdatedAt: current.updatedAt,
            ) !=
            null,
      );
      if (putRes != _WriteOutcome.ok) return putRes;
      final verified = _verifyMemoryPutResponse(
        putResp,
        sentSeconds: seconds,
        sentUpdatedAt: current.updatedAt,
      );
      if (verified == null) return _WriteOutcome.failed;
      var needAnotherPass = false;
      var reconciledLocal = false;
      await db.transaction(() async {
        if (!await _isActiveServerTx()) return;
        final latest = await _readOutbox('progress', entityKey);
        if (latest == null) return;
        if (latest.updatedAt == current.updatedAt &&
            (integer(latest.payload['position_ms']) ?? 0) == posMs &&
            _outboxCheckpointFinished(latest.payload) == checkpointFinished) {
          if (verified.authoritativeServer) {
            final remotePosMs = (verified.seconds * 1000).round();
            await db.customStatement(
              '''
              UPDATE playback_progress
              SET position_ms = ?, checkpoint_finished = 0, updated_at = ?
              WHERE asset_id = ? AND updated_at <= ?
              ''',
              [remotePosMs, verified.updatedAt, id, current.updatedAt],
            );
            reconciledLocal = true;
          }
          final nextPayload = Map<String, dynamic>.from(latest.payload)
            ..remove('ambiguous_position_updated_at')
            ..['position_pushed_at'] = verified.authoritativeServer
                ? verified.updatedAt
                : current.updatedAt;
          await _upsertOutbox(
            'progress',
            entityKey,
            nextPayload,
            latest.updatedAt,
          );
          _markMutated('progress', entityKey);
        } else {
          needAnotherPass = true;
        }
      });
      if (reconciledLocal) progressVersion++;
      if (!needAnotherPass) return _WriteOutcome.ok;
    }
    final latest = await _readOutbox('progress', entityKey);
    if (latest != null &&
        !_isPositionPushed(latest.payload, latest.updatedAt)) {
      return _WriteOutcome.pending;
    }
    return _WriteOutcome.ok;
  }

  Future<_WriteOutcome> _flushEntity(
    String domain,
    String entityKey, {
    int? requiredEpoch,
  }) {
    // 在入队前固定 epoch：既避免回填重发后、下一轮循环重新读取到新 epoch，
    // 也避免在 _serialized 排队等待期间「关闭再开启同步」切换 epoch 后被旧调用体读走。
    final epoch = requiredEpoch ?? _syncEpoch;
    // 旧 dislike 队列行与 watched 共用同一串行锁，防止与新反馈操作乱序交错。
    final lockKey = domain == 'dislike'
        ? 'watched:$entityKey'
        : '$domain:$entityKey';
    return _serialized(lockKey, () async {
      for (var attempt = 0; attempt < 3; attempt++) {
        if (!await isSyncEnabled()) return _WriteOutcome.cancelled;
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
            final ambCount = integer(current.payload['ambiguous_count']) ?? 0;
            if (ambCount > 0) {
              final basePlays = integer(
                current.payload['ambiguous_base_plays'],
              );
              final reconcileSeq = ++_remoteWatchFetchSeq;
              try {
                final item = await api.json('/api/item', {'id': '$id'});
                if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
                final serverPlays = _itemCounterInt(item, 'play_count');
                if (serverPlays == null) return _WriteOutcome.failed;
                final valuesConfirmed =
                    basePlays != null && (serverPlays - basePlays) >= ambCount;
                // Note: Peach API has no client idempotency key for /api/play, so
                // reconciliation relies on the aggregate play_count counter; a
                // concurrent external writer cannot be distinguished from our write.
                // 读到旧值不能证明请求未送达。保留原增量，等待后续对账。
                var updatedRemote = false;
                var clearedAmbiguous = false;
                await db.transaction(() async {
                  if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
                  if (_isStaleRemotePlay(id, reconcileSeq)) return;
                  final now = db.now;
                  await db.customStatement(
                    '''
                  INSERT INTO asset_watch_stats
                    (server_key, asset_id, remote_play_count, updated_at)
                  VALUES (?,?,?,?)
                  ON CONFLICT(server_key, asset_id) DO UPDATE SET
                    remote_play_count = excluded.remote_play_count,
                    updated_at = excluded.updated_at
                  ''',
                    [_serverKey, id, serverPlays, now],
                  );
                  _appliedRemotePlaySeq[id] = reconcileSeq;
                  updatedRemote = true;
                  if (!valuesConfirmed) return;
                  final latest = await _readOutbox('play', entityKey);
                  if (latest == null) return;
                  if ((integer(latest.payload['ambiguous_count']) ?? 0) !=
                          ambCount ||
                      integer(latest.payload['ambiguous_base_plays']) !=
                          basePlays) {
                    return;
                  }
                  final remCount = integer(latest.payload['count']) ?? 0;
                  if (remCount <= 0) {
                    await _clearOutboxIfUnchanged(
                      'play',
                      entityKey,
                      latest.updatedAt,
                      latest.rawPayload,
                    );
                  } else {
                    await _upsertOutbox('play', entityKey, {
                      'count': remCount,
                    }, latest.updatedAt);
                    _markMutated('play', entityKey);
                  }
                  clearedAmbiguous = true;
                });
                if (updatedRemote && !_disposed) onWatchStatsChanged?.call();
                if (clearedAmbiguous) continue;
                return _WriteOutcome.failed;
              } catch (_) {
                return _canWrite(epoch)
                    ? _WriteOutcome.failed
                    : _WriteOutcome.cancelled;
              }
            }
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
            // Always fetch a genuinely fresh pre-send baseline from GET /api/item
            // (never reuse cached remote_play_count) to minimize aggregate counter
            // drift before staging.
            final int preSendPlays;
            final baseSeq = ++_remoteWatchFetchSeq;
            try {
              final item = await api.json('/api/item', {'id': '$id'});
              if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
              final serverPlays = _itemCounterInt(item, 'play_count');
              if (serverPlays == null || _isStaleRemotePlay(id, baseSeq)) {
                return _WriteOutcome.failed;
              }
              var staleBaseline = false;
              await db.transaction(() async {
                if (!await _isActiveServerTx() || !_canWrite(epoch)) {
                  staleBaseline = true;
                  return;
                }
                if (_isStaleRemotePlay(id, baseSeq)) {
                  staleBaseline = true;
                  return;
                }
                await db.customStatement(
                  '''
                  INSERT INTO asset_watch_stats
                    (server_key, asset_id, remote_play_count, updated_at)
                  VALUES (?,?,?,?)
                  ON CONFLICT(server_key, asset_id) DO UPDATE SET
                    remote_play_count = excluded.remote_play_count,
                    updated_at = excluded.updated_at
                  ''',
                  [_serverKey, id, serverPlays, db.now],
                );
                _appliedRemotePlaySeq[id] = baseSeq;
              });
              if (staleBaseline) {
                return _canWrite(epoch)
                    ? _WriteOutcome.failed
                    : _WriteOutcome.cancelled;
              }
              preSendPlays = serverPlays;
            } catch (_) {
              return _canWrite(epoch)
                  ? _WriteOutcome.failed
                  : _WriteOutcome.cancelled;
            }
            // Durable pre-send transition BEFORE issuing POST /api/play.
            var staged = false;
            var hasAmbiguous = false;
            await db.transaction(() async {
              if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
              final latest = await _readOutbox('play', entityKey);
              if (latest == null) return;
              if ((integer(latest.payload['ambiguous_count']) ?? 0) > 0) {
                hasAmbiguous = true;
                return;
              }
              final curCount = integer(latest.payload['count']) ?? 0;
              if (curCount <= 0) {
                await _clearOutboxIfUnchanged(
                  'play',
                  entityKey,
                  latest.updatedAt,
                  latest.rawPayload,
                );
                return;
              }
              await _upsertOutbox('play', entityKey, {
                'count': curCount - 1,
                'ambiguous_count': 1,
                'ambiguous_base_plays': preSendPlays,
              }, latest.updatedAt);
              _markMutated('play', entityKey);
              staged = true;
            });
            if (hasAmbiguous) continue;
            if (!staged) {
              if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
              if (await _readOutbox('play', entityKey) == null) {
                return _WriteOutcome.ok;
              }
              continue;
            }
            final (result, _) = await _postJsonOutcome('/api/play', {
              'id': id,
            }, epoch: epoch);
            if (result == _WriteOutcome.uncertain ||
                result == _WriteOutcome.cancelled) {
              // Durable in-flight/ambiguous transition is already persisted in SQLite.
              return result == _WriteOutcome.cancelled
                  ? _WriteOutcome.cancelled
                  : _WriteOutcome.failed;
            }
            if (result != _WriteOutcome.ok) {
              // Proven pre-send failure or explicit verified Peach rejection (e.g. 409):
              // restore ONLY if the exact staged batch and baseline still match.
              await db.transaction(() async {
                if (!await _isActiveServerTx()) return;
                final latest = await _readOutbox('play', entityKey);
                if (latest == null) return;
                final curCount = integer(latest.payload['count']) ?? 0;
                final curAmb = integer(latest.payload['ambiguous_count']) ?? 0;
                final curAmbBase = integer(
                  latest.payload['ambiguous_base_plays'],
                );
                if (curAmb != 1 || curAmbBase != preSendPlays) return;
                await _upsertOutbox('play', entityKey, {
                  'count': curCount + 1,
                }, latest.updatedAt);
                _markMutated('play', entityKey);
              });
              return result;
            }
            var committed = false;
            await db.transaction(() async {
              if (!await _isActiveServerTx()) return;
              final latest = await _readOutbox('play', entityKey);
              if (latest == null) return;
              final curCount = integer(latest.payload['count']) ?? 0;
              final curAmb = integer(latest.payload['ambiguous_count']) ?? 0;
              final curAmbBase = integer(
                latest.payload['ambiguous_base_plays'],
              );
              if (curAmb != 1 || curAmbBase != preSendPlays) return;
              if (curCount <= 0) {
                await _clearOutboxIfUnchanged(
                  'play',
                  entityKey,
                  latest.updatedAt,
                  latest.rawPayload,
                );
              } else {
                await _upsertOutbox('play', entityKey, {
                  'count': curCount,
                }, latest.updatedAt);
                _markMutated('play', entityKey);
              }
              final now = db.now;
              await db.customStatement(
                '''
              INSERT INTO asset_watch_stats
                (server_key, asset_id, remote_play_count, last_played_at, updated_at)
              VALUES (?,?,1,?,?)
              ON CONFLICT(server_key, asset_id) DO UPDATE SET
                remote_play_count = asset_watch_stats.remote_play_count + 1,
                last_played_at = MAX(asset_watch_stats.last_played_at, excluded.last_played_at),
                updated_at = excluded.updated_at
              ''',
                [_serverKey, id, now, now],
              );
              committed = true;
            });
            if (committed && !_disposed) onWatchStatsChanged?.call();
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
              final baseO = integer(current.payload['ambiguous_base_o']);
              if (ambiguousStep != 0 && baseO == null) {
                // Legacy o outbox row without a persisted pre-send baseline:
                // never infer a baseline from the current server counter and
                // never resend the legacy step. Preserve it explicitly in
                // `legacy_ambiguous_step` so newer o actions can proceed safely.
                await db.transaction(() async {
                  if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
                  final latest = await _readOutbox('o', entityKey);
                  if (latest == null) return;
                  final latestAmb =
                      integer(latest.payload['ambiguous_step']) ?? 0;
                  final latestBase = integer(
                    latest.payload['ambiguous_base_o'],
                  );
                  if (latestAmb == 0 || latestBase != null) return;
                  final prevLegacy =
                      integer(latest.payload['legacy_ambiguous_step']) ?? 0;
                  final curDelta = integer(latest.payload['delta']) ?? 0;
                  await _upsertOutbox('o', entityKey, {
                    'delta': curDelta,
                    'legacy_ambiguous_step': prevLegacy + latestAmb,
                  }, latest.updatedAt);
                  _markMutated('o', entityKey);
                });
                continue;
              }
              if (ambiguousStep != 0 && baseO != null) {
                // Prior single step persisted in-flight or dropped with uncertain
                // receipt: reconcile via GET /api/item against persisted baseline.
                // Note: Peach API has no idempotency key for /api/feedback, so
                // reconciliation relies on the aggregate o_count counter.
                final reconcileSeq = ++_remoteWatchFetchSeq;
                try {
                  final item = await api.json('/api/item', {'id': '$id'});
                  if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
                  final serverO = _itemCounterInt(item, 'o_count');
                  if (serverO == null || _isStaleRemoteO(id, reconcileSeq)) {
                    return _WriteOutcome.failed;
                  }
                  final valuesConfirmed = ambiguousStep > 0
                      ? (serverO - baseO) >= ambiguousStep
                      : (baseO - serverO) >= (-ambiguousStep);
                  if (!valuesConfirmed) {
                    return _WriteOutcome.failed;
                  }
                  var clearedAmbiguous = false;
                  await db.transaction(() async {
                    if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
                    if (_isStaleRemoteO(id, reconcileSeq)) return;
                    final latest = await _readOutbox('o', entityKey);
                    if (latest == null) return;
                    if ((integer(latest.payload['ambiguous_step']) ?? 0) !=
                            ambiguousStep ||
                        integer(latest.payload['ambiguous_base_o']) != baseO) {
                      return;
                    }
                    _appliedRemoteOSeq[id] = reconcileSeq;
                    final remainingAfter =
                        integer(latest.payload['delta']) ?? 0;
                    final legacyAmb =
                        integer(latest.payload['legacy_ambiguous_step']) ?? 0;
                    if (legacyAmb == 0) {
                      final targetLocal = (serverO + remainingAfter).clamp(
                        0,
                        1 << 30,
                      );
                      await db.customStatement(
                        'INSERT OR REPLACE INTO asset_climax (asset_id, count, updated_at) VALUES (?,?,?)',
                        [id, targetLocal, db.now],
                      );
                      alignedClimax = true;
                    }
                    if (remainingAfter == 0 && legacyAmb == 0) {
                      await _clearOutboxIfUnchanged(
                        'o',
                        entityKey,
                        latest.updatedAt,
                        latest.rawPayload,
                      );
                    } else {
                      await _upsertOutbox('o', entityKey, {
                        'delta': remainingAfter,
                        if (legacyAmb != 0) 'legacy_ambiguous_step': legacyAmb,
                      }, latest.updatedAt);
                    }
                    _markMutated('o', entityKey);
                    clearedAmbiguous = true;
                  });
                  if (clearedAmbiguous) continue;
                  return _canWrite(epoch)
                      ? _WriteOutcome.failed
                      : _WriteOutcome.cancelled;
                } catch (_) {
                  return _canWrite(epoch)
                      ? _WriteOutcome.failed
                      : _WriteOutcome.cancelled;
                }
              }
              final remaining = integer(current.payload['delta']) ?? 0;
              final legacyAmbStep =
                  integer(current.payload['legacy_ambiguous_step']) ?? 0;
              if (remaining == 0) {
                if (legacyAmbStep != 0) {
                  // All new o deltas have been synced; keep the legacy
                  // unbaselined step preserved conservatively without resending.
                  return _WriteOutcome.failed;
                }
                await _clearOutboxIfUnchanged(
                  'o',
                  entityKey,
                  current.updatedAt,
                  current.rawPayload,
                );
                return _WriteOutcome.ok;
              }
              final step = remaining > 0 ? 1 : -1;
              // Always fetch a genuinely fresh pre-send baseline from GET /api/item.
              final int preSendO;
              final baseSeq = ++_remoteWatchFetchSeq;
              try {
                final item = await api.json('/api/item', {'id': '$id'});
                if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
                final serverO = _itemCounterInt(item, 'o_count');
                if (serverO == null || _isStaleRemoteO(id, baseSeq)) {
                  return _WriteOutcome.failed;
                }
                _appliedRemoteOSeq[id] = baseSeq;
                preSendO = serverO;
              } catch (_) {
                return _canWrite(epoch)
                    ? _WriteOutcome.failed
                    : _WriteOutcome.cancelled;
              }
              if (step < 0 && preSendO == 0) {
                // Server is already at 0; o-undo is a no-op and would be unconfirmable.
                await db.transaction(() async {
                  if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
                  final latest = await _readOutbox('o', entityKey);
                  if (latest == null) return;
                  if ((integer(latest.payload['ambiguous_step']) ?? 0) != 0) {
                    return;
                  }
                  final curDelta = integer(latest.payload['delta']) ?? 0;
                  final curLegacy =
                      integer(latest.payload['legacy_ambiguous_step']) ?? 0;
                  if (curDelta >= 0) return;
                  final nextDelta = curDelta - step;
                  if (nextDelta == 0 && curLegacy == 0) {
                    await _clearOutboxIfUnchanged(
                      'o',
                      entityKey,
                      latest.updatedAt,
                      latest.rawPayload,
                    );
                    await db.customStatement(
                      'INSERT OR REPLACE INTO asset_climax (asset_id, count, updated_at) VALUES (?,?,?)',
                      [id, 0, db.now],
                    );
                    alignedClimax = true;
                  } else {
                    await _upsertOutbox('o', entityKey, {
                      'delta': nextDelta,
                      if (curLegacy != 0) 'legacy_ambiguous_step': curLegacy,
                    }, latest.updatedAt);
                  }
                  _markMutated('o', entityKey);
                });
                continue;
              }
              // Durable pre-send transition BEFORE issuing POST /api/feedback (o / o-undo).
              var staged = false;
              await db.transaction(() async {
                if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
                final latest = await _readOutbox('o', entityKey);
                if (latest == null) return;
                if ((integer(latest.payload['ambiguous_step']) ?? 0) != 0) {
                  return;
                }
                final curDelta = integer(latest.payload['delta']) ?? 0;
                final curLegacy =
                    integer(latest.payload['legacy_ambiguous_step']) ?? 0;
                if (curDelta == 0 || (curDelta > 0 ? 1 : -1) != step) {
                  if (curDelta == 0 && curLegacy == 0) {
                    await _clearOutboxIfUnchanged(
                      'o',
                      entityKey,
                      latest.updatedAt,
                      latest.rawPayload,
                    );
                  }
                  return;
                }
                await _upsertOutbox('o', entityKey, {
                  'delta': curDelta - step,
                  'ambiguous_step': step,
                  'ambiguous_base_o': preSendO,
                  if (curLegacy != 0) 'legacy_ambiguous_step': curLegacy,
                }, latest.updatedAt);
                _markMutated('o', entityKey);
                staged = true;
              });
              if (!staged) {
                if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
                if (await _readOutbox('o', entityKey) == null) {
                  return _WriteOutcome.ok;
                }
                continue;
              }
              _inFlightClimaxKeys.add(entityKey);
              final postSeq = ++_remoteWatchFetchSeq;
              try {
                final (result, resp) = await _postJsonOutcome('/api/feedback', {
                  'id': id,
                  'kind': step > 0 ? 'o' : 'o-undo',
                }, epoch: epoch);
                if (result == _WriteOutcome.uncertain ||
                    result == _WriteOutcome.cancelled) {
                  // Durable in-flight/ambiguous transition is already persisted in SQLite.
                  return result == _WriteOutcome.cancelled
                      ? _WriteOutcome.cancelled
                      : _WriteOutcome.failed;
                }
                if (result != _WriteOutcome.ok) {
                  // Proven pre-send failure or explicit verified rejection:
                  // restore ONLY if the exact staged step and baseline still match.
                  await db.transaction(() async {
                    if (!await _isActiveServerTx()) return;
                    final latest = await _readOutbox('o', entityKey);
                    if (latest == null) return;
                    final curDelta = integer(latest.payload['delta']) ?? 0;
                    final curAmb =
                        integer(latest.payload['ambiguous_step']) ?? 0;
                    final curAmbBase = integer(
                      latest.payload['ambiguous_base_o'],
                    );
                    final curLegacy =
                        integer(latest.payload['legacy_ambiguous_step']) ?? 0;
                    if (curAmb != step || curAmbBase != preSendO) return;
                    final restoredDelta = curDelta + step;
                    if (restoredDelta == 0 && curLegacy == 0) {
                      await _clearOutboxIfUnchanged(
                        'o',
                        entityKey,
                        latest.updatedAt,
                        latest.rawPayload,
                      );
                    } else {
                      await _upsertOutbox('o', entityKey, {
                        'delta': restoredDelta,
                        if (curLegacy != 0) 'legacy_ambiguous_step': curLegacy,
                      }, latest.updatedAt);
                      _markMutated('o', entityKey);
                    }
                  });
                  return result;
                }
                stepsSent++;
                final serverO = _nonNegativeInt(resp?['o_count']);
                await db.transaction(() async {
                  if (!await _isActiveServerTx()) return;
                  final latest = await _readOutbox('o', entityKey);
                  if (latest == null) return;
                  final curAmb = integer(latest.payload['ambiguous_step']) ?? 0;
                  final curAmbBase = integer(
                    latest.payload['ambiguous_base_o'],
                  );
                  if (curAmb != step || curAmbBase != preSendO) return;
                  if (serverO != null && !_isStaleRemoteO(id, postSeq)) {
                    _appliedRemoteOSeq[id] = postSeq;
                  }
                  final remDelta = integer(latest.payload['delta']) ?? 0;
                  final curLegacy =
                      integer(latest.payload['legacy_ambiguous_step']) ?? 0;
                  if (remDelta == 0 && curLegacy == 0) {
                    await _clearOutboxIfUnchanged(
                      'o',
                      entityKey,
                      latest.updatedAt,
                      latest.rawPayload,
                    );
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
                      'delta': remDelta,
                      if (curLegacy != 0) 'legacy_ambiguous_step': curLegacy,
                    }, latest.updatedAt);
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
          // Step 1: Sync the newest resume checkpoint independently of any
          // ambiguous additive activity for the same asset.
          final resumeOutcome = await _syncResumeCheckpoint(
            id,
            entityKey,
            epoch: epoch,
          );
          if (resumeOutcome != _WriteOutcome.ok) return resumeOutcome;
          final current = await _readOutbox('progress', entityKey);
          if (current == null) return _WriteOutcome.ok;
          final curPayload = current.payload;
          final curRawPayload = current.rawPayload;
          final curUpdatedAt = current.updatedAt;
          final ambDelta = integer(curPayload['ambiguous_delta_ms']) ?? 0;
          final ambSeeks = integer(curPayload['ambiguous_seeks']) ?? 0;
          if (ambDelta > 0 || ambSeeks > 0) {
            // Prior /api/activity chunk persisted in-flight or dropped: reconcile
            // via GET /api/item. Clear ambiguous batch ONLY when a non-stale
            // response advances beyond a known pre-send baseline; otherwise
            // preserve it without blind re-POST.
            final baseSecs = curPayload['ambiguous_base_secs'] is num
                ? (curPayload['ambiguous_base_secs'] as num).toDouble()
                : null;
            final baseSeeks = integer(curPayload['ambiguous_base_seeks']);
            final reconcileSeq = ++_remoteWatchFetchSeq;
            try {
              final item = await api.json('/api/item', {'id': '$id'});
              if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
              final serverSecs = _itemCounterDouble(item, 'play_seconds');
              final serverSeeks = _itemCounterInt(item, 'seek_count');
              final serverMax = _ratioDouble(item['max_reached']);
              final serverLeave = _ratioDouble(item['leave_ratio']);
              if (serverSecs == null && serverSeeks == null) {
                await _syncResumeCheckpoint(id, entityKey, epoch: epoch);
                return _WriteOutcome.failed;
              }
              final expectedSecs = ambDelta / 1000.0;
              final tolerance = expectedSecs < 0.1 ? expectedSecs * 0.5 : 0.05;
              final secsConfirmed =
                  ambDelta <= 0 ||
                  (serverSecs != null &&
                      baseSecs != null &&
                      serverSecs > baseSecs &&
                      (serverSecs - baseSecs) >= expectedSecs - tolerance);
              final seeksConfirmed =
                  ambSeeks <= 0 ||
                  (serverSeeks != null &&
                      baseSeeks != null &&
                      (serverSeeks - baseSeeks) >= ambSeeks);
              final valuesConfirmed = secsConfirmed && seeksConfirmed;
              // Note: Peach API has no idempotency key for /api/activity, so
              // reconciliation relies on aggregate play_seconds/seek_count counters.
              // 读到旧值不能证明请求未送达。保留原增量，等待后续对账。
              var reconciled = false;
              var clearedAmbiguous = false;
              await db.transaction(() async {
                if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
                if (_isStaleRemoteActivity(id, reconcileSeq)) return;
                final now = db.now;
                await db.customStatement(
                  '''
                INSERT INTO asset_watch_stats
                  (server_key, asset_id, remote_play_seconds, remote_seek_count,
                   remote_max_reached, remote_leave_ratio, updated_at)
                VALUES (?,?,?,?,?,?,?)
                ON CONFLICT(server_key, asset_id) DO UPDATE SET
                  remote_play_seconds = COALESCE(?, asset_watch_stats.remote_play_seconds),
                  remote_seek_count = COALESCE(?, asset_watch_stats.remote_seek_count),
                  remote_max_reached = COALESCE(?, asset_watch_stats.remote_max_reached),
                  remote_leave_ratio = COALESCE(?, asset_watch_stats.remote_leave_ratio),
                  updated_at = excluded.updated_at
                ''',
                  [
                    _serverKey,
                    id,
                    serverSecs ?? 0.0,
                    serverSeeks ?? 0,
                    serverMax ?? 0.0,
                    serverLeave,
                    now,
                    serverSecs,
                    serverSeeks,
                    serverMax,
                    serverLeave,
                  ],
                );
                _appliedRemoteActivitySeq[id] = reconcileSeq;
                reconciled = true;
                if (!valuesConfirmed) return;
                final latest = await _readOutbox('progress', entityKey);
                if (latest == null) return;
                final latestAmbD =
                    integer(latest.payload['ambiguous_delta_ms']) ?? 0;
                final latestAmbS =
                    integer(latest.payload['ambiguous_seeks']) ?? 0;
                final latestAmbBaseSecs =
                    latest.payload['ambiguous_base_secs'] is num
                    ? (latest.payload['ambiguous_base_secs'] as num).toDouble()
                    : null;
                final latestAmbBaseSeeks = integer(
                  latest.payload['ambiguous_base_seeks'],
                );
                if (latestAmbD != ambDelta ||
                    latestAmbS != ambSeeks ||
                    (ambDelta > 0 && latestAmbBaseSecs != baseSecs) ||
                    (ambSeeks > 0 && latestAmbBaseSeeks != baseSeeks)) {
                  return;
                }
                final remDelta = integer(latest.payload['delta_ms']) ?? 0;
                final remSeeks = integer(latest.payload['seeks']) ?? 0;
                final positionSynced = _isPositionPushed(
                  latest.payload,
                  latest.updatedAt,
                );
                final nextPayload = Map<String, dynamic>.from(latest.payload)
                  ..remove('ambiguous_delta_ms')
                  ..remove('ambiguous_seeks')
                  ..remove('ambiguous_base_secs')
                  ..remove('ambiguous_base_seeks')
                  ..remove('ambiguous_position_updated_at');
                if (remDelta == 0 && remSeeks == 0 && positionSynced) {
                  await _clearOutboxIfUnchanged(
                    'progress',
                    entityKey,
                    latest.updatedAt,
                    latest.rawPayload,
                  );
                } else {
                  await _upsertOutbox(
                    'progress',
                    entityKey,
                    nextPayload,
                    latest.updatedAt,
                  );
                  _markMutated('progress', entityKey);
                }
                clearedAmbiguous = true;
              });
              if (reconciled && !_disposed) onWatchStatsChanged?.call();
              if (clearedAmbiguous) {
                if (await _readOutbox('progress', entityKey) == null) {
                  return _WriteOutcome.ok;
                }
                continue;
              }
              // Push any newer resume checkpoint that arrived during GET /api/item.
              await _syncResumeCheckpoint(id, entityKey, epoch: epoch);
              return _WriteOutcome.failed;
            } catch (_) {
              return _canWrite(epoch)
                  ? _WriteOutcome.failed
                  : _WriteOutcome.cancelled;
            }
          }
          final posMs = integer(curPayload['position_ms']) ?? 0;
          final durMs = integer(curPayload['duration_ms']) ?? 0;
          final ended = flag(curPayload['ended']);
          final totalDelta = integer(curPayload['delta_ms']) ?? 0;
          final totalSeeks = integer(curPayload['seeks']) ?? 0;
          const maxDeltaMs = 86400 * 1000;
          const maxSeeksPerChunk = 10000;
          final chunkDelta = totalDelta.clamp(0, maxDeltaMs);
          final chunkSeeks = totalSeeks.clamp(0, maxSeeksPerChunk);
          if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
          double? preSendSecs;
          int? preSendSeeks;
          if (chunkDelta > 0 || chunkSeeks > 0) {
            // Always fetch a genuinely fresh pre-send baseline from GET /api/item
            // (never reuse cached remote_play_seconds/remote_seek_count).
            final baseSeq = ++_remoteWatchFetchSeq;
            try {
              final item = await api.json('/api/item', {'id': '$id'});
              if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
              final serverSecs = _itemCounterDouble(item, 'play_seconds');
              final serverSeeks = _itemCounterInt(item, 'seek_count');
              if ((chunkDelta > 0 && serverSecs == null) ||
                  (chunkSeeks > 0 && serverSeeks == null) ||
                  _isStaleRemoteActivity(id, baseSeq)) {
                return _WriteOutcome.failed;
              }
              var staleBaseline = false;
              await db.transaction(() async {
                if (!await _isActiveServerTx() || !_canWrite(epoch)) {
                  staleBaseline = true;
                  return;
                }
                if (_isStaleRemoteActivity(id, baseSeq)) {
                  staleBaseline = true;
                  return;
                }
                await db.customStatement(
                  '''
                  INSERT INTO asset_watch_stats
                    (server_key, asset_id, remote_play_seconds, remote_seek_count, updated_at)
                  VALUES (?,?,?,?,?)
                  ON CONFLICT(server_key, asset_id) DO UPDATE SET
                    remote_play_seconds = COALESCE(?, asset_watch_stats.remote_play_seconds),
                    remote_seek_count = COALESCE(?, asset_watch_stats.remote_seek_count),
                    updated_at = excluded.updated_at
                  ''',
                  [
                    _serverKey,
                    id,
                    serverSecs ?? 0.0,
                    serverSeeks ?? 0,
                    db.now,
                    serverSecs,
                    serverSeeks,
                  ],
                );
                _appliedRemoteActivitySeq[id] = baseSeq;
              });
              if (staleBaseline) {
                return _canWrite(epoch)
                    ? _WriteOutcome.failed
                    : _WriteOutcome.cancelled;
              }
              preSendSecs = serverSecs;
              preSendSeeks = serverSeeks;
            } catch (_) {
              // 发送前取不到所需基线：跳过本次 POST，保留增量待下次重试。
              return _canWrite(epoch)
                  ? _WriteOutcome.failed
                  : _WriteOutcome.cancelled;
            }
          }
          // Durable pre-send transition BEFORE issuing additive POST /api/activity.
          var stagedDelta = 0;
          var stagedSeeks = 0;
          if (chunkDelta > 0 || chunkSeeks > 0) {
            var hasAmbiguous = false;
            var staged = false;
            await db.transaction(() async {
              if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
              final latest = await _readOutbox('progress', entityKey);
              if (latest == null) return;
              if ((integer(latest.payload['ambiguous_delta_ms']) ?? 0) > 0 ||
                  (integer(latest.payload['ambiguous_seeks']) ?? 0) > 0) {
                hasAmbiguous = true;
                return;
              }
              final latestDelta = integer(latest.payload['delta_ms']) ?? 0;
              final latestSeeks = integer(latest.payload['seeks']) ?? 0;
              stagedDelta = latestDelta < chunkDelta ? latestDelta : chunkDelta;
              stagedSeeks = latestSeeks < chunkSeeks ? latestSeeks : chunkSeeks;
              if (stagedDelta == 0 && stagedSeeks == 0) return;
              final nextPayload = Map<String, dynamic>.from(latest.payload)
                ..['delta_ms'] = latestDelta - stagedDelta
                ..['seeks'] = latestSeeks - stagedSeeks;
              if (stagedDelta > 0) {
                nextPayload['ambiguous_delta_ms'] = stagedDelta;
                if (preSendSecs != null) {
                  nextPayload['ambiguous_base_secs'] = preSendSecs;
                }
              }
              if (stagedSeeks > 0) {
                nextPayload['ambiguous_seeks'] = stagedSeeks;
                if (preSendSeeks != null) {
                  nextPayload['ambiguous_base_seeks'] = preSendSeeks;
                }
              }
              await _upsertOutbox(
                'progress',
                entityKey,
                nextPayload,
                latest.updatedAt,
              );
              _markMutated('progress', entityKey);
              staged = true;
            });
            if (hasAmbiguous) continue;
            if (!staged) {
              if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
              if (await _readOutbox('progress', entityKey) == null) {
                return _WriteOutcome.ok;
              }
              continue;
            }
          }
          final activitySeq = ++_remoteWatchFetchSeq;
          _inFlightProgressAssetIds.add(id);
          var reconciledStats = false;
          try {
            final (actRes, actResp) = await _postJsonOutcome('/api/activity', {
              'id': id,
              'position': (posMs / 1000).clamp(0.0, 604800.0),
              'duration': (durMs / 1000).clamp(0.0, 604800.0),
              'delta': stagedDelta / 1000,
              'ended': ended,
              'seeks': stagedSeeks,
            }, epoch: epoch);
            if (actRes == _WriteOutcome.uncertain ||
                actRes == _WriteOutcome.cancelled) {
              // Durable in-flight/ambiguous transition is already persisted in SQLite.
              if (actRes != _WriteOutcome.cancelled) {
                await _syncResumeCheckpoint(id, entityKey, epoch: epoch);
              }
              return actRes == _WriteOutcome.cancelled
                  ? _WriteOutcome.cancelled
                  : _WriteOutcome.failed;
            }
            if (actRes != _WriteOutcome.ok) {
              // Proven pre-send failure or explicit verified rejection:
              // restore ONLY if the exact staged batch and baselines still match.
              if (stagedDelta > 0 || stagedSeeks > 0) {
                await db.transaction(() async {
                  if (!await _isActiveServerTx()) return;
                  final latest = await _readOutbox('progress', entityKey);
                  if (latest == null) return;
                  final curDelta = integer(latest.payload['delta_ms']) ?? 0;
                  final curSeeks = integer(latest.payload['seeks']) ?? 0;
                  final curAmbD =
                      integer(latest.payload['ambiguous_delta_ms']) ?? 0;
                  final curAmbS =
                      integer(latest.payload['ambiguous_seeks']) ?? 0;
                  final curAmbBaseSecs =
                      latest.payload['ambiguous_base_secs'] is num
                      ? (latest.payload['ambiguous_base_secs'] as num)
                            .toDouble()
                      : null;
                  final curAmbBaseSeeks = integer(
                    latest.payload['ambiguous_base_seeks'],
                  );
                  if (curAmbD != stagedDelta ||
                      curAmbS != stagedSeeks ||
                      (stagedDelta > 0 && curAmbBaseSecs != preSendSecs) ||
                      (stagedSeeks > 0 && curAmbBaseSeeks != preSendSeeks)) {
                    return;
                  }
                  final nextPayload = Map<String, dynamic>.from(latest.payload)
                    ..['delta_ms'] = curDelta + stagedDelta
                    ..['seeks'] = curSeeks + stagedSeeks
                    ..remove('ambiguous_delta_ms')
                    ..remove('ambiguous_base_secs')
                    ..remove('ambiguous_seeks')
                    ..remove('ambiguous_base_seeks');
                  await _upsertOutbox(
                    'progress',
                    entityKey,
                    nextPayload,
                    latest.updatedAt,
                  );
                  _markMutated('progress', entityKey);
                });
              }
              return actRes;
            }
            await db.transaction(() async {
              if (!await _isActiveServerTx()) return;
              final latest = await _readOutbox('progress', entityKey);
              if (latest == null) return;
              final latestDelta = integer(latest.payload['delta_ms']) ?? 0;
              final latestSeeks = integer(latest.payload['seeks']) ?? 0;
              final latestAmbD =
                  integer(latest.payload['ambiguous_delta_ms']) ?? 0;
              final latestAmbS =
                  integer(latest.payload['ambiguous_seeks']) ?? 0;
              final latestAmbBaseSecs =
                  latest.payload['ambiguous_base_secs'] is num
                  ? (latest.payload['ambiguous_base_secs'] as num).toDouble()
                  : null;
              final latestAmbBaseSeeks = integer(
                latest.payload['ambiguous_base_seeks'],
              );
              final stagedMatches = stagedDelta == 0 && stagedSeeks == 0
                  ? (latestAmbD == 0 && latestAmbS == 0)
                  : (latestAmbD == stagedDelta &&
                        latestAmbS == stagedSeeks &&
                        (stagedDelta <= 0 ||
                            latestAmbBaseSecs == preSendSecs) &&
                        (stagedSeeks <= 0 ||
                            latestAmbBaseSeeks == preSendSeeks));
              if (!stagedMatches) return;
              final positionSynced = _isPositionPushed(
                latest.payload,
                latest.updatedAt,
              );
              final isSameNonAdditive =
                  stagedDelta == 0 &&
                  stagedSeeks == 0 &&
                  latest.updatedAt == curUpdatedAt &&
                  latest.rawPayload == curRawPayload;
              if ((isSameNonAdditive || positionSynced) &&
                  latestDelta == 0 &&
                  latestSeeks == 0) {
                await _clearOutboxIfUnchanged(
                  'progress',
                  entityKey,
                  latest.updatedAt,
                  latest.rawPayload,
                );
              } else {
                final nextPayload = Map<String, dynamic>.from(latest.payload)
                  ..['delta_ms'] = latestDelta
                  ..['seeks'] = latestSeeks
                  ..remove('ambiguous_delta_ms')
                  ..remove('ambiguous_base_secs')
                  ..remove('ambiguous_seeks')
                  ..remove('ambiguous_base_seeks')
                  ..remove('ambiguous_position_updated_at');
                await _upsertOutbox(
                  'progress',
                  entityKey,
                  nextPayload,
                  latest.updatedAt,
                );
                _markMutated('progress', entityKey);
              }
              final serverSecs = _nonNegativeDouble(actResp?['play_seconds']);
              final serverSeeks = _nonNegativeInt(actResp?['seek_count']);
              final serverMax = _ratioDouble(actResp?['max_reached']);
              final serverLeave = _ratioDouble(actResp?['leave_ratio']);
              if (!_isStaleRemoteActivity(id, activitySeq) &&
                  (serverSecs != null ||
                      serverSeeks != null ||
                      serverMax != null ||
                      serverLeave != null)) {
                final now = db.now;
                await db.customStatement(
                  '''
                INSERT INTO asset_watch_stats
                  (server_key, asset_id, remote_play_seconds, remote_seek_count,
                   remote_max_reached, remote_leave_ratio, duration_seconds, last_played_at, updated_at)
                VALUES (?,?,?,?,?,?,?,?,?)
                ON CONFLICT(server_key, asset_id) DO UPDATE SET
                  remote_play_seconds = COALESCE(?, asset_watch_stats.remote_play_seconds),
                  remote_seek_count = COALESCE(?, asset_watch_stats.remote_seek_count),
                  remote_max_reached = COALESCE(?, asset_watch_stats.remote_max_reached),
                  remote_leave_ratio = COALESCE(?, asset_watch_stats.remote_leave_ratio),
                  duration_seconds = CASE
                    WHEN excluded.duration_seconds > 0 THEN excluded.duration_seconds
                    ELSE asset_watch_stats.duration_seconds
                  END,
                  updated_at = excluded.updated_at
                ''',
                  [
                    _serverKey,
                    id,
                    serverSecs ?? 0.0,
                    serverSeeks ?? 0,
                    serverMax ?? 0.0,
                    serverLeave,
                    durMs > 0 ? durMs / 1000.0 : 0.0,
                    now,
                    now,
                    serverSecs,
                    serverSeeks,
                    serverMax,
                    serverLeave,
                  ],
                );
                _appliedRemoteActivitySeq[id] = activitySeq;
                reconciledStats = true;
              }
            });
          } finally {
            _inFlightProgressAssetIds.remove(id);
          }
          if (reconciledStats && !_disposed) onWatchStatsChanged?.call();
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
              : await _ensureServerFeedback(id, payload, epoch: epoch);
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
        } else if (domain == 'like') {
          final id = int.tryParse(entityKey);
          outcome = id == null
              ? _WriteOutcome.ok
              : await _ensureServerLiked(
                  id,
                  flag(payload['liked']),
                  epoch: epoch,
                );
        } else if (domain == 'dislike') {
          // 兼容旧队列行：统一走 _ensureServerFeedback。
          final id = int.tryParse(entityKey);
          outcome = id == null
              ? _WriteOutcome.ok
              : await _ensureServerFeedback(id, {
                  'feedback': flag(payload['disliked']) ? 'dislike' : 'none',
                }, epoch: epoch);
        } else if (domain == 'rate') {
          final id = int.tryParse(entityKey);
          outcome = id == null
              ? _WriteOutcome.ok
              : await _ensureServerRating(
                  id,
                  integer(payload['value']) ?? 0,
                  epoch: epoch,
                );
        } else if (domain == 'subtitle') {
          final id = int.tryParse(entityKey);
          outcome = id == null
              ? _WriteOutcome.ok
              : await _ensureServerSubtitleMemory(id, payload, epoch: epoch);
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
  }

  Future<void> _mirrorCatalogSeen(List<Json> rows, int startRev) async {
    if (_disposed) return;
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
      if (!await _isActiveServerTx()) return;
      final pendingWatched = await _pendingOutboxKeys('watched');
      final pendingDislike = await _pendingOutboxKeys('dislike');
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
            pendingDislike.contains(key) ||
            _mutatedSince('watched', key, startRev)) {
          continue;
        }
        if (!existingWatched.contains(entry.key)) changed = true;
        await db.customStatement(
          '''
          INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, checkpoint_finished, updated_at)
          VALUES (?,0,?,1,1,?)
          ON CONFLICT(asset_id) DO UPDATE SET
            duration_ms = CASE WHEN playback_progress.duration_ms > 0 THEN playback_progress.duration_ms ELSE excluded.duration_ms END,
            finished = 1
          ''',
          [entry.key, entry.value, db.now],
        );
        await db.customStatement(
          'UPDATE asset_feedback SET disliked=0, updated_at=? WHERE server_key=? AND asset_id=? AND disliked=1',
          [db.now, _serverKey, entry.key],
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
    int fetchSeq,
  ) async {
    if (_disposed) return;
    final key = '$id';
    var watchedChanged = false;
    var savedChanged = false;
    var climaxChanged = false;
    var watchStatsChanged = false;
    await db.transaction(() async {
      if (!await _isActiveServerTx()) return;
      final remotePlays = _itemCounterInt(data, 'play_count');
      final remoteSecs = _itemCounterDouble(data, 'play_seconds');
      final remoteSeeks = _itemCounterInt(data, 'seek_count');
      final remoteMax = _ratioDouble(data['max_reached']);
      final remoteLeave = _ratioDouble(data['leave_ratio']);
      final acceptPlay =
          remotePlays != null &&
          !_isStaleRemotePlay(id, fetchSeq) &&
          !_mutatedSince('play', key, startRev) &&
          await _readOutbox('play', key) == null;
      final acceptAct =
          (remoteSecs != null ||
              remoteSeeks != null ||
              remoteMax != null ||
              remoteLeave != null) &&
          !_isStaleRemoteActivity(id, fetchSeq) &&
          !_mutatedSince('progress', key, startRev) &&
          await _readOutbox('progress', key) == null;
      if (acceptPlay || acceptAct) {
        final existing = await db
            .customSelect(
              '''
              SELECT remote_play_count, remote_play_seconds, remote_seek_count,
                     remote_max_reached, remote_leave_ratio, duration_seconds
              FROM asset_watch_stats WHERE server_key=? AND asset_id=?
              ''',
              variables: [Variable(_serverKey), Variable(id)],
            )
            .getSingleOrNull();
        final curRemotePlays = existing?.read<int>('remote_play_count') ?? 0;
        final curRemoteSecs =
            existing?.read<double>('remote_play_seconds') ?? 0.0;
        final curRemoteSeeks = existing?.read<int>('remote_seek_count') ?? 0;
        final curRemoteMax =
            existing?.read<double>('remote_max_reached') ?? 0.0;
        final curRemoteLeave = existing?.readNullable<double>(
          'remote_leave_ratio',
        );
        final nextPlays = acceptPlay ? remotePlays : curRemotePlays;
        final nextSecs = (acceptAct && remoteSecs != null)
            ? remoteSecs
            : curRemoteSecs;
        final nextSeeks = (acceptAct && remoteSeeks != null)
            ? remoteSeeks
            : curRemoteSeeks;
        final nextMax = (acceptAct && remoteMax != null)
            ? remoteMax
            : curRemoteMax;
        final nextLeave = (acceptAct && remoteLeave != null)
            ? remoteLeave
            : curRemoteLeave;
        final assetDur = (asset.duration ?? 0).toDouble();
        final hasValue =
            nextPlays > 0 || nextSecs > 0 || nextSeeks > 0 || nextMax > 0;
        final diff =
            nextPlays != curRemotePlays ||
            (nextSecs - curRemoteSecs).abs() >= 0.001 ||
            nextSeeks != curRemoteSeeks ||
            (nextMax - curRemoteMax).abs() >= 0.005 ||
            nextLeave != curRemoteLeave;
        if (acceptPlay) _appliedRemotePlaySeq[id] = fetchSeq;
        if (acceptAct) _appliedRemoteActivitySeq[id] = fetchSeq;
        if (diff && (hasValue || existing != null)) {
          final now = db.now;
          await db.customStatement(
            '''
            INSERT INTO asset_watch_stats
              (server_key, asset_id, remote_play_count, remote_play_seconds, remote_seek_count,
               remote_max_reached, remote_leave_ratio, duration_seconds, updated_at)
            VALUES (?,?,?,?,?,?,?,?,?)
            ON CONFLICT(server_key, asset_id) DO UPDATE SET
              remote_play_count = excluded.remote_play_count,
              remote_play_seconds = excluded.remote_play_seconds,
              remote_seek_count = excluded.remote_seek_count,
              remote_max_reached = excluded.remote_max_reached,
              remote_leave_ratio = excluded.remote_leave_ratio,
              duration_seconds = CASE
                WHEN excluded.duration_seconds > 0 THEN excluded.duration_seconds
                ELSE asset_watch_stats.duration_seconds
              END,
              updated_at = excluded.updated_at
            ''',
            [
              _serverKey,
              id,
              nextPlays,
              nextSecs,
              nextSeeks,
              nextMax,
              nextLeave,
              assetDur > 0 ? assetDur : 0.0,
              now,
            ],
          );
          watchStatsChanged = true;
        }
      }
      if (data.containsKey('o_count') &&
          !_isStaleRemoteO(id, fetchSeq) &&
          !_mutatedSince('o', key, startRev) &&
          await _readOutbox('o', key) == null) {
        final parsedO = _itemCounterInt(data, 'o_count');
        if (parsedO != null) {
          _appliedRemoteOSeq[id] = fetchSeq;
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
      final freshFeedbackSeq = fetchSeq >= (_appliedRemoteFeedbackSeq[id] ?? 0);
      final acceptFeedback =
          freshFeedbackSeq &&
          data.containsKey('feedback') &&
          !_mutatedSince('watched', key, startRev) &&
          await _readOutbox('watched', key) == null &&
          await _readOutbox('dislike', key) == null;
      if (acceptFeedback) {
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
      final acceptLike =
          freshFeedbackSeq &&
          data.containsKey('liked') &&
          !_mutatedSince('like', key, startRev) &&
          await _readOutbox('like', key) == null;
      final acceptDislike = acceptFeedback;
      final acceptRate =
          freshFeedbackSeq &&
          data.containsKey('rating') &&
          !_mutatedSince('rate', key, startRev) &&
          await _readOutbox('rate', key) == null;
      if (acceptLike || acceptDislike || acceptRate) {
        _appliedRemoteFeedbackSeq[id] = fetchSeq;
        final existing = await db
            .customSelect(
              'SELECT liked, disliked, rating FROM asset_feedback WHERE server_key=? AND asset_id=?',
              variables: [Variable(_serverKey), Variable(id)],
            )
            .getSingleOrNull();
        final curLiked = existing?.read<int>('liked') == 1;
        final curDisliked = existing?.read<int>('disliked') == 1;
        final curRating = existing?.read<int>('rating') ?? 0;
        final nextLiked = acceptLike ? flag(data['liked']) : curLiked;
        final nextDisliked = acceptDislike
            ? string(data['feedback']).trim() == 'dislike'
            : curDisliked;
        final nextRating = acceptRate
            ? (integer(data['rating']) ?? 0).clamp(0, 100)
            : curRating;
        if (existing != null || nextLiked || nextDisliked || nextRating > 0) {
          if (nextLiked != curLiked ||
              nextDisliked != curDisliked ||
              nextRating != curRating) {
            await db.customStatement(
              '''
              INSERT INTO asset_feedback (server_key, asset_id, liked, disliked, rating, updated_at)
              VALUES (?,?,?,?,?,?)
              ON CONFLICT(server_key, asset_id) DO UPDATE SET
                liked = excluded.liked,
                disliked = excluded.disliked,
                rating = excluded.rating,
                updated_at = excluded.updated_at
              ''',
              [
                _serverKey,
                id,
                nextLiked ? 1 : 0,
                nextDisliked ? 1 : 0,
                nextRating,
                db.now,
              ],
            );
          }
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
    if (watchStatsChanged) {
      onWatchStatsChanged?.call();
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

  Future<void> _cacheLibraryRows(List<Json> rows, {int? epoch}) async {
    if (_disposed || rows.isEmpty) return;
    if (epoch != null && !_canWrite(epoch)) return;
    await db.transaction(() async {
      if (!await _isActiveServerTx() || (epoch != null && !_canWrite(epoch))) {
        return;
      }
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
    if (_disposed || !await isSyncEnabled()) return 0;
    final startRev = _localRev;
    try {
      if (kind == 'want') {
        final data = await api.json('/api/wants');
        if (_disposed) return 0;
        var pulled = 0;
        await db.transaction(() async {
          if (!await _isActiveServerTx()) return;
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
        if (pulled > 0 && !_disposed) onSavedChanged?.call();
        return pulled;
      }
      if (kind == 'later') {
        final fetched = await _fetchAllStateItems('later');
        if (_disposed) return 0;
        final rows = fetched.matched;
        await _cacheLibraryRows(rows);
        var pulled = 0;
        await db.transaction(() async {
          if (!await _isActiveServerTx()) return;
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
        if (pulled > 0 && !_disposed) onSavedChanged?.call();
        return pulled;
      }
    } catch (_) {
      // Passive pull is best-effort.
    }
    return 0;
  }

  Future<SyncReport> syncWithPeach({bool manual = true}) async {
    if (!await isSyncEnabled()) {
      throw const PeachFailure('请先开启「同步观影记录到 Peach」');
    }
    final epoch = _syncEpoch;
    final inflight = _activeSync;
    if (inflight != null && _activeSyncEpoch == epoch) {
      return inflight;
    }
    final future = _runSyncWithPeach(epoch, manual: manual);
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
      await syncWithPeach(manual: false);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<SyncReport> _runSyncWithPeach(
    int epoch, {
    required bool manual,
  }) async {
    if (!manual || !_serverReadOnly) {
      return _executeSyncWithPeach(epoch);
    }
    final probeGen = ++_manualProbeGen;
    _readOnlyProbeAllowed = true;
    try {
      return await runZoned(
        () => _executeSyncWithPeach(epoch),
        zoneValues: {_manualProbeZoneKey: probeGen},
      );
    } finally {
      if (_manualProbeGen == probeGen) {
        _readOnlyProbeAllowed = false;
      }
    }
  }

  Future<SyncReport> _executeSyncWithPeach(int epoch) async {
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
        pulledWatchStats = 0,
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
        if (!_canWrite(epoch) || _writesPausedByReadOnly) break;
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
            case 'like':
            case 'dislike':
            case 'rate':
            case 'subtitle':
              pushedWatched++;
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
        if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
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
        if (!_canWrite(epoch) || _writesPausedByReadOnly) break;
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
      await _cacheLibraryRows(remoteLaterRows, epoch: epoch);
      final remoteLaterIds = <int>{};
      var localLaterKeys = <String>{};
      await db.transaction(() async {
        if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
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
          if (!_canWrite(epoch) || _writesPausedByReadOnly) break;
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
      await _cacheLibraryRows(remoteSeenRows, epoch: epoch);
      final remoteSeenIds = <int>{};
      var localWatchedIds = <int>{};
      await db.transaction(() async {
        if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
        final pendingWatched = await _pendingOutboxKeys('watched');
        final pendingDislike = await _pendingOutboxKeys('dislike');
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
              pendingDislike.contains(key) ||
              _mutatedSince('watched', key, watchedStartRev)) {
            continue;
          }
          if (!localWatchedIds.contains(id)) {
            await db.customStatement(
              '''
              INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, checkpoint_finished, updated_at)
              VALUES (?,0,?,1,1,?)
              ON CONFLICT(asset_id) DO UPDATE SET
                duration_ms = CASE WHEN playback_progress.duration_ms > 0 THEN playback_progress.duration_ms ELSE excluded.duration_ms END,
                finished = 1
              ''',
              [id, milliseconds(row['duration']), db.now],
            );
            pulledWatched++;
          }
          await db.customStatement(
            'UPDATE asset_feedback SET disliked=0, updated_at=? WHERE server_key=? AND asset_id=? AND disliked=1',
            [db.now, _serverKey, id],
          );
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
              'UPDATE playback_progress SET finished=0, checkpoint_finished=0 WHERE asset_id=?',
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
          if (!_canWrite(epoch) || _writesPausedByReadOnly) break;
          if (flushedWatchedIds.contains(id) || remoteSeenIds.contains(id)) {
            continue;
          }
          final outcome = await _serialized('watched:$id', () async {
            if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
            if (await _readOutbox('watched', '$id') != null) {
              return _WriteOutcome.pending;
            }
            if (!await isWatched(id)) return _WriteOutcome.cancelled;
            return _ensureServerFeedback(id, const {
              'watched': true,
              'feedback': 'seen',
            }, epoch: epoch);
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
        if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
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
            final serverO = _itemCounterInt(item, 'o_count');
            if (serverO == null) continue;
            final clamped = serverO.clamp(0, 1 << 30);
            await db.transaction(() async {
              if (!await _isActiveServerTx() ||
                  !_canWrite(epoch) ||
                  _mutatedSince('o', key, climaxStartRev) ||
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
          if (!_canWrite(epoch) || _writesPausedByReadOnly) break;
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
            final serverO = _itemCounterInt(item, 'o_count');
            if (serverO == null) return _WriteOutcome.failed;
            final diff = liveCount - serverO.clamp(0, 1 << 30);
            if (diff <= 0) return _WriteOutcome.ok;
            await db.transaction(() async {
              if (!await _isActiveServerTx() ||
                  !_canWrite(epoch) ||
                  await _readOutbox('o', key) != null) {
                return;
              }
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
          final progressOutbox = await _readOutbox('progress', key);
          final hasUnpushedResume =
              progressOutbox != null &&
              !_isPositionPushed(
                progressOutbox.payload,
                progressOutbox.updatedAt,
              );
          if (!await _isActiveServerTx() ||
              !_canWrite(epoch) ||
              _mutatedSince('progress', key, progressStartRev) ||
              _mutatedSince('watched', key, progressStartRev) ||
              hasUnpushedResume ||
              await _readOutbox('watched', key) != null) {
            return;
          }
          final row = await db
              .customSelect(
                'SELECT position_ms, finished, checkpoint_finished, updated_at FROM playback_progress WHERE asset_id=?',
                variables: [Variable(id)],
              )
              .getSingleOrNull();
          final remoteTs = r.updatedAt > 0 ? r.updatedAt : db.now;
          if (row != null &&
              (row.read<int>('checkpoint_finished') == 1 ||
                  row.read<int>('updated_at') >= remoteTs ||
                  row.read<int>('position_ms') == r.positionMs)) {
            return;
          }
          await db.customStatement(
            '''
            INSERT INTO playback_progress (asset_id, position_ms, duration_ms, finished, checkpoint_finished, updated_at)
            VALUES (?,?,?,0,0,?)
            ON CONFLICT(asset_id) DO UPDATE SET
              position_ms = excluded.position_ms,
              duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE playback_progress.duration_ms END,
              checkpoint_finished = 0,
              updated_at = excluded.updated_at
            WHERE playback_progress.checkpoint_finished = 0 AND excluded.updated_at > playback_progress.updated_at
            ''',
            [id, r.positionMs, r.durationMs, remoteTs],
          );
          final cleanTitle = r.asset.title.trim();
          if (cleanTitle.isNotEmpty) {
            await db.customStatement(
              'INSERT OR REPLACE INTO play_titles VALUES (?,?)',
              [id, cleanTitle],
            );
          }
          applied = true;
        });
        if (applied) {
          pulledProgress++;
        }
      }

      final localProgressRows = await db
          .customSelect(
            'SELECT asset_id FROM playback_progress ORDER BY updated_at DESC LIMIT 30',
          )
          .get();
      for (final r in localProgressRows) {
        if (!_canWrite(epoch) || _writesPausedByReadOnly) break;
        final id = r.read<int>('asset_id');
        if (flushedProgressIds.contains(id)) continue;
        final outcome = await _serialized('progress:$id', () async {
          if (!_canWrite(epoch)) return _WriteOutcome.cancelled;
          final outbox = await _readOutbox('progress', '$id');
          final live = await localProgress(id);
          if (live == null ||
              (live.positionMs <= 0 && !live.checkpointFinished)) {
            return _WriteOutcome.cancelled;
          }
          final localUpdatedAt = live.updatedAt > 0 ? live.updatedAt : db.now;
          var checkpointPosMs = live.positionMs;
          var checkpointFinished = live.checkpointFinished;
          var checkpointUpdatedAt = localUpdatedAt;
          if (outbox != null) {
            final pushedAt = _pushedPositionAt(outbox.payload);
            if (pushedAt != null && pushedAt >= localUpdatedAt) {
              return _WriteOutcome.cancelled;
            }
            final outboxPos = integer(outbox.payload['position_ms']) ?? 0;
            final outboxFinished = _outboxCheckpointFinished(outbox.payload);
            if (outbox.updatedAt >= localUpdatedAt) {
              checkpointPosMs = outboxPos;
              checkpointFinished = outboxFinished;
              checkpointUpdatedAt = outbox.updatedAt;
            }
          }
          final remote = remoteRecent[id];
          if (remote != null && remote.updatedAt >= checkpointUpdatedAt) {
            return _WriteOutcome.cancelled;
          }
          final seconds = checkpointFinished
              ? 0.0
              : (checkpointPosMs / 1000).clamp(0.0, 604800.0);
          final (putRes, putResp) = await _putJsonOutcome(
            '/api/player/memory',
            {
              'position': {
                'seconds': seconds,
                'updated_at': checkpointUpdatedAt,
              },
            },
            params: {'video': 'item:$id'},
            epoch: epoch,
            verifyReceipt: (resp) =>
                _verifyMemoryPutResponse(
                  resp,
                  sentSeconds: seconds,
                  sentUpdatedAt: checkpointUpdatedAt,
                ) !=
                null,
          );
          if (putRes != _WriteOutcome.ok) return putRes;
          final verified = _verifyMemoryPutResponse(
            putResp,
            sentSeconds: seconds,
            sentUpdatedAt: checkpointUpdatedAt,
          );
          if (verified == null) return _WriteOutcome.failed;
          var reconciledLocal = false;
          await db.transaction(() async {
            if (!await _isActiveServerTx()) return;
            if (verified.authoritativeServer) {
              final remotePosMs = (verified.seconds * 1000).round();
              await db.customStatement(
                '''
                UPDATE playback_progress
                SET position_ms = ?, checkpoint_finished = 0, updated_at = ?
                WHERE asset_id = ? AND updated_at <= ?
                ''',
                [remotePosMs, verified.updatedAt, id, checkpointUpdatedAt],
              );
              reconciledLocal = true;
            }
            if (outbox != null) {
              final latest = await _readOutbox('progress', '$id');
              if (latest != null && latest.updatedAt <= checkpointUpdatedAt) {
                final nextPayload = Map<String, dynamic>.from(latest.payload)
                  ..remove('ambiguous_position_updated_at')
                  ..['position_pushed_at'] = verified.authoritativeServer
                      ? verified.updatedAt
                      : latest.updatedAt;
                await _upsertOutbox(
                  'progress',
                  '$id',
                  nextPayload,
                  latest.updatedAt,
                );
                _markMutated('progress', '$id');
              }
            }
          });
          if (reconciledLocal) progressVersion++;
          return _WriteOutcome.ok;
        });
        if (outcome == _WriteOutcome.ok) {
          pushedProgress++;
        } else if (outcome == _WriteOutcome.failed) {
          failedWrites++;
        }
      }

      // Phase 6: Pull authoritative real watch stats snapshot from /api/stats (best-effort).
      final statsStartRev = _localRev;
      final statsFetchSeq = ++_remoteWatchFetchSeq;
      Json? remoteStats;
      try {
        remoteStats = await api.json('/api/stats');
      } catch (_) {
        // Older servers or partial mocks without /api/stats must not block sync.
      }
      if (!_canWrite(epoch)) {
        throw const PeachFailure('Peach 同步已关闭');
      }
      if (remoteStats != null && remoteStats.isNotEmpty) {
        final recentStatsRows = objects(remoteStats['recent']);
        final libraryRecentRows = [
          for (final row in recentStatsRows)
            if (row['id'] is int &&
                (string(row['kind']).isEmpty ||
                    string(row['kind']) == 'library'))
              row,
        ];
        if (libraryRecentRows.isNotEmpty) {
          await _cacheLibraryRows(libraryRecentRows, epoch: epoch);
        }
        await db.transaction(() async {
          if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
          final pendingProgress = await _pendingOutboxKeys('progress');
          final pendingPlays = await _pendingOutboxKeys('play');
          for (final row in libraryRecentRows) {
            final id = row['id'] as int;
            final key = '$id';
            final remoteSecs = _itemCounterDouble(row, 'play_seconds');
            final remoteMax = _ratioDouble(row['max_reached']);
            final remoteLeave = _ratioDouble(row['leave_ratio']);
            final remoteDur = _nonNegativeDouble(row['duration']) ?? 0.0;
            final remoteLastMs = safeUnixSecondsToMs(row['last_played']) ?? 0;
            final remotePlays = _itemCounterInt(row, 'play_count');
            final remoteSeeks = _itemCounterInt(row, 'seek_count');
            final acceptPlay =
                remotePlays != null &&
                !_isStaleRemotePlay(id, statsFetchSeq) &&
                !pendingPlays.contains(key) &&
                !_mutatedSince('play', key, statsStartRev);
            final acceptAct =
                (remoteSecs != null ||
                    remoteSeeks != null ||
                    remoteMax != null ||
                    remoteLeave != null ||
                    remoteLastMs > 0) &&
                !_isStaleRemoteActivity(id, statsFetchSeq) &&
                !pendingProgress.contains(key) &&
                !_mutatedSince('progress', key, statsStartRev);
            if (!acceptPlay && !acceptAct) continue;
            final existing = await db
                .customSelect(
                  '''
                  SELECT remote_play_count, remote_play_seconds, remote_seek_count,
                         remote_max_reached, remote_leave_ratio, duration_seconds, last_played_at
                  FROM asset_watch_stats WHERE server_key=? AND asset_id=?
                  ''',
                  variables: [Variable(_serverKey), Variable(id)],
                )
                .getSingleOrNull();
            final curRemotePlays =
                existing?.read<int>('remote_play_count') ?? 0;
            final curRemoteSecs =
                existing?.read<double>('remote_play_seconds') ?? 0.0;
            final curRemoteSeeks =
                existing?.read<int>('remote_seek_count') ?? 0;
            final curRemoteMax =
                existing?.read<double>('remote_max_reached') ?? 0.0;
            final curRemoteLeave = existing?.readNullable<double>(
              'remote_leave_ratio',
            );
            final curLast = existing?.read<int>('last_played_at') ?? 0;
            final nextPlays = acceptPlay ? remotePlays : curRemotePlays;
            final nextSecs = (acceptAct && remoteSecs != null)
                ? remoteSecs
                : curRemoteSecs;
            final nextSeeks = (acceptAct && remoteSeeks != null)
                ? remoteSeeks
                : curRemoteSeeks;
            final nextMax = (acceptAct && remoteMax != null)
                ? remoteMax
                : curRemoteMax;
            final nextLeave = (acceptAct && remoteLeave != null)
                ? remoteLeave
                : curRemoteLeave;
            final nextLast = (acceptAct && remoteLastMs > curLast)
                ? remoteLastMs
                : curLast;
            if (acceptPlay) _appliedRemotePlaySeq[id] = statsFetchSeq;
            if (acceptAct) _appliedRemoteActivitySeq[id] = statsFetchSeq;
            final changed =
                existing == null ||
                nextPlays != curRemotePlays ||
                (nextSecs - curRemoteSecs).abs() >= 0.001 ||
                nextSeeks != curRemoteSeeks ||
                (nextMax - curRemoteMax).abs() >= 0.005 ||
                nextLast != curLast;
            if (changed) {
              final now = db.now;
              await db.customStatement(
                '''
                INSERT INTO asset_watch_stats
                  (server_key, asset_id, remote_play_count, remote_play_seconds, remote_seek_count,
                   remote_max_reached, remote_leave_ratio, duration_seconds, last_played_at, updated_at)
                VALUES (?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(server_key, asset_id) DO UPDATE SET
                  remote_play_count = excluded.remote_play_count,
                  remote_play_seconds = excluded.remote_play_seconds,
                  remote_seek_count = excluded.remote_seek_count,
                  remote_max_reached = excluded.remote_max_reached,
                  remote_leave_ratio = excluded.remote_leave_ratio,
                  duration_seconds = CASE
                    WHEN excluded.duration_seconds > 0 THEN excluded.duration_seconds
                    ELSE asset_watch_stats.duration_seconds
                  END,
                  last_played_at = MAX(asset_watch_stats.last_played_at, excluded.last_played_at),
                  updated_at = excluded.updated_at
                ''',
                [
                  _serverKey,
                  id,
                  nextPlays,
                  nextSecs,
                  nextSeeks,
                  nextMax,
                  nextLeave,
                  remoteDur > 0 ? remoteDur : 0.0,
                  nextLast,
                  now,
                ],
              );
              pulledWatchStats++;
            }
          }
          final snapshot = <String, dynamic>{
            if (remoteStats!['consumption'] is Map)
              'consumption': remoteStats['consumption'],
            if (remoteStats['recent'] is List) 'recent': remoteStats['recent'],
            if (remoteStats['replays'] is List)
              'replays': remoteStats['replays'],
            if (remoteStats['play_activity'] is Map)
              'play_activity': remoteStats['play_activity'],
            'synced_at': db.now,
          };
          if (snapshot.length > 1) {
            await db.setSetting(_watchStatsCacheKey, jsonEncode(snapshot));
          }
        });
      }

      if (!_canWrite(epoch)) {
        throw const PeachFailure('Peach 同步已关闭');
      }
      if (!_serverReadOnly && failedWrites == 0) {
        await db.transaction(() async {
          if (!await _isActiveServerTx() || !_canWrite(epoch)) return;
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
        pulledWatchStats: pulledWatchStats,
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
              pulledWatchStats +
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
        pulledWatchStats: pulledWatchStats,
        pushedPlays: pushedPlays,
        failedWrites: failedWrites + 1,
        readOnly: _serverReadOnly,
      );
    } finally {
      if (!_disposed) {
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
        if (pulledWatchStats > 0 || pushedProgress > 0 || pushedPlays > 0) {
          onWatchStatsChanged?.call();
        }
      }
    }
  }
}
