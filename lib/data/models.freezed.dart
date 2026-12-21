// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'models.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;

/// @nodoc
mixin _$Asset {

 int get id; String? get name; String? get code; String? get catalogTitle; String? get originalTitle; String? get coverKey;@JsonKey(fromJson: flag) bool get hasCover; num? get duration; int? get width; int? get height; String? get releaseDate; String? get studio; String? get medium; int? get followItemId; Json? get coverFrame;
/// Create a copy of Asset
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$AssetCopyWith<Asset> get copyWith => _$AssetCopyWithImpl<Asset>(this as Asset, _$identity);

  /// Serializes this Asset to a JSON map.
  Map<String, dynamic> toJson();


@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Asset&&(identical(other.id, id) || other.id == id)&&(identical(other.name, name) || other.name == name)&&(identical(other.code, code) || other.code == code)&&(identical(other.catalogTitle, catalogTitle) || other.catalogTitle == catalogTitle)&&(identical(other.originalTitle, originalTitle) || other.originalTitle == originalTitle)&&(identical(other.coverKey, coverKey) || other.coverKey == coverKey)&&(identical(other.hasCover, hasCover) || other.hasCover == hasCover)&&(identical(other.duration, duration) || other.duration == duration)&&(identical(other.width, width) || other.width == width)&&(identical(other.height, height) || other.height == height)&&(identical(other.releaseDate, releaseDate) || other.releaseDate == releaseDate)&&(identical(other.studio, studio) || other.studio == studio)&&(identical(other.medium, medium) || other.medium == medium)&&(identical(other.followItemId, followItemId) || other.followItemId == followItemId)&&const DeepCollectionEquality().equals(other.coverFrame, coverFrame));
}

@JsonKey(includeFromJson: false, includeToJson: false)
@override
int get hashCode => Object.hash(runtimeType,id,name,code,catalogTitle,originalTitle,coverKey,hasCover,duration,width,height,releaseDate,studio,medium,followItemId,const DeepCollectionEquality().hash(coverFrame));

@override
String toString() {
  return 'Asset(id: $id, name: $name, code: $code, catalogTitle: $catalogTitle, originalTitle: $originalTitle, coverKey: $coverKey, hasCover: $hasCover, duration: $duration, width: $width, height: $height, releaseDate: $releaseDate, studio: $studio, medium: $medium, followItemId: $followItemId, coverFrame: $coverFrame)';
}


}

/// @nodoc
abstract mixin class $AssetCopyWith<$Res>  {
  factory $AssetCopyWith(Asset value, $Res Function(Asset) _then) = _$AssetCopyWithImpl;
@useResult
$Res call({
 int id, String? name, String? code, String? catalogTitle, String? originalTitle, String? coverKey,@JsonKey(fromJson: flag) bool hasCover, num? duration, int? width, int? height, String? releaseDate, String? studio, String? medium, int? followItemId, Json? coverFrame
});




}
/// @nodoc
class _$AssetCopyWithImpl<$Res>
    implements $AssetCopyWith<$Res> {
  _$AssetCopyWithImpl(this._self, this._then);

  final Asset _self;
  final $Res Function(Asset) _then;

/// Create a copy of Asset
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? id = null,Object? name = freezed,Object? code = freezed,Object? catalogTitle = freezed,Object? originalTitle = freezed,Object? coverKey = freezed,Object? hasCover = null,Object? duration = freezed,Object? width = freezed,Object? height = freezed,Object? releaseDate = freezed,Object? studio = freezed,Object? medium = freezed,Object? followItemId = freezed,Object? coverFrame = freezed,}) {
  return _then(_self.copyWith(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int,name: freezed == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String?,code: freezed == code ? _self.code : code // ignore: cast_nullable_to_non_nullable
as String?,catalogTitle: freezed == catalogTitle ? _self.catalogTitle : catalogTitle // ignore: cast_nullable_to_non_nullable
as String?,originalTitle: freezed == originalTitle ? _self.originalTitle : originalTitle // ignore: cast_nullable_to_non_nullable
as String?,coverKey: freezed == coverKey ? _self.coverKey : coverKey // ignore: cast_nullable_to_non_nullable
as String?,hasCover: null == hasCover ? _self.hasCover : hasCover // ignore: cast_nullable_to_non_nullable
as bool,duration: freezed == duration ? _self.duration : duration // ignore: cast_nullable_to_non_nullable
as num?,width: freezed == width ? _self.width : width // ignore: cast_nullable_to_non_nullable
as int?,height: freezed == height ? _self.height : height // ignore: cast_nullable_to_non_nullable
as int?,releaseDate: freezed == releaseDate ? _self.releaseDate : releaseDate // ignore: cast_nullable_to_non_nullable
as String?,studio: freezed == studio ? _self.studio : studio // ignore: cast_nullable_to_non_nullable
as String?,medium: freezed == medium ? _self.medium : medium // ignore: cast_nullable_to_non_nullable
as String?,followItemId: freezed == followItemId ? _self.followItemId : followItemId // ignore: cast_nullable_to_non_nullable
as int?,coverFrame: freezed == coverFrame ? _self.coverFrame : coverFrame // ignore: cast_nullable_to_non_nullable
as Json?,
  ));
}

}


/// Adds pattern-matching-related methods to [Asset].
extension AssetPatterns on Asset {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _Asset value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _Asset() when $default != null:
return $default(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _Asset value)  $default,){
final _that = this;
switch (_that) {
case _Asset():
return $default(_that);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _Asset value)?  $default,){
final _that = this;
switch (_that) {
case _Asset() when $default != null:
return $default(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( int id,  String? name,  String? code,  String? catalogTitle,  String? originalTitle,  String? coverKey, @JsonKey(fromJson: flag)  bool hasCover,  num? duration,  int? width,  int? height,  String? releaseDate,  String? studio,  String? medium,  int? followItemId,  Json? coverFrame)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _Asset() when $default != null:
return $default(_that.id,_that.name,_that.code,_that.catalogTitle,_that.originalTitle,_that.coverKey,_that.hasCover,_that.duration,_that.width,_that.height,_that.releaseDate,_that.studio,_that.medium,_that.followItemId,_that.coverFrame);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( int id,  String? name,  String? code,  String? catalogTitle,  String? originalTitle,  String? coverKey, @JsonKey(fromJson: flag)  bool hasCover,  num? duration,  int? width,  int? height,  String? releaseDate,  String? studio,  String? medium,  int? followItemId,  Json? coverFrame)  $default,) {final _that = this;
switch (_that) {
case _Asset():
return $default(_that.id,_that.name,_that.code,_that.catalogTitle,_that.originalTitle,_that.coverKey,_that.hasCover,_that.duration,_that.width,_that.height,_that.releaseDate,_that.studio,_that.medium,_that.followItemId,_that.coverFrame);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( int id,  String? name,  String? code,  String? catalogTitle,  String? originalTitle,  String? coverKey, @JsonKey(fromJson: flag)  bool hasCover,  num? duration,  int? width,  int? height,  String? releaseDate,  String? studio,  String? medium,  int? followItemId,  Json? coverFrame)?  $default,) {final _that = this;
switch (_that) {
case _Asset() when $default != null:
return $default(_that.id,_that.name,_that.code,_that.catalogTitle,_that.originalTitle,_that.coverKey,_that.hasCover,_that.duration,_that.width,_that.height,_that.releaseDate,_that.studio,_that.medium,_that.followItemId,_that.coverFrame);case _:
  return null;

}
}

}

/// @nodoc

@JsonSerializable(fieldRename: FieldRename.snake)
class _Asset extends Asset {
  const _Asset({required this.id, this.name, this.code, this.catalogTitle, this.originalTitle, this.coverKey, @JsonKey(fromJson: flag) this.hasCover = false, this.duration, this.width, this.height, this.releaseDate, this.studio, this.medium, this.followItemId, final  Json? coverFrame}): _coverFrame = coverFrame,super._();
  factory _Asset.fromJson(Map<String, dynamic> json) => _$AssetFromJson(json);

@override final  int id;
@override final  String? name;
@override final  String? code;
@override final  String? catalogTitle;
@override final  String? originalTitle;
@override final  String? coverKey;
@override@JsonKey(fromJson: flag) final  bool hasCover;
@override final  num? duration;
@override final  int? width;
@override final  int? height;
@override final  String? releaseDate;
@override final  String? studio;
@override final  String? medium;
@override final  int? followItemId;
 final  Json? _coverFrame;
@override Json? get coverFrame {
  final value = _coverFrame;
  if (value == null) return null;
  if (_coverFrame is EqualUnmodifiableMapView) return _coverFrame;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableMapView(value);
}


/// Create a copy of Asset
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$AssetCopyWith<_Asset> get copyWith => __$AssetCopyWithImpl<_Asset>(this, _$identity);

@override
Map<String, dynamic> toJson() {
  return _$AssetToJson(this, );
}

@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is _Asset&&(identical(other.id, id) || other.id == id)&&(identical(other.name, name) || other.name == name)&&(identical(other.code, code) || other.code == code)&&(identical(other.catalogTitle, catalogTitle) || other.catalogTitle == catalogTitle)&&(identical(other.originalTitle, originalTitle) || other.originalTitle == originalTitle)&&(identical(other.coverKey, coverKey) || other.coverKey == coverKey)&&(identical(other.hasCover, hasCover) || other.hasCover == hasCover)&&(identical(other.duration, duration) || other.duration == duration)&&(identical(other.width, width) || other.width == width)&&(identical(other.height, height) || other.height == height)&&(identical(other.releaseDate, releaseDate) || other.releaseDate == releaseDate)&&(identical(other.studio, studio) || other.studio == studio)&&(identical(other.medium, medium) || other.medium == medium)&&(identical(other.followItemId, followItemId) || other.followItemId == followItemId)&&const DeepCollectionEquality().equals(other._coverFrame, _coverFrame));
}

@JsonKey(includeFromJson: false, includeToJson: false)
@override
int get hashCode => Object.hash(runtimeType,id,name,code,catalogTitle,originalTitle,coverKey,hasCover,duration,width,height,releaseDate,studio,medium,followItemId,const DeepCollectionEquality().hash(_coverFrame));

@override
String toString() {
  return 'Asset(id: $id, name: $name, code: $code, catalogTitle: $catalogTitle, originalTitle: $originalTitle, coverKey: $coverKey, hasCover: $hasCover, duration: $duration, width: $width, height: $height, releaseDate: $releaseDate, studio: $studio, medium: $medium, followItemId: $followItemId, coverFrame: $coverFrame)';
}


}

/// @nodoc
abstract mixin class _$AssetCopyWith<$Res> implements $AssetCopyWith<$Res> {
  factory _$AssetCopyWith(_Asset value, $Res Function(_Asset) _then) = __$AssetCopyWithImpl;
@override @useResult
$Res call({
 int id, String? name, String? code, String? catalogTitle, String? originalTitle, String? coverKey,@JsonKey(fromJson: flag) bool hasCover, num? duration, int? width, int? height, String? releaseDate, String? studio, String? medium, int? followItemId, Json? coverFrame
});




}
/// @nodoc
class __$AssetCopyWithImpl<$Res>
    implements _$AssetCopyWith<$Res> {
  __$AssetCopyWithImpl(this._self, this._then);

  final _Asset _self;
  final $Res Function(_Asset) _then;

/// Create a copy of Asset
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? id = null,Object? name = freezed,Object? code = freezed,Object? catalogTitle = freezed,Object? originalTitle = freezed,Object? coverKey = freezed,Object? hasCover = null,Object? duration = freezed,Object? width = freezed,Object? height = freezed,Object? releaseDate = freezed,Object? studio = freezed,Object? medium = freezed,Object? followItemId = freezed,Object? coverFrame = freezed,}) {
  return _then(_Asset(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int,name: freezed == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String?,code: freezed == code ? _self.code : code // ignore: cast_nullable_to_non_nullable
as String?,catalogTitle: freezed == catalogTitle ? _self.catalogTitle : catalogTitle // ignore: cast_nullable_to_non_nullable
as String?,originalTitle: freezed == originalTitle ? _self.originalTitle : originalTitle // ignore: cast_nullable_to_non_nullable
as String?,coverKey: freezed == coverKey ? _self.coverKey : coverKey // ignore: cast_nullable_to_non_nullable
as String?,hasCover: null == hasCover ? _self.hasCover : hasCover // ignore: cast_nullable_to_non_nullable
as bool,duration: freezed == duration ? _self.duration : duration // ignore: cast_nullable_to_non_nullable
as num?,width: freezed == width ? _self.width : width // ignore: cast_nullable_to_non_nullable
as int?,height: freezed == height ? _self.height : height // ignore: cast_nullable_to_non_nullable
as int?,releaseDate: freezed == releaseDate ? _self.releaseDate : releaseDate // ignore: cast_nullable_to_non_nullable
as String?,studio: freezed == studio ? _self.studio : studio // ignore: cast_nullable_to_non_nullable
as String?,medium: freezed == medium ? _self.medium : medium // ignore: cast_nullable_to_non_nullable
as String?,followItemId: freezed == followItemId ? _self.followItemId : followItemId // ignore: cast_nullable_to_non_nullable
as int?,coverFrame: freezed == coverFrame ? _self._coverFrame : coverFrame // ignore: cast_nullable_to_non_nullable
as Json?,
  ));
}


}

// dart format on
