import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

const peachCineGitHubRepo = 'Neiou8/PeachCine';
const peachCineReleasesPageUrl = 'https://github.com/Neiou8/PeachCine/releases';
const peachCineLatestReleaseApiUrl =
    'https://api.github.com/repos/Neiou8/PeachCine/releases/latest';

final _sha256Pattern = RegExp(r'\b([a-fA-F0-9]{64})\b');
final _tagAllowedPattern = RegExp(r'^[A-Za-z0-9._-]+$');
final _semverPattern = RegExp(
  r'^[vV]?(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-((?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*))*))?(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$',
);
final _numericIdPattern = RegExp(r'^\d+$');
final _encodedTraversalPattern = RegExp(r'%2f|%5c|%2e', caseSensitive: false);
final _splitAbiPattern = RegExp(
  r'(?:^|[-_.])(arm64-v8a|armeabi-v7a|armeabi|x86_64|x86)(?:$|[-_.])',
  caseSensitive: false,
);
const _allowedRedirectCodes = {301, 302, 303, 307, 308};

bool _hasControlChars(String raw) {
  for (final unit in raw.codeUnits) {
    if (unit < 0x20 || unit == 0x7F) return true;
  }
  return false;
}

bool _isValidTag(String tag) {
  return tag.isNotEmpty &&
      tag != '.' &&
      tag != '..' &&
      _tagAllowedPattern.hasMatch(tag);
}

/// 从原始 URL 字符串中提取未经 Uri 归一化的路径部分（不含 query / fragment）。
String? _rawPathOf(String trimmed) {
  final schemeEnd = trimmed.indexOf('://');
  if (schemeEnd < 0) return null;
  final afterScheme = schemeEnd + 3;
  final pathStart = trimmed.indexOf('/', afterScheme);
  if (pathStart < 0) return '';
  var end = trimmed.length;
  final q = trimmed.indexOf('?', pathStart);
  if (q >= 0 && q < end) end = q;
  final h = trimmed.indexOf('#', pathStart);
  if (h >= 0 && h < end) end = h;
  return trimmed.substring(pathStart, end);
}

bool _hasRawPathTraversal(String rawPath) {
  if (rawPath.contains('\\') || _encodedTraversalPattern.hasMatch(rawPath)) {
    return true;
  }
  for (final seg in rawPath.split('/')) {
    if (seg == '.' || seg == '..') return true;
  }
  return false;
}

bool _hasRawLocationTraversal(String rawLocation) {
  if (_hasControlChars(rawLocation)) return true;
  final beforeQuery = rawLocation.split('?').first.split('#').first;
  final pathPart = beforeQuery.contains('://')
      ? (_rawPathOf(beforeQuery) ?? '')
      : beforeQuery;
  return _hasRawPathTraversal(pathPart);
}

/// 校验 GitHub Release 页面 URL（仅放行本仓库 HTTPS 默认端口 Releases/Tag 页面，拒绝点段与编码分隔符）。
bool isAllowedGitHubReleasePageUrl(String? raw) {
  if (raw == null) return false;
  final trimmed = raw.trim();
  if (trimmed.isEmpty || _hasControlChars(trimmed)) return false;
  final rawPath = _rawPathOf(trimmed);
  if (rawPath == null || _hasRawPathTraversal(rawPath)) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.host.toLowerCase() != 'github.com' ||
      (uri.hasPort && uri.port != 443) ||
      uri.hasQuery ||
      uri.hasFragment) {
    return false;
  }
  if (rawPath == '/$peachCineGitHubRepo/releases') return true;
  const prefix = '/$peachCineGitHubRepo/releases/tag/';
  if (!rawPath.startsWith(prefix)) return false;
  final tag = rawPath.substring(prefix.length);
  return !tag.contains('/') && _isValidTag(tag);
}

/// 校验 APK 下载链接（仅放行 GitHub 官方 HTTPS 默认端口资产域名，严格校验仓库/标签/文件名与路径穿越）。
bool isAllowedGitHubDownloadUrl(String? raw) {
  if (raw == null) return false;
  final trimmed = raw.trim();
  if (trimmed.isEmpty || _hasControlChars(trimmed)) return false;
  final rawPath = _rawPathOf(trimmed);
  if (rawPath == null || rawPath.isEmpty || _hasRawPathTraversal(rawPath)) {
    return false;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.host.isEmpty ||
      (uri.hasPort && uri.port != 443)) {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (host == 'github.com') {
    if (uri.hasFragment || !rawPath.startsWith('/')) return false;
    final segments = rawPath.substring(1).split('/');
    // 严格要求 /Neiou8/PeachCine/releases/download/<tag>/<file.apk>（拒绝重复斜杠与尾随斜杠）
    if (segments.length != 6) return false;
    if (segments[0] != 'Neiou8' ||
        segments[1] != 'PeachCine' ||
        segments[2] != 'releases' ||
        segments[3] != 'download') {
      return false;
    }
    final tag = segments[4];
    final fileName = segments[5];
    return _isValidTag(tag) &&
        fileName.isNotEmpty &&
        fileName != '.' &&
        fileName != '..' &&
        fileName.toLowerCase().endsWith('.apk');
  }
  return host == 'objects.githubusercontent.com' ||
      host == 'release-assets.githubusercontent.com';
}

/// 严格解析 SemVer 版本字符串；非法格式（如 `1.2.bad`）返回 `null`。
({List<int> core, List<String> pre})? parseSemVer(String raw) {
  final match = _semverPattern.firstMatch(raw.trim());
  if (match == null) return null;
  final major = int.tryParse(match.group(1)!);
  final minor = int.tryParse(match.group(2)!);
  final patch = int.tryParse(match.group(3)!);
  if (major == null || minor == null || patch == null) return null;
  final preRaw = match.group(4);
  final pre = (preRaw == null || preRaw.isEmpty)
      ? const <String>[]
      : preRaw.split('.');
  return (core: [major, minor, patch], pre: pre);
}

/// 语义化版本比较（遵循 SemVer 2.0.0 预发布标识符比较规则）：
/// `a > b` 返回正数，相等返回 `0`，`a < b` 返回负数。
/// 若任一版本格式非法，抛出 [FormatException]。
int compareVersions(String a, String b) {
  final pa = parseSemVer(a);
  final pb = parseSemVer(b);
  if (pa == null || pb == null) {
    throw FormatException('Invalid SemVer version: "$a" vs "$b"');
  }
  for (var i = 0; i < 3; i++) {
    final diff = pa.core[i].compareTo(pb.core[i]);
    if (diff != 0) return diff;
  }
  // 正式版 > 预发布版
  if (pa.pre.isEmpty && pb.pre.isNotEmpty) return 1;
  if (pa.pre.isNotEmpty && pb.pre.isEmpty) return -1;
  final len = pa.pre.length < pb.pre.length ? pa.pre.length : pb.pre.length;
  for (var i = 0; i < len; i++) {
    final idA = pa.pre[i];
    final idB = pb.pre[i];
    if (idA == idB) continue;
    final numA = _numericIdPattern.hasMatch(idA) ? int.tryParse(idA) : null;
    final numB = _numericIdPattern.hasMatch(idB) ? int.tryParse(idB) : null;
    if (numA != null && numB != null) {
      return numA.compareTo(numB);
    }
    // SemVer 2.0.0: 纯数字标识符优先级低于非数字标识符
    if (numA != null && numB == null) return -1;
    if (numA == null && numB != null) return 1;
    return idA.compareTo(idB);
  }
  return pa.pre.length.compareTo(pb.pre.length);
}

/// 从 GitHub asset 的 `digest` 字段（如 `sha256:<64hex>`）或 Release 正文中提取与 [apkName] 绑定的 SHA-256。
String? extractApkSha256({
  String? assetDigest,
  String? releaseBody,
  String? apkName,
}) {
  final digest = assetDigest?.trim() ?? '';
  if (digest.toLowerCase().startsWith('sha256:')) {
    final hex = digest.substring(7).trim();
    if (hex.length == 64 && _sha256Pattern.hasMatch(hex)) {
      return hex.toUpperCase();
    }
  }
  final body = releaseBody ?? '';
  if (body.isEmpty) return null;

  final apkNameInLinePattern = RegExp(
    r'[A-Za-z0-9._-]+\.apk',
    caseSensitive: false,
  );
  final targetName = apkName?.trim();
  if (targetName != null && targetName.isNotEmpty) {
    // 优先按完整文件名边界匹配，且该行仅提及目标 APK 与唯一 SHA-256 哈希，避免前缀误匹配或同行多资产歧义。
    final filePattern = RegExp(
      '(?:^|[^A-Za-z0-9._-])${RegExp.escape(targetName)}(?:\$|[^A-Za-z0-9._-])',
      caseSensitive: false,
    );
    final matchedHashes = <String>{};
    for (final line in body.split('\n')) {
      if (!filePattern.hasMatch(line)) continue;
      final mentionedApks = apkNameInLinePattern
          .allMatches(line)
          .map((am) => am.group(0)!.toLowerCase())
          .toSet();
      if (mentionedApks.any((apk) => apk != targetName.toLowerCase())) {
        return null;
      }
      final lineHashes = _sha256Pattern
          .allMatches(line)
          .map((m) => m.group(1)!.toUpperCase())
          .toSet();
      if (lineHashes.length == 1) {
        matchedHashes.add(lineHashes.first);
      } else if (lineHashes.length > 1) {
        return null;
      }
    }
    if (matchedHashes.length == 1) return matchedHashes.first;
    if (matchedHashes.length > 1) return null;
  }

  // 未找到按文件名绑定的行时，仅当正文全局仅存在唯一一个 SHA-256 哈希、标注了 sha256、
  // 且所有含哈希的行均未提及非目标 .apk 文件名时才回退采用。
  final allHashes = <String>{};
  String? taggedHash;
  var taggedLineReferencesOtherApk = false;
  for (final line in body.split('\n')) {
    final lower = line.toLowerCase();
    for (final m in _sha256Pattern.allMatches(line)) {
      final hex = m.group(1)!.toUpperCase();
      allHashes.add(hex);
      if (targetName != null && targetName.isNotEmpty) {
        final mentionedApks = apkNameInLinePattern
            .allMatches(line)
            .map((am) => am.group(0)!.toLowerCase())
            .toSet();
        if (mentionedApks.any((apk) => apk != targetName.toLowerCase())) {
          taggedLineReferencesOtherApk = true;
        }
      }
      if (lower.contains('sha-256') || lower.contains('sha256')) {
        taggedHash ??= hex;
      }
    }
  }
  if (allHashes.length == 1 &&
      taggedHash != null &&
      !taggedLineReferencesOtherApk) {
    return taggedHash;
  }
  return null;
}

class _ApkAssetCandidate {
  const _ApkAssetCandidate({
    required this.name,
    required this.url,
    required this.size,
    this.digest,
  });
  final String name;
  final String url;
  final int size;
  final String? digest;
}

class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.name,
    required this.notes,
    required this.htmlUrl,
    this.apkName,
    this.apkDownloadUrl,
    this.apkSizeBytes = 0,
    this.expectedSha256,
    this.draft = false,
    this.prerelease = false,
  });

  factory AppReleaseInfo.fromGitHubJson(Map<String, dynamic> data) {
    final tag = '${data['tag_name'] ?? ''}'.trim();
    final version = tag.startsWith('v') || tag.startsWith('V')
        ? tag.substring(1).trim()
        : tag;
    final name = '${data['name'] ?? ''}'.trim();
    final notes = '${data['body'] ?? ''}'.trim();
    final rawHtml = '${data['html_url'] ?? ''}'.trim();
    final htmlUrl = isAllowedGitHubReleasePageUrl(rawHtml)
        ? rawHtml
        : peachCineReleasesPageUrl;
    final draft = data['draft'] == true;
    final prerelease = data['prerelease'] == true;

    final candidates = <_ApkAssetCandidate>[];
    final assets = data['assets'];
    if (assets is List) {
      for (final raw in assets) {
        if (raw is! Map) continue;
        final fileName = '${raw['name'] ?? ''}'.trim();
        final url = '${raw['browser_download_url'] ?? ''}'.trim();
        if (!fileName.toLowerCase().endsWith('.apk')) continue;
        if (!isAllowedGitHubDownloadUrl(url)) continue;
        final sz = raw['size'];
        final apkSize = sz is int ? sz : (sz is num ? sz.toInt() : 0);
        final digest = raw['digest'] is String ? raw['digest'] as String : null;
        candidates.add(
          _ApkAssetCandidate(
            name: fileName,
            url: url,
            size: apkSize,
            digest: digest,
          ),
        );
      }
    }

    final selected = _selectUniversalApk(
      candidates,
      tag: tag,
      version: version,
    );

    return AppReleaseInfo(
      tagName: tag.isEmpty ? 'v$version' : tag,
      version: version,
      name: name.isEmpty ? (tag.isEmpty ? '新版本' : tag) : name,
      notes: notes,
      htmlUrl: htmlUrl,
      apkName: selected?.name,
      apkDownloadUrl: selected?.url,
      apkSizeBytes: selected?.size ?? 0,
      expectedSha256: selected == null
          ? null
          : extractApkSha256(
              assetDigest: selected.digest,
              releaseBody: notes,
              apkName: selected.name,
            ),
      draft: draft,
      prerelease: prerelease,
    );
  }

  static _ApkAssetCandidate? _selectUniversalApk(
    List<_ApkAssetCandidate> candidates, {
    required String tag,
    required String version,
  }) {
    if (candidates.isEmpty) return null;
    final expectedNames = <String>{
      if (tag.isNotEmpty) 'peachcine-$tag-android.apk'.toLowerCase(),
      if (version.isNotEmpty) 'peachcine-v$version-android.apk'.toLowerCase(),
      if (version.isNotEmpty) 'peachcine-$version-android.apk'.toLowerCase(),
    };
    final exactMatches = candidates
        .where((c) => expectedNames.contains(c.name.toLowerCase()))
        .toList();
    if (exactMatches.length == 1) return exactMatches.first;

    // 剔除分架构 APK，仅当剩余唯一的通用 APK 时才自动选中，有歧义则返回 null 交给浏览器页面选择。
    final universal = candidates
        .where((c) => !_splitAbiPattern.hasMatch(c.name))
        .toList();
    if (universal.length == 1) return universal.first;
    return null;
  }

  final String tagName;
  final String version;
  final String name;
  final String notes;
  final String htmlUrl;
  final String? apkName;
  final String? apkDownloadUrl;
  final int apkSizeBytes;
  final String? expectedSha256;
  final bool draft;
  final bool prerelease;

  bool get hasApk =>
      apkDownloadUrl != null && isAllowedGitHubDownloadUrl(apkDownloadUrl);
}

class AppUpdateCheckResult {
  const AppUpdateCheckResult({
    required this.currentVersion,
    required this.hasUpdate,
    this.release,
  });

  final String currentVersion;
  final bool hasUpdate;
  final AppReleaseInfo? release;
}

class AppUpdateException implements Exception {
  const AppUpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 独立的 GitHub Release 检查与下载服务：
/// 不携带任何 Peach 服务器地址、Token 或本机数据，仅在用户手动点击时访问 GitHub。
class AppUpdater {
  AppUpdater({
    Dio? dio,
    String apiUrl = peachCineLatestReleaseApiUrl,
    Future<Directory> Function()? cacheDirProvider,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 12),
               receiveTimeout: const Duration(seconds: 60),
               followRedirects: false,
               headers: const {
                 'Accept': 'application/vnd.github+json',
                 'User-Agent': 'PeachCine-Android',
               },
             ),
           ),
       _ownsDio = dio == null,
       _apiUrl = apiUrl,
       _cacheDirProvider = cacheDirProvider ?? getTemporaryDirectory;

  final Dio _dio;
  final bool _ownsDio;
  final String _apiUrl;
  final Future<Directory> Function() _cacheDirProvider;

  int _downloadSeq = 0;
  final Map<String, Future<void>> _assetLocks = {};

  void close() {
    if (_ownsDio) _dio.close();
  }

  Future<AppUpdateCheckResult> checkLatest(String currentVersion) async {
    if (parseSemVer(currentVersion) == null) {
      throw const AppUpdateException('当前应用版本号格式无效');
    }
    try {
      final response = await _dio.get<Object>(
        _apiUrl,
        options: Options(
          followRedirects: false,
          validateStatus: (code) => code != null && code >= 200 && code < 500,
        ),
      );
      final status = response.statusCode ?? 0;
      if (status == 403 || status == 429) {
        throw const AppUpdateException('GitHub 请求频率受限，请稍后再试或用浏览器查看');
      }
      if (status == 404) {
        throw const AppUpdateException('当前仓库暂无已发布的 Release 版本');
      }
      if (status != 200) {
        throw const AppUpdateException('GitHub Release 响应异常，请稍后重试');
      }
      final data = response.data;
      if (data is! Map) {
        throw const AppUpdateException('无法解析 GitHub Release 响应');
      }
      final map = Map<String, dynamic>.from(data);
      final release = AppReleaseInfo.fromGitHubJson(map);
      if (release.draft || release.prerelease) {
        throw const AppUpdateException('当前仓库暂无正式发布的 Release 版本');
      }
      if (release.version.isEmpty || parseSemVer(release.version) == null) {
        throw const AppUpdateException('未获取到有效的发布版本号');
      }
      final hasUpdate = compareVersions(release.version, currentVersion) > 0;
      return AppUpdateCheckResult(
        currentVersion: currentVersion,
        hasUpdate: hasUpdate,
        release: release,
      );
    } on AppUpdateException {
      rethrow;
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (status == 403 || status == 429) {
        throw const AppUpdateException('GitHub 请求频率受限，请稍后再试或用浏览器查看');
      }
      if (status == 404) {
        throw const AppUpdateException('当前仓库暂无已发布的 Release 版本');
      }
      throw const AppUpdateException('无法连接 GitHub，请检查网络后重试');
    } catch (_) {
      throw const AppUpdateException('检查更新失败，请稍后重试');
    }
  }

  /// 校验已落盘的 APK 文件是否存在、大小匹配（若已知）且 SHA-256 匹配（若已提供）。
  /// 若资产大小与 SHA-256 均缺失，无法保证完整性，返回 `false`。
  Future<bool> verifyDownloadedApk(File file, AppReleaseInfo release) async {
    try {
      final hasExpectedSize = release.apkSizeBytes > 0;
      final expected = release.expectedSha256;
      final hasExpectedHash = expected != null && expected.length == 64;
      if (!hasExpectedSize && !hasExpectedHash) return false;
      if (!await file.exists()) return false;
      final size = await file.length();
      if (size <= 0) return false;
      if (hasExpectedSize && size != release.apkSizeBytes) {
        return false;
      }
      if (hasExpectedHash) {
        final actual = (await sha256.bind(file.openRead()).first)
            .toString()
            .toUpperCase();
        if (actual != expected.toUpperCase()) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 将 APK 流式下载到 `<cacheDir>/updates/`，对同一资产串行化、使用独立临时文件、
  /// 逐跳校验重定向域名，并校验响应状态码/字节数/SHA-256 完整性。
  Future<File> downloadApk(
    AppReleaseInfo release, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final initialUrl = release.apkDownloadUrl;
    if (!isAllowedGitHubDownloadUrl(initialUrl)) {
      throw const AppUpdateException('安装包下载地址不在 GitHub 官方白名单内');
    }
    final baseCache = await _cacheDirProvider();
    final updatesDir = Directory(
      '${baseCache.path}${Platform.pathSeparator}updates',
    );
    await updatesDir.create(recursive: true);

    final safeTag = release.tagName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final targetFile = File(
      '${updatesDir.path}${Platform.pathSeparator}PeachCine-$safeTag.apk',
    );

    // 对同一资产串行化下载，避免并发写入或争用目标文件。
    final lockKey = targetFile.path;
    final previous = _assetLocks[lockKey];
    final gate = Completer<void>();
    _assetLocks[lockKey] = gate.future;
    try {
      if (previous != null) {
        await previous.catchError((Object _) {});
      }
      if (cancelToken?.isCancelled == true) {
        throw const AppUpdateException('已取消下载');
      }
      return await _downloadApkSerialized(
        release,
        initialUrl: initialUrl!,
        updatesDir: updatesDir,
        targetFile: targetFile,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    } finally {
      if (!gate.isCompleted) gate.complete();
      if (identical(_assetLocks[lockKey], gate.future)) {
        _assetLocks.remove(lockKey);
      }
    }
  }

  Future<File> _downloadApkSerialized(
    AppReleaseInfo release, {
    required String initialUrl,
    required Directory updatesDir,
    required File targetFile,
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final attemptId = ++_downloadSeq;
    final partFile = File(
      '${targetFile.path}.$attemptId.${DateTime.now().microsecondsSinceEpoch}.part',
    );

    void ensureNotCancelled() {
      if (cancelToken?.isCancelled == true) {
        throw const AppUpdateException('已取消下载');
      }
    }

    try {
      // 1) 手动跟随 HTTPS 重定向（仅允许 301/302/303/307/308，最多 5 跳），逐跳校验白名单。
      var currentUrl = initialUrl;
      Response<ResponseBody>? streamResp;
      for (var hop = 0; hop < 6; hop++) {
        ensureNotCancelled();
        final resp = await _dio.get<ResponseBody>(
          currentUrl,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: false,
            validateStatus: (code) => code != null && code >= 200 && code < 400,
          ),
        );
        final status = resp.statusCode ?? 0;
        if (_allowedRedirectCodes.contains(status)) {
          final location = resp.headers.value(HttpHeaders.locationHeader);
          await resp.data?.stream.drain<void>().catchError((Object _) {});
          final trimmedLocation = location?.trim() ?? '';
          if (trimmedLocation.isEmpty ||
              _hasRawLocationTraversal(trimmedLocation)) {
            throw const AppUpdateException('下载重定向地址无效');
          }
          final nextUri = Uri.parse(currentUrl).resolve(trimmedLocation);
          final nextUrl = nextUri.toString();
          if (!isAllowedGitHubDownloadUrl(nextUrl)) {
            throw const AppUpdateException('下载重定向目标不在 GitHub 官方域名内');
          }
          currentUrl = nextUrl;
          continue;
        }
        if (status != 200) {
          await resp.data?.stream.drain<void>().catchError((Object _) {});
          throw const AppUpdateException('安装包响应不完整，请重试或改用浏览器下载');
        }
        streamResp = resp;
        break;
      }
      if (streamResp == null || streamResp.data == null) {
        throw const AppUpdateException('下载重定向次数过多，请改用浏览器下载');
      }

      // 2) 流式落盘到独立 .part 临时文件。
      final contentLength = int.tryParse(
        streamResp.headers.value(HttpHeaders.contentLengthHeader) ?? '',
      );
      final totalHeader = (contentLength != null && contentLength > 0)
          ? contentLength
          : release.apkSizeBytes;
      final sink = partFile.openWrite();
      var received = 0;
      try {
        await for (final chunk in streamResp.data!.stream) {
          if (cancelToken?.isCancelled == true) {
            throw DioException.requestCancelled(
              requestOptions: streamResp.requestOptions,
              reason: 'cancelled',
            );
          }
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, totalHeader);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      ensureNotCancelled();
      if (received <= 0) {
        throw const AppUpdateException('下载的安装包为空，请重试');
      }
      final hasContentLength = contentLength != null && contentLength > 0;
      final hasExpectedSize = release.apkSizeBytes > 0;
      final expected = release.expectedSha256;
      final hasExpectedHash = expected != null && expected.length == 64;
      if (!hasContentLength && !hasExpectedSize && !hasExpectedHash) {
        throw const AppUpdateException('缺少安装包大小与校验信息，请改用浏览器下载');
      }
      if (hasContentLength && received != contentLength) {
        throw const AppUpdateException('安装包下载不完整，请重试');
      }
      if (hasExpectedSize && received != release.apkSizeBytes) {
        throw const AppUpdateException('安装包大小与发布记录不一致，请重试');
      }

      // 3) 如 Release 提供 SHA-256，校验完整性。
      if (hasExpectedHash) {
        final actual = (await sha256.bind(partFile.openRead()).first)
            .toString()
            .toUpperCase();
        ensureNotCancelled();
        if (actual != expected.toUpperCase()) {
          throw const AppUpdateException('安装包 SHA-256 校验失败，已删除损坏文件');
        }
      }

      // 4) 再次确认未取消，再原子替换目标文件并仅清理旧版本 .apk 文件。
      ensureNotCancelled();
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      ensureNotCancelled();
      await partFile.rename(targetFile.path);
      if (cancelToken?.isCancelled == true) {
        await _safeDelete(targetFile);
        throw const AppUpdateException('已取消下载');
      }
      await _cleanupOldApks(updatesDir, keepPath: targetFile.path);
      if (cancelToken?.isCancelled == true) {
        await _safeDelete(targetFile);
        throw const AppUpdateException('已取消下载');
      }
      return targetFile;
    } on DioException catch (error) {
      await _safeDelete(partFile);
      if (CancelToken.isCancel(error) || cancelToken?.isCancelled == true) {
        throw const AppUpdateException('已取消下载');
      }
      throw const AppUpdateException('下载安装包失败，请检查网络或改用浏览器下载');
    } catch (error) {
      await _safeDelete(partFile);
      if (error is AppUpdateException) rethrow;
      throw const AppUpdateException('下载安装包失败，请稍后重试');
    }
  }

  Future<void> _cleanupOldApks(
    Directory updatesDir, {
    required String keepPath,
  }) async {
    try {
      await for (final entity in updatesDir.list()) {
        // 仅清理旧版本 .apk，不误删其他任务可能正在使用的 .part 文件。
        if (entity is File &&
            entity.path != keepPath &&
            entity.path.endsWith('.apk')) {
          await _safeDelete(entity);
        }
      }
    } catch (_) {}
  }

  Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}
