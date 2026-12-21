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
      oCount = (integer(json['o_count']) ?? 0).clamp(0, 1 << 30);
  final Asset asset;
  final List<Person> performers;
  final List<String> performerNames, series, tags;
  final List<int> samples;
  final int oCount;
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
  final String id, name, path, fileName, format, note;
  final bool playable;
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
