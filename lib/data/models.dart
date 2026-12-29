import 'package:freezed_annotation/freezed_annotation.dart';

part 'models.freezed.dart';
part 'models.g.dart';

typedef Json = Map<String, dynamic>;

Json object(Object? value) => value is Map<String, dynamic> ? value : const {};
List<Json> objects(Object? value) =>
    value is List ? value.whereType<Json>().toList() : const [];
String string(Object? value) => value is String ? value : '';
int? integer(Object? value) => value is num ? value.toInt() : null;
bool flag(Object? value) => value == true || value == 1;
int milliseconds(Object? seconds) =>
    seconds is num ? (seconds * 1000).round() : 0;

int remotePositionMs(Object? value) {
  if (value is num) return milliseconds(value);
  if (value is Map) return milliseconds(value['seconds']);
  return 0;
}

int remotePositionUpdatedAt(Object? value) =>
    value is Map ? (integer(value['updated_at']) ?? 0) : 0;

const double _maxUnixSeconds = 4102444800.0; // 2100-01-01T00:00:00Z

int? safeUnixSecondsToMs(Object? value) {
  if (value is! num || !value.isFinite) return null;
  final seconds = value.toDouble();
  if (seconds <= 0 || seconds >= _maxUnixSeconds) return null;
  return (seconds * 1000).round();
}

final _validVttCuePattern = RegExp(
  r'^\s*((?:\d{2,}:)?\d{2}:\d{2}\.\d{3})\s*-->\s*((?:\d{2,}:)?\d{2}:\d{2}\.\d{3})(?:[ \t].*)?$',
);

int? _vttTimeToMs(String value) {
  final dot = value.lastIndexOf('.');
  if (dot < 0) return null;
  final ms = int.tryParse(value.substring(dot + 1));
  if (ms == null || ms < 0 || ms > 999) return null;
  final parts = value.substring(0, dot).split(':');
  if (parts.length == 2) {
    final m = int.tryParse(parts[0]);
    final s = int.tryParse(parts[1]);
    if (m == null || s == null || m < 0 || s < 0 || s >= 60) return null;
    return (m * 60 + s) * 1000 + ms;
  }
  if (parts.length == 3) {
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final s = int.tryParse(parts[2]);
    if (h == null ||
        m == null ||
        s == null ||
        h < 0 ||
        m < 0 ||
        m >= 60 ||
        s < 0 ||
        s >= 60) {
      return null;
    }
    return ((h * 60 + m) * 60 + s) * 1000 + ms;
  }
  return null;
}

bool _isVttNonCueHeader(String line) {
  final trimmed = line.trim();
  bool match(String keyword) =>
      trimmed == keyword ||
      trimmed.startsWith('$keyword ') ||
      trimmed.startsWith('$keyword\t');
  return match('NOTE') || match('STYLE') || match('REGION');
}

bool isValidWebVtt(String? raw) {
  if (raw == null || raw.isEmpty) return false;
  final normalized = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
  final lines = normalized
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');
  if (lines.isEmpty) return false;
  final first = lines.first;
  if (first != 'WEBVTT' &&
      !first.startsWith('WEBVTT ') &&
      !first.startsWith('WEBVTT\t')) {
    return false;
  }
  // WebVTT requires a blank line separating the header from cue blocks.
  var index = 1;
  while (index < lines.length && lines[index].trim().isNotEmpty) {
    index++;
  }
  if (index >= lines.length) return false;

  final blocks = <List<String>>[];
  var current = <String>[];
  for (var i = index + 1; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) {
      if (current.isNotEmpty) {
        blocks.add(current);
        current = <String>[];
      }
    } else {
      current.add(line);
    }
  }
  if (current.isNotEmpty) blocks.add(current);

  for (final block in blocks) {
    if (block.isEmpty || _isVttNonCueHeader(block.first)) continue;
    RegExpMatch? match = _validVttCuePattern.firstMatch(block[0]);
    if (match == null && block.length >= 2 && !block[0].contains('-->')) {
      match = _validVttCuePattern.firstMatch(block[1]);
    }
    if (match == null) continue;
    final start = _vttTimeToMs(match.group(1)!);
    final end = _vttTimeToMs(match.group(2)!);
    if (start != null && end != null && end > start) {
      return true;
    }
  }
  return false;
}

@freezed
abstract class Asset with _$Asset {
  // Freezed copies this annotation onto its generated class.
  // ignore: invalid_annotation_target
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory Asset({
    required int id,
    String? name,
    String? code,
    String? catalogTitle,
    String? originalTitle,
    String? coverKey,
    @JsonKey(fromJson: flag) @Default(false) bool hasCover,
    num? duration,
    int? width,
    int? height,
    String? releaseDate,
    String? studio,
    String? medium,
    int? followItemId,
    Json? coverFrame,
  }) = _Asset;

  const Asset._();
  factory Asset.fromJson(Json json) => _$AssetFromJson(json);

  String get title => [
    catalogTitle,
    originalTitle,
    name,
    code,
  ].whereType<String>().firstWhere((s) => s.isNotEmpty, orElse: () => '作品 $id');
  bool get hasFrontCover => object(coverFrame)['front'] != null;
  String get coverLayout => string(object(coverFrame)['layout']);
  String? cover(int thumb, {bool front = false}) {
    final key = coverKey?.isNotEmpty == true ? coverKey : code;
    if (!hasCover || key == null || key.isEmpty) return null;
    return Uri(
      path: '/cover',
      queryParameters: {
        'code': key,
        'thumb': '$thumb',
        if (front && hasFrontCover) 'front': '1',
      },
    ).toString();
  }
}

class AssetDetail {
  AssetDetail(this.asset, Json json)
    : performers = objects(
        object(json['entity_refs'])['performer'],
      ).map(Person.reference).toList(),
      performerNames = (json['performers'] as List? ?? const [])
          .whereType<String>()
          .toList(),
      series = (object(json['entities'])['series'] as List? ?? const [])
          .whereType<String>()
          .toList(),
      tags = objects(json['tags']).map((row) => string(row['k'])).toList(),
      samples = objects(
        json['sample_images'],
      ).map((row) => integer(row['n'])).whereType<int>().toList(),
      oCount = (integer(json['o_count']) ?? 0).clamp(0, 1 << 30),
      liked = flag(json['liked']),
      disliked = string(json['feedback']).trim() == 'dislike',
      rating = (integer(json['rating']) ?? 0).clamp(0, 100),
      playCount = integer(json['play_count']),
      playSeconds = json['play_seconds'] is num
          ? (json['play_seconds'] as num).toDouble()
          : null,
      seekCount = integer(json['seek_count']),
      maxReached = json['max_reached'] is num
          ? (json['max_reached'] as num).toDouble()
          : null,
      leaveRatio = json['leave_ratio'] is num
          ? (json['leave_ratio'] as num).toDouble()
          : null;
  final Asset asset;
  final List<Person> performers;
  final List<String> performerNames, series, tags;
  final List<int> samples;
  final int oCount;
  final bool liked;
  final bool disliked;
  final int rating;
  final int? playCount, seekCount;
  final double? playSeconds, maxReached, leaveRatio;
}

class Person {
  const Person(this.id, this.name, this.kind, this.hasImage);
  factory Person.index(Json row, String kind) => Person(
    row['entity_id'] as int,
    string(row['k']),
    string(row['entity_kind']).isEmpty ? kind : string(row['entity_kind']),
    flag(row['has_image']),
  );
  factory Person.reference(Json row) => Person(
    row['id'] as int,
    string(row['name']),
    'performer',
    flag(row['has_image']),
  );
  factory Person.detail(Json row, String kind) => Person(
    row['id'] as int,
    string(row['canonical_name']),
    kind,
    flag(row['has_image']),
  );
  final int id;
  final String name, kind;
  final bool hasImage;

  String get avatar =>
      hasImage ? '/entity-image?kind=$kind&id=$id&thumb=1' : '/avatar?id=$id';
}

class FollowPost {
  FollowPost(Json row)
    : id = row['id'] as int,
      title = string(row['title']),
      description = string(row['summary']),
      source = string(row['source_label']),
      published = string(row['published_at']),
      cover = string(row['thumb_url']),
      videos = [
        if (flag(row['playable']))
          for (final item in objects(row['media_items']))
            if (item['media_kind'] == 'video' &&
                item['playable'] != false &&
                item['index'] is int &&
                item['index'] >= 0)
              (index: item['index'] as int, name: string(item['name'])),
      ],
      playable = flag(row['playable']) && row['media_kind'] == 'video';
  final List<({int index, String name})> videos;
  final int id;
  final String title, description, source, published, cover;
  final bool playable;
}

class ReleaseWork {
  ReleaseWork(Json row)
    : code = string(row['code']),
      title = string(row['title']),
      performers = string(row['performers']),
      date = string(row['release_date']),
      studio = string(row['studio']),
      hasCover = flag(row['has_cover']);
  final String code, title, performers, date, studio;
  final bool hasCover;
  String? get cover => hasCover
      ? Uri(
          path: '/cover',
          queryParameters: {'code': code, 'thumb': '2'},
        ).toString()
      : null;
}

class StreamPlan {
  StreamPlan(Json row)
    : path = row['src'] as String,
      protocol = row['protocol'] as String,
      fallback = row['fallback_src'] as String?;
  final String path, protocol;
  final String? fallback;
}

class SiblingAsset {
  SiblingAsset(Json row)
    : id = row['id'] as int,
      title = [
        string(row['title']),
        string(row['name']),
        string(row['code']),
      ].firstWhere((v) => v.isNotEmpty, orElse: () => '馆藏作品 #${row['id']}'),
      editionLabel = string(row['edition_label']),
      partLabel = string(row['part_label']),
      width = integer(row['width']),
      height = integer(row['height']),
      duration = row['duration'] is num
          ? row['duration'] as num
          : num.tryParse('${row['duration'] ?? ''}');
  final int id;
  final String title, editionLabel, partLabel;
  final int? width, height;
  final num? duration;

  String get displayLabel {
    final parts = <String>[
      if (editionLabel.isNotEmpty) editionLabel,
      if (partLabel.isNotEmpty)
        RegExp(r'^[0-9A-Za-z]+$').hasMatch(partLabel)
            ? '第 $partLabel 卷'
            : partLabel,
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    if (width != null && height != null) return '$width×$height';
    return '版本 #$id';
  }
}

class SubtitleTrack {
  SubtitleTrack(Json row)
    : id = row['id'] as String,
      name = string(row['label']),
      path = row['src'] as String,
      fileName = string(row['name']),
      format = string(row['format']),
      note = string(row['note']),
      playable = flag(row['playable']);
  const SubtitleTrack.cached({
    required this.id,
    required this.name,
    this.format = 'VTT',
    this.note = '在线缓存',
  }) : path = '',
       fileName = '',
       playable = true;
  final String id, name, path, fileName, format, note;
  final bool playable;
  bool get isCachedOnline => id.startsWith('online:');
}

class OnlineSubtitleHit {
  const OnlineSubtitleHit({
    required this.id,
    required this.title,
    required this.languages,
    required this.format,
    required this.source,
  });

  factory OnlineSubtitleHit.fromJson(
    Json row, {
    String source = 'SubtitleCat',
  }) {
    return OnlineSubtitleHit(
      id: string(row['id']).trim(),
      title: string(row['title']).trim(),
      languages: (row['languages'] as List? ?? const [])
          .whereType<String>()
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      format: string(row['format']).trim().isEmpty
          ? 'SRT'
          : string(row['format']).trim(),
      source: source,
    );
  }

  final String id, title, format, source;
  final List<String> languages;
}

class OnlineSubtitleFile {
  const OnlineSubtitleFile({
    required this.index,
    required this.name,
    required this.language,
    required this.playable,
  });

  factory OnlineSubtitleFile.fromJson(Json row) => OnlineSubtitleFile(
    index: integer(row['index']) ?? 0,
    name: string(row['name']).trim(),
    language: string(row['language']).trim(),
    playable: row.containsKey('playable') ? flag(row['playable']) : true,
  );

  final int index;
  final String name, language;
  final bool playable;
}

String subtitleLanguageLabel(String bcp47) => switch (bcp47.trim()) {
  'zh-Hans' || 'zh-CN' || 'zh' => '简体中文',
  'zh-Hant' || 'zh-TW' => '繁体中文',
  'en' || 'en-US' || 'en-GB' => '英文',
  final other => other.isEmpty ? '未知语言' : other,
};

class AssetWatchStats {
  const AssetWatchStats({
    required this.assetId,
    this.playCount = 0,
    this.playSeconds = 0,
    this.seekCount = 0,
    this.maxReached = 0,
    this.leaveRatio,
    this.durationSeconds = 0,
    this.lastPlayedAt = 0,
    this.updatedAt = 0,
  });

  final int assetId;
  final int playCount;
  final double playSeconds;
  final int seekCount;
  final double maxReached;
  final double? leaveRatio;
  final double durationSeconds;
  final int lastPlayedAt;
  final int updatedAt;

  double? get realRatio => durationSeconds > 0
      ? (playSeconds / durationSeconds).clamp(0.0, 99.0)
      : null;

  bool get isSkimmed =>
      durationSeconds > 0 &&
      playSeconds > 0 &&
      maxReached > 0.6 &&
      (playSeconds / durationSeconds) < (maxReached - 0.25);

  bool get hasData =>
      playCount > 0 || playSeconds > 0 || seekCount > 0 || maxReached > 0;
}

class LocalRecentWatchItem {
  const LocalRecentWatchItem({
    required this.assetId,
    required this.title,
    required this.code,
    required this.coverPath,
    required this.playCount,
    required this.playSeconds,
    this.remotePlaySeconds = 0.0,
    this.localOnlyPlaySeconds = 0.0,
    this.unsentPlaySeconds = 0.0,
    required this.durationSeconds,
    required this.maxReached,
    required this.seekCount,
    required this.oCount,
    required this.lastPlayedAt,
  });

  final int assetId;
  final String title;
  final String? code;
  final String? coverPath;
  final int playCount;
  final double playSeconds;
  final double remotePlaySeconds;
  final double localOnlyPlaySeconds;
  final double unsentPlaySeconds;
  final double durationSeconds;
  final double maxReached;
  final int seekCount;
  final int oCount;
  final int lastPlayedAt;

  double get confirmedPlaySeconds =>
      remotePlaySeconds + localOnlyPlaySeconds + unsentPlaySeconds;

  double? get realRatio => durationSeconds > 0
      ? (playSeconds / durationSeconds).clamp(0.0, 99.0)
      : null;

  bool get isSkimmed =>
      durationSeconds > 0 &&
      playSeconds > 0 &&
      maxReached > 0.6 &&
      (playSeconds / durationSeconds) < (maxReached - 0.25);
}

class LocalWatchSummary {
  const LocalWatchSummary({
    required this.playedCount,
    required this.watchedCount,
    required this.totalPlaySeconds,
    required this.confirmedTotalPlaySeconds,
    required this.localOnlyPlaySeconds,
    required this.unsentPlaySeconds,
    required this.totalSeekCount,
    required this.totalClimaxCount,
    required this.skimmedCount,
    required this.recent,
    required this.replays,
  });

  final int playedCount;
  final int watchedCount;
  final double totalPlaySeconds;
  final double confirmedTotalPlaySeconds;
  final double localOnlyPlaySeconds;
  final double unsentPlaySeconds;
  final int totalSeekCount;
  final int totalClimaxCount;
  final int skimmedCount;
  final List<LocalRecentWatchItem> recent;
  final List<({int plays, int count})> replays;
}

class ServerVersionInfo {
  const ServerVersionInfo({
    required this.currentVersion,
    this.latestVersion,
    this.updateState = 'unchecked',
    this.installation = '',
    this.readOnly = false,
  });

  final String currentVersion;
  final String? latestVersion;
  final String updateState;
  final String installation;
  final bool readOnly;

  bool get hasUpdate =>
      updateState == 'available' &&
      latestVersion != null &&
      latestVersion!.isNotEmpty &&
      latestVersion != currentVersion;
}

String normalizeWorkCode(String raw) => raw.trim().toUpperCase();

const _allowedSameOriginImagePaths = <String>{
  '/cover',
  '/cover-image',
  '/jav-image',
  '/entity-image',
  '/avatar',
  '/sample-image',
  '/sample-thumb',
};

Uri? _parseSafeSameOriginRelativeUri(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty ||
      !trimmed.startsWith('/') ||
      trimmed.startsWith('//') ||
      trimmed.contains('://') ||
      trimmed.contains('\\') ||
      trimmed.contains('#')) {
    return null;
  }
  for (final unit in trimmed.codeUnits) {
    if (unit < 0x20 || unit == 0x7F) return null;
  }
  // 在 Uri.tryParse 规范化点段之前，先对原始路径部分做严格检查。
  final queryIndex = trimmed.indexOf('?');
  final rawPathBeforeParse = queryIndex >= 0
      ? trimmed.substring(0, queryIndex)
      : trimmed;
  final lowerRawPath = rawPathBeforeParse.toLowerCase();
  if (rawPathBeforeParse.contains('..') ||
      rawPathBeforeParse.contains('/.') ||
      lowerRawPath.contains('%2e') ||
      lowerRawPath.contains('%2f') ||
      lowerRawPath.contains('%5c')) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.hasScheme || uri.hasAuthority) return null;
  final rawPath = uri.path;
  final lowerPath = rawPath.toLowerCase();
  if (!rawPath.startsWith('/') ||
      rawPath.contains('..') ||
      lowerPath.contains('%2e') ||
      lowerPath.contains('%2f') ||
      lowerPath.contains('%5c')) {
    return null;
  }
  for (final seg in uri.pathSegments) {
    if (seg == '.' || seg == '..' || seg.contains('\\')) return null;
    for (final unit in seg.codeUnits) {
      if (unit < 0x20 || unit == 0x7F) return null;
    }
  }
  return uri;
}

bool isValidPreviewVideoPath(String? path) {
  final uri = _parseSafeSameOriginRelativeUri(path);
  if (uri == null) return false;
  if (!uri.path.startsWith('/jav-preview/')) return false;
  return uri.pathSegments.length >= 2 &&
      uri.pathSegments[0] == 'jav-preview' &&
      uri.pathSegments[1].isNotEmpty;
}

String? sanitizeSameOriginImagePath(String? raw) {
  final uri = _parseSafeSameOriginRelativeUri(raw);
  if (uri == null) return null;
  if (!_allowedSameOriginImagePaths.contains(uri.path)) return null;
  return uri.toString();
}

String? _sameOriginRelativePath(String raw) => sanitizeSameOriginImagePath(raw);

class OnlinePerformerOption {
  const OnlinePerformerOption({
    required this.id,
    required this.name,
    this.sourceZhCn = '',
    this.avatarUrl = '',
    this.entityId,
  });

  factory OnlinePerformerOption.fromJson(Json row) => OnlinePerformerOption(
    id: string(row['id']).trim(),
    name: string(row['name']).trim(),
    sourceZhCn: string(row['source_zh_cn']).trim(),
    avatarUrl: string(row['avatar_url']).trim(),
    entityId: integer(row['entity_id']),
  );

  final String id;
  final String name;
  final String sourceZhCn;
  final String avatarUrl;
  final int? entityId;

  String get displayName => sourceZhCn.isNotEmpty ? sourceZhCn : name;
}

class OnlineWorkPerson {
  const OnlineWorkPerson({
    required this.name,
    this.sourceZhCn = '',
    this.entityId,
    this.dmmId = '',
  });

  factory OnlineWorkPerson.fromJson(Json row) => OnlineWorkPerson(
    name: string(row['name']).trim(),
    sourceZhCn: string(row['source_zh_cn']).trim(),
    entityId: integer(row['id']),
    dmmId: string(row['dmm_id']).trim(),
  );

  final String name;
  final String sourceZhCn;
  final int? entityId;
  final String dmmId;

  String get displayName => sourceZhCn.isNotEmpty ? sourceZhCn : name;
}

class OnlineCatalogItem {
  const OnlineCatalogItem({
    required this.id,
    required this.code,
    required this.title,
    this.date = '',
    this.preOrder = false,
    this.coverUrl,
    this.studioName = '',
    this.studioEntityId,
    this.duration,
    this.tags = const [],
    this.people = const [],
  });

  factory OnlineCatalogItem.fromJson(Json row) {
    final studio = object(row['studio']);
    final tags = <String>[];
    for (final tag in objects(row['tags'])) {
      final name = string(tag['name']).trim();
      if (name.isNotEmpty) tags.add(name);
    }
    final people = <OnlineWorkPerson>[];
    for (final person in objects(row['people'])) {
      final parsed = OnlineWorkPerson.fromJson(person);
      if (parsed.displayName.isNotEmpty) people.add(parsed);
    }
    return OnlineCatalogItem(
      id: string(row['id']).trim(),
      code: string(row['code']).trim(),
      title: string(row['title']).trim(),
      date: string(row['date']).trim(),
      preOrder: flag(row['pre_order']),
      coverUrl: _sameOriginRelativePath(string(row['cover_url'])),
      studioName: string(studio['name']).trim(),
      studioEntityId: integer(studio['entity_id']),
      duration: integer(row['duration']),
      tags: tags,
      people: people,
    );
  }

  final String id;
  final String code;
  final String title;
  final String date;
  final bool preOrder;
  final String? coverUrl;
  final String studioName;
  final int? studioEntityId;
  final int? duration;
  final List<String> tags;
  final List<OnlineWorkPerson> people;

  String get effectiveCode => code.isNotEmpty ? code : id;
}

class OnlineCatalogPage {
  const OnlineCatalogPage({
    required this.total,
    required this.page,
    required this.pages,
    required this.size,
    required this.selectedActress,
    required this.performerOptions,
    required this.items,
  });

  factory OnlineCatalogPage.fromJson(Json data) {
    final options = <OnlinePerformerOption>[];
    final seenOptions = <String>{};
    for (final row in objects(data['performer_options'])) {
      final opt = OnlinePerformerOption.fromJson(row);
      if (opt.id.isNotEmpty && seenOptions.add(opt.id)) {
        options.add(opt);
      }
    }
    final items = <OnlineCatalogItem>[];
    for (final row in objects(data['items'])) {
      final item = OnlineCatalogItem.fromJson(row);
      if (item.id.isNotEmpty || item.code.isNotEmpty) {
        items.add(item);
      }
    }
    final page = (integer(data['page']) ?? 1).clamp(1, 10000);
    final pages = (integer(data['pages']) ?? 1).clamp(1, 10000);
    return OnlineCatalogPage(
      total: integer(data['total']) ?? items.length,
      page: page,
      pages: pages,
      size: integer(data['size']) ?? 24,
      selectedActress: string(data['selected_actress']).trim(),
      performerOptions: options,
      items: items,
    );
  }

  final int total;
  final int page;
  final int pages;
  final int size;
  final String selectedActress;
  final List<OnlinePerformerOption> performerOptions;
  final List<OnlineCatalogItem> items;

  bool get hasMore => page < pages;
}

class JavDetailPerson {
  const JavDetailPerson({this.id, required this.name, this.hasImage = false});

  factory JavDetailPerson.fromJson(Json row) => JavDetailPerson(
    id: integer(row['id']),
    name: string(row['name']).trim(),
    hasImage: flag(row['has_image']),
  );

  final int? id;
  final String name;
  final bool hasImage;
}

class JavWorkDetail {
  const JavWorkDetail({
    required this.code,
    required this.title,
    this.releaseDate = '',
    this.studio = '',
    this.duration,
    this.score,
    this.summary = '',
    this.director = '',
    this.publisher = '',
    this.hasCover = false,
    this.coverVersion = '',
    this.coverUrl,
    this.sourceImage = false,
    this.coverMessage = '',
    this.previewCount = 0,
    this.performers = '',
    this.performerRefs = const [],
    this.tags = const [],
    this.wanted = false,
    this.state = 'ready',
    this.message = '',
    this.identityAmbiguous = false,
  });

  factory JavWorkDetail.fromJson(Json data, {String fallbackCode = ''}) {
    final code = string(data['code']).trim().isNotEmpty
        ? string(data['code']).trim()
        : fallbackCode.trim();
    final performerRefs = <JavDetailPerson>[];
    final seenNames = <String>{};
    for (final row in objects(data['performer_refs'])) {
      final person = JavDetailPerson.fromJson(row);
      if (person.name.isNotEmpty && seenNames.add(person.name)) {
        performerRefs.add(person);
      }
    }
    final tags = <String>[];
    final seenTags = <String>{};
    for (final row in objects(data['tag_refs'])) {
      final name = string(row['name']).trim();
      if (name.isNotEmpty && seenTags.add(name)) tags.add(name);
    }
    if (tags.isEmpty && data['tags'] is List) {
      for (final raw in data['tags'] as List) {
        final name = string(raw).trim();
        if (name.isNotEmpty && seenTags.add(name)) tags.add(name);
      }
    }
    final rawScore = data['score'];
    final score = rawScore is num && rawScore.isFinite ? rawScore : null;
    final rawPreview = integer(data['preview_count']) ?? 0;
    return JavWorkDetail(
      code: code,
      title: string(data['title']).trim(),
      releaseDate: string(data['release_date']).trim(),
      studio: string(data['studio']).trim(),
      duration: integer(data['duration']),
      score: score,
      summary: string(data['summary']).trim(),
      director: string(data['director']).trim(),
      publisher: string(data['publisher']).trim(),
      hasCover: flag(data['has_cover']),
      coverVersion: string(data['cover_version']).trim(),
      coverUrl: _sameOriginRelativePath(string(data['cover_url'])),
      sourceImage: flag(data['source_image']),
      coverMessage: string(data['cover_message']).trim(),
      previewCount: rawPreview.clamp(0, 30),
      performers: string(data['performers']).trim(),
      performerRefs: performerRefs,
      tags: tags,
      wanted: flag(data['wanted']),
      state: string(data['state']).trim().isEmpty
          ? 'ready'
          : string(data['state']).trim(),
      message: string(data['message']).trim(),
      identityAmbiguous: flag(data['identity_ambiguous']),
    );
  }

  final String code;
  final String title;
  final String releaseDate;
  final String studio;
  final int? duration;
  final num? score;
  final String summary;
  final String director;
  final String publisher;
  final bool hasCover;
  final String coverVersion;
  final String? coverUrl;
  final bool sourceImage;
  final String coverMessage;
  final int previewCount;
  final String performers;
  final List<JavDetailPerson> performerRefs;
  final List<String> tags;
  final bool wanted;
  final String state;
  final String message;
  final bool identityAmbiguous;

  String? get bestCoverPath {
    if (identityAmbiguous) return null;
    if (hasCover && code.isNotEmpty) {
      return Uri(
        path: '/cover',
        queryParameters: {
          'code': code,
          if (coverVersion.isNotEmpty) 'v': coverVersion,
        },
      ).toString();
    }
    if (coverUrl != null && coverUrl!.isNotEmpty) return coverUrl;
    if (sourceImage && code.isNotEmpty) {
      return Uri(
        path: '/jav-image',
        queryParameters: {'code': code, 'image': 'cover'},
      ).toString();
    }
    return null;
  }

  List<String> get sampleImagePaths => [
    if (!identityAmbiguous && code.isNotEmpty)
      for (var i = 0; i < previewCount.clamp(0, 30); i++)
        Uri(
          path: '/jav-image',
          queryParameters: {'code': code, 'image': '$i'},
        ).toString(),
  ];
}

class JavPreviewResult {
  const JavPreviewResult({
    required this.state,
    this.videoUrl = '',
    this.message = '',
  });

  factory JavPreviewResult.fromJson(Json data) {
    final rawState = string(data['preview_state']).trim();
    final rawUrl = string(data['preview_video_url']).trim();
    final msg = string(data['preview_message']).trim();
    if (rawState == 'ready' && isValidPreviewVideoPath(rawUrl)) {
      return JavPreviewResult(state: 'ready', videoUrl: rawUrl, message: msg);
    }
    if (rawState == 'missing') {
      return JavPreviewResult(state: 'missing', message: msg);
    }
    return JavPreviewResult(
      state: 'unavailable',
      message: msg.isNotEmpty ? msg : '预告片暂不可用，请稍后重试',
    );
  }

  final String state;
  final String videoUrl;
  final String message;

  bool get isReady => state == 'ready' && isValidPreviewVideoPath(videoUrl);
  bool get isMissing => state == 'missing';
}

class FollowedActress {
  const FollowedActress({
    required this.id,
    required this.name,
    this.entityId,
    this.hasImage = false,
    this.imageVersion = '',
    this.enabled = true,
  });

  factory FollowedActress.fromJson(Json row) => FollowedActress(
    id: integer(row['id']) ?? 0,
    name: string(row['name']).trim(),
    entityId: integer(row['entity_id']),
    hasImage: flag(row['has_image']),
    imageVersion: string(row['image_version']).trim(),
    enabled: row.containsKey('enabled') ? flag(row['enabled']) : true,
  );

  final int id;
  final String name;
  final int? entityId;
  final bool hasImage;
  final String imageVersion;
  final bool enabled;

  String? get avatarPath {
    if (!hasImage || entityId == null || entityId! <= 0) return null;
    return Uri(
      path: '/entity-image',
      queryParameters: {
        'kind': 'performer',
        'id': '$entityId',
        'thumb': '1',
        if (imageVersion.isNotEmpty) 'v': imageVersion,
      },
    ).toString();
  }
}

class AssetFeedbackState {
  const AssetFeedbackState({
    this.liked = false,
    this.disliked = false,
    this.rating = 0,
  });

  final bool liked;
  final bool disliked;

  /// 0–100 量纲（与 Peach `asset.rating` 一致；5 星对应 20/40/60/80/100，0 表示未评分）。
  final int rating;

  int get stars => (rating / 20).round().clamp(0, 5);

  AssetFeedbackState copyWith({bool? liked, bool? disliked, int? rating}) =>
      AssetFeedbackState(
        liked: liked ?? this.liked,
        disliked: disliked ?? this.disliked,
        rating: rating ?? this.rating,
      );
}
