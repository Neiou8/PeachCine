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
