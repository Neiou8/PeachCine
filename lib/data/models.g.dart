// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'models.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_Asset _$AssetFromJson(Map<String, dynamic> json) => _Asset(
  id: (json['id'] as num).toInt(),
  name: json['name'] as String?,
  code: json['code'] as String?,
  catalogTitle: json['catalog_title'] as String?,
  originalTitle: json['original_title'] as String?,
  coverKey: json['cover_key'] as String?,
  hasCover: json['has_cover'] == null ? false : flag(json['has_cover']),
  duration: json['duration'] as num?,
  width: (json['width'] as num?)?.toInt(),
  height: (json['height'] as num?)?.toInt(),
  releaseDate: json['release_date'] as String?,
  studio: json['studio'] as String?,
  medium: json['medium'] as String?,
  followItemId: (json['follow_item_id'] as num?)?.toInt(),
  coverFrame: json['cover_frame'] as Map<String, dynamic>?,
);

Map<String, dynamic> _$AssetToJson(_Asset instance) => <String, dynamic>{
  'id': instance.id,
  'name': instance.name,
  'code': instance.code,
  'catalog_title': instance.catalogTitle,
  'original_title': instance.originalTitle,
  'cover_key': instance.coverKey,
  'has_cover': instance.hasCover,
  'duration': instance.duration,
  'width': instance.width,
  'height': instance.height,
  'release_date': instance.releaseDate,
  'studio': instance.studio,
  'medium': instance.medium,
  'follow_item_id': instance.followItemId,
  'cover_frame': instance.coverFrame,
};
