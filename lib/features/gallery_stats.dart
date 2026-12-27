import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/models.dart';
import '../data/repository.dart';
import '../theme/peach_theme.dart';
import 'common.dart';

const _photoSetUntitledCode = 'labels.photoSet.untitled';

String _formatLibraryBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const tb = 1024 * 1024 * 1024 * 1024;
  if (bytes >= tb) {
    return '${(bytes / tb).toStringAsFixed(2)} TB';
  }
  return formatByteSize(bytes);
}

String _formatStatsDuration(num seconds) {
  final value = seconds.isFinite ? seconds.toDouble() : 0.0;
  if (value <= 0) return '0 分钟';
  if (value < 60) return '< 1 分钟';
  if (value < 3600) return '${(value / 60).round()} 分钟';
  if (value < 48 * 3600) return '${(value / 3600).toStringAsFixed(1)} 小时';
  return '${(value / 86400).toStringAsFixed(1)} 天';
}

String _formatThousands(int value) {
  final negative = value < 0;
  final digits = value.abs().toString();
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) {
      buffer.write(',');
    }
    buffer.write(digits[i]);
  }
  return negative ? '-$buffer' : buffer.toString();
}

String _qualityLabel(String key, String labelCode) {
  if (labelCode == 'taste.qualityBand.low' || key.toLowerCase() == 'low') {
    return '低画质';
  }
  return key.isEmpty ? '其他' : key;
}

String _locationLabel(String key) => switch (key.toLowerCase()) {
  'local' => '本地',
  '115' => '115 网盘',
  'pikpak' => 'PikPak',
  'online' => '在线',
  '' => '未知来源',
  _ => key,
};

String _lengthBandLabel(String key) => switch (key.toLowerCase()) {
  'quick' => '短片',
  'short' => '较短',
  'medium' => '中等',
  'long' => '长片',
  '' => '其他',
  _ => key,
};

String _photoTitle(Json row, {String fallback = '未命名图集'}) {
  final code = string(row['title_code']);
  final title = string(row['title']).trim();
  if (code == _photoSetUntitledCode || title.isEmpty) {
    return fallback;
  }
  return title;
}

String _photoThumbPath(int id) =>
    Uri(path: '/photo-thumb', queryParameters: {'id': '$id'}).toString();

String _photoFullPath(int id) =>
    Uri(path: '/photo', queryParameters: {'id': '$id'}).toString();

String _sampleThumbPath(String code, int n) => Uri(
  path: '/sample-thumb',
  queryParameters: {'code': code, 'n': '$n'},
).toString();

String _sampleFullPath(String code, int n) => Uri(
  path: '/sample-image',
  queryParameters: {'code': code, 'n': '$n'},
).toString();

String _coverPath(String code) => Uri(
  path: '/cover',
  queryParameters: {'code': code, 'thumb': '2'},
).toString();

class _PhotoSetSummary {
  const _PhotoSetSummary({
    required this.kind,
    required this.title,
    required this.count,
    this.setId,
    this.code = '',
    this.bytes = 0,
    this.releaseDate = '',
    this.siteLabel = '',
    this.hasCover = false,
  });

  final String kind;
  final String title;
  final int count;
  final int? setId;
  final String code;
  final int bytes;
  final String releaseDate;
  final String siteLabel;
  final bool hasCover;

  bool get isCodeSet => kind == 'code' && code.isNotEmpty;

  String? get coverPath {
    if (isCodeSet) {
      return hasCover ? _coverPath(code) : _sampleThumbPath(code, 1);
    }
    if (setId != null && setId! > 0) {
      return _photoThumbPath(setId!);
    }
    return null;
  }

  String? get fallbackCoverPath {
    if (isCodeSet && hasCover) {
      return _sampleThumbPath(code, 1);
    }
    return null;
  }

  String get subtitle {
    if (isCodeSet) {
      final parts = [
        if (siteLabel.isNotEmpty) '$siteLabel 样张' else '官方样张',
        if (releaseDate.isNotEmpty) releaseDate,
      ];
      return parts.join(' · ');
    }
    if (bytes > 0) return _formatLibraryBytes(bytes);
    return '本地图集';
  }

  static _PhotoSetSummary? tryParse(Json row) {
    final kind = string(row['kind']);
    final count = integer(row['n']) ?? 0;
    if (count <= 0) return null;
    if (kind == 'code') {
      final code = string(row['code']).trim();
      if (code.isEmpty) return null;
      final name = string(row['name']).trim();
      final title = _photoTitle(
        row,
        fallback: name.isNotEmpty ? '$code $name' : code,
      );
      return _PhotoSetSummary(
        kind: 'code',
        title: title,
        count: count,
        code: code,
        releaseDate: string(row['release_date']).trim(),
        siteLabel: string(row['site_label']).trim(),
        hasCover: flag(row['has_cover']),
      );
    }
    final rawId = row['id'];
    final setId = rawId is num
        ? rawId.toInt()
        : int.tryParse(rawId?.toString() ?? '');
    if (setId == null || setId <= 0) return null;
    return _PhotoSetSummary(
      kind: 'dir',
      setId: setId,
      title: _photoTitle(row),
      count: count,
      bytes: integer(row['bytes']) ?? 0,
    );
  }
}

class _LocalPhotoItem {
  const _LocalPhotoItem({required this.id, required this.name});

  final int id;
  final String name;

  static _LocalPhotoItem? tryParse(Json row) {
    final id = integer(row['id']);
    if (id == null || id <= 0) return null;
    return _LocalPhotoItem(id: id, name: string(row['name']).trim());
  }
}

class _EntityPhotosData {
  const _EntityPhotosData({
    required this.sets,
    required this.items,
    required this.totalImages,
  });

  final List<_PhotoSetSummary> sets;
  final List<_LocalPhotoItem> items;
  final int totalImages;

  bool get isEmpty => sets.isEmpty && items.isEmpty;
}

/// 艺人 / 实体页可复用的「写真 / 图集」区块。
///
/// 独立异步请求 `GET /api/photos`，不阻塞主页面；当无图集或接口异常时静默隐藏。
class EntityPhotosSection extends ConsumerStatefulWidget {
  const EntityPhotosSection(
    this.kind,
    this.id, {
    this.name = '',
    this.topPadding = 20,
    super.key,
  });

  final String kind;
  final int id;
  final String name;
  final double topPadding;

  @override
  ConsumerState<EntityPhotosSection> createState() =>
      _EntityPhotosSectionState();
}

class _EntityPhotosSectionState extends ConsumerState<EntityPhotosSection> {
  _EntityPhotosData? _data;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant EntityPhotosSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.kind != widget.kind ||
        oldWidget.id != widget.id ||
        oldWidget.name != widget.name) {
      _load();
    }
  }

  Future<void> _load() async {
    if (widget.kind.isEmpty || (widget.id <= 0 && widget.name.isEmpty)) {
      if (mounted && _data != null) setState(() => _data = null);
      return;
    }
    final version = ++_generation;
    try {
      final raw = await ref.read(repoProvider).api.json('/api/photos', {
        'kind': widget.kind,
        if (widget.id > 0) 'id': '${widget.id}' else 'name': widget.name,
        'limit': '60',
      });
      if (!mounted || version != _generation) return;
      final sets = [
        for (final row in objects(raw['sets'])) ?_PhotoSetSummary.tryParse(row),
      ];
      final items = [
        for (final row in objects(raw['items'])) ?_LocalPhotoItem.tryParse(row),
      ];
      final codeSetImages = sets
          .where((item) => item.isCodeSet)
          .fold<int>(0, (sum, item) => sum + item.count);
      final dirSetImages = sets
          .where((item) => !item.isCodeSet)
          .fold<int>(0, (sum, item) => sum + item.count);
      final localBrowsable = dirSetImages > items.length
          ? dirSetImages
          : items.length;
      final totalImages = codeSetImages + localBrowsable;
      final parsed = _EntityPhotosData(
        sets: sets,
        items: items,
        totalImages: totalImages,
      );
      setState(() => _data = parsed.isEmpty ? null : parsed);
    } catch (_) {
      if (mounted && version == _generation && _data != null) {
        setState(() => _data = null);
      }
    }
  }

  void _openSet(_PhotoSetSummary photoSet) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PhotoSetPage(
          setId: photoSet.setId,
          code: photoSet.isCodeSet ? photoSet.code : null,
          sampleCount: photoSet.isCodeSet ? photoSet.count : 0,
          title: photoSet.title,
          subtitle: photoSet.subtitle,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (data == null || data.isEmpty) {
      return const SizedBox.shrink();
    }
    final t = context.peach;
    final summaryLabel = data.sets.isNotEmpty
        ? '${data.sets.length} 组 · ${data.totalImages} 张'
        : '${data.totalImages} 张';
    final fullItemPaths = [
      for (final item in data.items) _photoFullPath(item.id),
    ];

    return Padding(
      padding: EdgeInsets.only(top: widget.topPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '写真 / 图集',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 0,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: PeachMetaChip(summaryLabel),
                ),
              ),
            ],
          ),
          if (data.sets.isNotEmpty) ...[
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final photoSet in data.sets) ...[
                    _PhotoSetCard(
                      photoSet: photoSet,
                      onTap: () => _openSet(photoSet),
                    ),
                    const SizedBox(width: 10),
                  ],
                ],
              ),
            ),
          ],
          if (data.items.isNotEmpty) ...[
            SizedBox(height: data.sets.isNotEmpty ? 12 : 10),
            if (data.sets.isNotEmpty) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '散图直览',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: t.inkSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${data.items.length} 张',
                    maxLines: 1,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: t.inkTertiary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < data.items.length; i++) ...[
                    _LoosePhotoCard(
                      item: data.items[i],
                      index: i,
                      onTap: () =>
                          showPeachImagePreview(context, fullItemPaths, i),
                    ),
                    const SizedBox(width: 10),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PhotoSetCard extends StatelessWidget {
  const _PhotoSetCard({required this.photoSet, required this.onTap});

  final _PhotoSetSummary photoSet;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return SizedBox(
      width: 152,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                children: [
                  PeachImage(
                    photoSet.coverPath,
                    fallbackPath: photoSet.fallbackCoverPath,
                    ratio: 1.35,
                    borderRadius: PeachTheme.radiusMd,
                    placeholderIcon: Icons.photo_library_outlined,
                  ),
                  Positioned(
                    left: 6,
                    right: 6,
                    bottom: 6,
                    child: Align(
                      alignment: Alignment.bottomRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0xCC110E13),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: Text(
                              '${photoSet.count} 张',
                              maxLines: 1,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                photoSet.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: t.inkPrimary,
                  fontWeight: FontWeight.w500,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                photoSet.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: t.inkSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LoosePhotoCard extends StatelessWidget {
  const _LoosePhotoCard({
    required this.item,
    required this.index,
    required this.onTap,
  });

  final _LocalPhotoItem item;
  final int index;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: '预览照片 ${index + 1}',
    child: SizedBox(
      width: 108,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
          onTap: onTap,
          child: PeachImage(
            _photoThumbPath(item.id),
            ratio: 1,
            borderRadius: PeachTheme.radiusMd,
            placeholderIcon: Icons.photo_outlined,
          ),
        ),
      ),
    ),
  );
}

class _GalleryPhotoEntry {
  const _GalleryPhotoEntry({
    required this.keyId,
    required this.thumbPath,
    required this.fullPath,
    this.label = '',
  });

  final String keyId;
  final String thumbPath;
  final String fullPath;
  final String label;
}

/// 套图浏览页：支持本地目录图集（`GET /api/photo-set?id=<setId>`）与作品官方样张集（`code` + `sampleCount`）。
///
/// 点击任一图片复用 `showPeachImagePreview` 全屏缩放画廊浏览。
class PhotoSetPage extends ConsumerStatefulWidget {
  const PhotoSetPage({
    this.setId,
    this.code,
    this.sampleCount = 0,
    this.title = '',
    this.subtitle = '',
    super.key,
  });

  final int? setId;
  final String? code;
  final int sampleCount;
  final String title;
  final String subtitle;

  @override
  ConsumerState<PhotoSetPage> createState() => _PhotoSetPageState();
}

class _PhotoSetPageState extends ConsumerState<PhotoSetPage> {
  final List<_GalleryPhotoEntry> _entries = [];
  late String _title = widget.title.trim();
  String _location = '';
  String _seed = '';
  int _total = 0;
  int _offset = 0;
  int _generation = 0;
  bool _hasMore = false;
  bool _busy = false;
  bool _retryReset = false;
  Object? _failure;

  bool get _isDirSet => widget.setId != null && widget.setId! > 0;
  bool get _isCodeSet =>
      !_isDirSet &&
      widget.code != null &&
      widget.code!.trim().isNotEmpty &&
      widget.sampleCount > 0;

  @override
  void initState() {
    super.initState();
    _initEntries();
  }

  void _initEntries() {
    if (_isDirSet) {
      _loadDirSet(reset: true);
      return;
    }
    if (_isCodeSet) {
      final code = widget.code!.trim();
      final count = widget.sampleCount.clamp(0, 500);
      _entries
        ..clear()
        ..addAll([
          for (var i = 1; i <= count; i++)
            _GalleryPhotoEntry(
              keyId: '$code:$i',
              thumbPath: _sampleThumbPath(code, i),
              fullPath: _sampleFullPath(code, i),
              label: '$code #$i',
            ),
        ]);
      _total = count;
      if (_title.isEmpty) _title = code;
    }
  }

  Future<void> _loadDirSet({bool reset = false}) async {
    if (!_isDirSet) return;
    if (!reset && _busy) return;
    final version = ++_generation;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      final start = reset ? 0 : _offset;
      final data = await ref.read(repoProvider).api.json('/api/photo-set', {
        'id': '${widget.setId}',
        'limit': '120',
        'offset': '$start',
        if (!reset && _seed.isNotEmpty) 'seed': _seed,
      });
      if (!mounted || version != _generation) return;
      final rows = objects(data['items']);
      final page = <_GalleryPhotoEntry>[];
      for (final row in rows) {
        final item = _LocalPhotoItem.tryParse(row);
        if (item == null) continue;
        page.add(
          _GalleryPhotoEntry(
            keyId: '${item.id}',
            thumbPath: _photoThumbPath(item.id),
            fullPath: _photoFullPath(item.id),
            label: item.name,
          ),
        );
      }
      if (reset) _entries.clear();
      final seen = _entries.map((e) => e.keyId).toSet();
      _entries.addAll(page.where((e) => seen.add(e.keyId)));
      _offset = start + rows.length;
      _total = integer(data['total']) ?? _entries.length;
      _hasMore = flag(data['has_more']) && rows.isNotEmpty;
      _seed = string(data['seed']);
      _location = string(data['location']);
      final fetchedTitle = _photoTitle(data, fallback: '');
      if (fetchedTitle.isNotEmpty) {
        _title = fetchedTitle;
      } else if (_title.isEmpty) {
        _title = '未命名图集';
      }
    } catch (error) {
      if (mounted && version == _generation) {
        _failure = error;
        _retryReset = reset;
      }
    } finally {
      if (mounted && version == _generation) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _refresh() async {
    if (_isDirSet) {
      ref.read(repoProvider).clearMissingImages();
      ref.read(imageEpochProvider.notifier).state++;
      await _loadDirSet(reset: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveTitle = _title.isNotEmpty ? _title : '图集';
    final totalCount = _total > 0 ? _total : _entries.length;
    final fullPaths = [for (final item in _entries) item.fullPath];
    final metaChips = <String>[
      if (totalCount > 0) '共 $totalCount 张',
      if (widget.subtitle.trim().isNotEmpty) widget.subtitle.trim(),
      if (_location.isNotEmpty && widget.subtitle.trim().isEmpty)
        _locationLabel(_location),
    ];

    return Scaffold(
      appBar: AppBar(title: Text(effectiveTitle)),
      body: _entries.isEmpty && _busy
          ? const Center(child: CircularProgressIndicator())
          : _entries.isEmpty && _failure != null
          ? FailurePanel(_failure!, () => _loadDirSet(reset: true))
          : RefreshIndicator(
              onRefresh: _refresh,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  if (metaChips.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (var i = 0; i < metaChips.length; i++)
                              PeachMetaChip(metaChips[i], highlighted: i == 0),
                          ],
                        ),
                      ),
                    ),
                  if (_entries.isEmpty)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: PeachEmptyState(
                        icon: Icons.photo_library_outlined,
                        title: '暂无图片',
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                      sliver: SliverLayoutBuilder(
                        builder: (context, constraints) {
                          final width = constraints.crossAxisExtent;
                          final columns = width >= 900
                              ? 5
                              : width >= 600
                              ? 4
                              : width >= 340
                              ? 3
                              : 2;
                          return SliverGrid(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: columns,
                                  mainAxisSpacing: 8,
                                  crossAxisSpacing: 8,
                                  childAspectRatio: 1,
                                ),
                            delegate: SliverChildBuilderDelegate((
                              context,
                              index,
                            ) {
                              final entry = _entries[index];
                              return Semantics(
                                button: true,
                                label: '查看第 ${index + 1} 张图片',
                                child: Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(
                                      PeachTheme.radiusSm,
                                    ),
                                    onTap: () => showPeachImagePreview(
                                      context,
                                      fullPaths,
                                      index,
                                    ),
                                    child: PeachImage(
                                      entry.thumbPath,
                                      ratio: null,
                                      fit: BoxFit.cover,
                                      borderRadius: PeachTheme.radiusSm,
                                      placeholderIcon: Icons.photo_outlined,
                                    ),
                                  ),
                                ),
                              );
                            }, childCount: _entries.length),
                          );
                        },
                      ),
                    ),
                  if (_failure != null)
                    SliverToBoxAdapter(
                      child: FailurePanel(
                        _failure!,
                        () =>
                            _loadDirSet(reset: _retryReset || _entries.isEmpty),
                      ),
                    )
                  else if (_hasMore)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 24),
                        child: Center(
                          child: TextButton(
                            onPressed: _busy ? null : () => _loadDirSet(),
                            child: Text(_busy ? '加载中…' : '加载更多'),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

class _QualityBand {
  const _QualityBand({required this.label, required this.count});

  final String label;
  final int count;
}

class _LocationSummary {
  const _LocationSummary({
    required this.label,
    required this.videos,
    required this.bytes,
  });

  final String label;
  final int videos;
  final int bytes;
}

class _LengthBand {
  const _LengthBand({required this.label, required this.count});

  final String label;
  final int count;
}

class _RankedPerformer {
  const _RankedPerformer({
    required this.id,
    required this.name,
    required this.count,
    required this.avatarPath,
  });

  final int id;
  final String name;
  final int count;
  final String? avatarPath;
}

class _RankedTag {
  const _RankedTag({required this.name, required this.count});

  final String name;
  final int count;
}

class _RankedStudio {
  const _RankedStudio({
    required this.name,
    required this.count,
    required this.logoPath,
  });

  final String name;
  final int count;
  final String? logoPath;
}

class _RealWatchItem {
  const _RealWatchItem({
    required this.assetId,
    required this.title,
    required this.coverPath,
    required this.playSeconds,
    required this.durationSeconds,
    required this.maxReached,
    required this.oCount,
    required this.seekCount,
    required this.lastPlayedMs,
  });

  final int assetId;
  final String title;
  final String? coverPath;
  final double playSeconds;
  final double durationSeconds;
  final double maxReached;
  final int oCount;
  final int seekCount;
  final int lastPlayedMs;

  double? get realRatio => durationSeconds > 0
      ? (playSeconds / durationSeconds).clamp(0.0, 99.0)
      : null;

  bool get isSkimmed =>
      durationSeconds > 0 &&
      playSeconds > 0 &&
      maxReached > 0.6 &&
      (playSeconds / durationSeconds) < (maxReached - 0.25);
}

class _RealWatchData {
  const _RealWatchData({
    required this.sourceLabel,
    required this.syncedWithPeach,
    required this.totalPlaySeconds,
    required this.playedCount,
    required this.seenCount,
    required this.oTotal,
    required this.skimmedCount,
    required this.localSeekCount,
    required this.replays,
    required this.recent,
    required this.activeDays30,
    required this.peakHourRange,
  });

  final String sourceLabel;
  final bool syncedWithPeach;
  final double totalPlaySeconds;
  final int playedCount;
  final int seenCount;
  final int oTotal;
  final int skimmedCount;
  final int localSeekCount;
  final List<({int plays, int count})> replays;
  final List<_RealWatchItem> recent;
  final int activeDays30;
  final String? peakHourRange;

  bool get hasAnyData =>
      totalPlaySeconds > 0 ||
      playedCount > 0 ||
      seenCount > 0 ||
      oTotal > 0 ||
      localSeekCount > 0 ||
      recent.isNotEmpty ||
      replays.isNotEmpty;

  static String _formatSnapshotTime(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final mm = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    return '$mm-$dd $hh:$mi';
  }

  static _RealWatchData build({
    required Json stats,
    required LocalWatchSummary local,
    required bool syncEnabled,
    required bool fromRemote,
    bool fromCache = false,
    int? cachedSyncedAt,
  }) {
    final consumption = object(stats['consumption']);
    final hasRemoteConsumption = consumption.isNotEmpty;
    final remoteSecs =
        consumption['play_seconds'] is num &&
            (consumption['play_seconds'] as num).isFinite
        ? (consumption['play_seconds'] as num).toDouble()
        : null;
    final remotePlayed = integer(consumption['played']);
    final remoteSeen = integer(consumption['seen']);
    final remoteOTotal = integer(consumption['o_total']);
    final remoteSkimmed = integer(consumption['skimmed']);

    final localFloor = fromRemote
        ? local.confirmedTotalPlaySeconds
        : local.totalPlaySeconds;
    final totalPlaySeconds = (hasRemoteConsumption && remoteSecs != null)
        ? math.max(
            remoteSecs + local.localOnlyPlaySeconds + local.unsentPlaySeconds,
            localFloor,
          )
        : localFloor;
    final playedCount = hasRemoteConsumption && remotePlayed != null
        ? math.max(remotePlayed, local.playedCount)
        : local.playedCount;
    final seenCount = hasRemoteConsumption && remoteSeen != null
        ? (fromRemote ? remoteSeen : math.max(remoteSeen, local.watchedCount))
        : local.watchedCount;
    final oTotal = hasRemoteConsumption && remoteOTotal != null
        ? (fromRemote
              ? remoteOTotal
              : math.max(remoteOTotal, local.totalClimaxCount))
        : local.totalClimaxCount;
    final skimmedCount = hasRemoteConsumption && remoteSkimmed != null
        ? (fromRemote
              ? remoteSkimmed
              : math.max(remoteSkimmed, local.skimmedCount))
        : local.skimmedCount;

    final remoteReplays = <({int plays, int count})>[];
    for (final row in objects(stats['replays'])) {
      final k = integer(row['k']) ?? 0;
      final n = integer(row['n']) ?? 0;
      if (k > 0 && n > 0) {
        remoteReplays.add((plays: k, count: n));
      }
    }
    final replays = remoteReplays.isNotEmpty ? remoteReplays : local.replays;

    final localById = {for (final item in local.recent) item.assetId: item};
    final recent = <_RealWatchItem>[];
    final seenIds = <int>{};
    for (final row in objects(stats['recent'])) {
      if (row['id'] is! int) continue;
      final kind = string(row['kind']);
      if (kind.isNotEmpty && kind != 'library') continue;
      final id = row['id'] as int;
      if (!seenIds.add(id)) continue;
      final asset = Asset.fromJson(row);
      final localRow = localById[id];
      final remotePlaySecs =
          row['play_seconds'] is num && (row['play_seconds'] as num).isFinite
          ? (row['play_seconds'] as num).toDouble().clamp(0.0, 1e9)
          : 0.0;
      final remoteDur =
          row['duration'] is num && (row['duration'] as num).isFinite
          ? (row['duration'] as num).toDouble().clamp(0.0, 1e9)
          : 0.0;
      final remoteMax =
          row['max_reached'] is num && (row['max_reached'] as num).isFinite
          ? (row['max_reached'] as num).toDouble().clamp(0.0, 1.0)
          : 0.0;
      final remoteLast = safeUnixSecondsToMs(row['last_played']) ?? 0;
      final remoteO = integer(row['o_count']);
      final remoteSeeks = integer(row['seek_count']) ?? 0;
      final itemFloor = fromRemote
          ? (localRow?.confirmedPlaySeconds ?? 0.0)
          : (localRow?.playSeconds ?? 0.0);
      final mergedPlaySecs = math.max(
        remotePlaySecs +
            (localRow?.localOnlyPlaySeconds ?? 0.0) +
            (localRow?.unsentPlaySeconds ?? 0.0),
        itemFloor,
      );
      recent.add(
        _RealWatchItem(
          assetId: id,
          title: asset.title,
          coverPath: asset.cover(2) ?? localRow?.coverPath,
          playSeconds: mergedPlaySecs,
          durationSeconds: remoteDur > 0
              ? remoteDur
              : (localRow?.durationSeconds ?? 0.0),
          maxReached: math.max(remoteMax, localRow?.maxReached ?? 0.0),
          oCount: fromRemote
              ? (remoteO ?? localRow?.oCount ?? 0)
              : math.max(remoteO ?? 0, localRow?.oCount ?? 0),
          seekCount: math.max(remoteSeeks, localRow?.seekCount ?? 0),
          lastPlayedMs: math.max(remoteLast, localRow?.lastPlayedAt ?? 0),
        ),
      );
    }
    for (final item in local.recent) {
      if (!seenIds.add(item.assetId)) continue;
      recent.add(
        _RealWatchItem(
          assetId: item.assetId,
          title: item.title,
          coverPath: item.coverPath,
          playSeconds: item.playSeconds,
          durationSeconds: item.durationSeconds,
          maxReached: item.maxReached,
          oCount: item.oCount,
          seekCount: item.seekCount,
          lastPlayedMs: item.lastPlayedAt,
        ),
      );
    }
    recent.sort((a, b) {
      final ts = b.lastPlayedMs.compareTo(a.lastPlayedMs);
      if (ts != 0) return ts;
      return b.playSeconds.compareTo(a.playSeconds);
    });

    final activity = object(stats['play_activity']);
    var activeDays30 = 0;
    final cutoff = DateTime.now().subtract(const Duration(days: 30));
    for (final row in objects(activity['days'])) {
      final count = integer(row['count']) ?? 0;
      if (count <= 0) continue;
      final parsed = DateTime.tryParse(string(row['date']));
      if (parsed != null && !parsed.isBefore(cutoff)) {
        activeDays30++;
      }
    }
    final hourBuckets = <int, int>{};
    for (final row in objects(activity['hours'])) {
      final hour = integer(row['hour']);
      final count = integer(row['count']) ?? 0;
      if (hour == null || hour < 0 || hour > 23 || count <= 0) continue;
      final slot = (hour ~/ 2) * 2;
      hourBuckets[slot] = (hourBuckets[slot] ?? 0) + count;
    }
    String? peakHourRange;
    if (hourBuckets.isNotEmpty) {
      final best = hourBuckets.entries.reduce(
        (a, b) => a.value >= b.value ? a : b,
      );
      final start = best.key.toString().padLeft(2, '0');
      final end = ((best.key + 2) % 24).toString().padLeft(2, '0');
      peakHourRange = '$start:00–$end:00';
    }

    final sourceLabel = fromRemote
        ? (syncEnabled ? '与 Peach 双向同步' : 'Peach 服务端统计')
        : fromCache
        ? (cachedSyncedAt != null && cachedSyncedAt > 0
              ? '上次同步快照 · ${_formatSnapshotTime(cachedSyncedAt)}'
              : '上次同步快照')
        : '本机观影统计';
    return _RealWatchData(
      sourceLabel: sourceLabel,
      syncedWithPeach: fromRemote && syncEnabled,
      totalPlaySeconds: totalPlaySeconds,
      playedCount: playedCount,
      seenCount: seenCount,
      oTotal: oTotal,
      skimmedCount: skimmedCount,
      localSeekCount: local.totalSeekCount,
      replays: replays,
      recent: recent.take(10).toList(),
      activeDays30: activeDays30,
      peakHourRange: peakHourRange,
    );
  }
}

class _StatsViewData {
  const _StatsViewData({
    required this.videoCount,
    required this.imageCount,
    required this.totalBytes,
    required this.hasLibraryDuration,
    required this.durationLabel,
    required this.durationSeconds,
    required this.playedCount,
    required this.likedCount,
    required this.qualities,
    required this.lengths,
    required this.locations,
    required this.performers,
    required this.tags,
    required this.studios,
    required this.realWatch,
    required this.partialError,
  });

  final int? videoCount;
  final int imageCount;
  final int? totalBytes;
  final bool hasLibraryDuration;
  final String durationLabel;
  final num? durationSeconds;
  final int? playedCount;
  final int likedCount;
  final List<_QualityBand> qualities;
  final List<_LengthBand> lengths;
  final List<_LocationSummary> locations;
  final List<_RankedPerformer> performers;
  final List<_RankedTag> tags;
  final List<_RankedStudio> studios;
  final _RealWatchData realWatch;
  final bool partialError;

  factory _StatsViewData.parse(
    Json stats,
    Json tops, {
    required bool partialError,
    required LocalWatchSummary localWatch,
    required bool syncEnabled,
    required bool hasRemoteStats,
    bool hasCachedStats = false,
    int? cachedSyncedAt,
  }) {
    final byLoc = objects(stats['by_loc']);
    final byMedium = objects(stats['by_medium']);
    final attribution = object(stats['attribution']);
    final consumption = object(stats['consumption']);
    final storageSummary = object(stats['storage_summary']);

    int? videoCount = integer(attribution['videos']);
    if (videoCount == null && byLoc.isNotEmpty) {
      var sum = 0;
      var hasVideoField = false;
      for (final row in byLoc) {
        final videos = integer(row['videos']);
        if (videos != null) {
          sum += videos;
          hasVideoField = true;
        }
      }
      if (hasVideoField) videoCount = sum;
    }
    if (videoCount == null && byMedium.isNotEmpty) {
      var sum = 0;
      var hasVideoRow = false;
      for (final row in byMedium) {
        if (string(row['k']).toLowerCase() == 'video') {
          final count = integer(row['n']);
          if (count != null) {
            sum += count;
            hasVideoRow = true;
          }
        }
      }
      if (hasVideoRow) videoCount = sum;
    }

    var imageCount = 0;
    for (final row in byMedium) {
      if (string(row['k']).toLowerCase() == 'image') {
        imageCount += integer(row['n']) ?? 0;
      }
    }

    int? totalBytes;
    if (byLoc.isNotEmpty) {
      var sum = 0;
      var found = false;
      for (final row in byLoc) {
        final b = integer(row['bytes']);
        if (b != null) {
          sum += b;
          found = true;
        }
      }
      if (found) totalBytes = sum;
    }
    if (totalBytes == null && byMedium.isNotEmpty) {
      var sum = 0;
      var found = false;
      for (final row in byMedium) {
        final b = integer(row['bytes']);
        if (b != null) {
          sum += b;
          found = true;
        }
      }
      if (found) totalBytes = sum;
    }
    totalBytes ??= integer(storageSummary['used']);

    final rawTotalDuration =
        stats['total_duration'] ?? stats['duration_seconds'];
    final rawPlaySeconds = consumption['play_seconds'];
    final bool hasLibraryDuration =
        rawTotalDuration is num && rawTotalDuration.isFinite;
    final String durationLabel = hasLibraryDuration ? '总时长' : '累计观看';
    final num? durationSeconds = hasLibraryDuration
        ? rawTotalDuration
        : (rawPlaySeconds is num && rawPlaySeconds.isFinite
              ? rawPlaySeconds
              : null);

    final playedCount =
        integer(consumption['played']) ?? integer(consumption['seen']);
    final likedCount = integer(consumption['liked']) ?? 0;

    final qualityRows = objects(stats['by_quality']).isNotEmpty
        ? objects(stats['by_quality'])
        : objects(stats['by_resolution']);
    final qualities = <_QualityBand>[];
    for (final row in qualityRows) {
      final count = integer(row['n']) ?? 0;
      if (count <= 0) continue;
      qualities.add(
        _QualityBand(
          label: _qualityLabel(string(row['k']), string(row['label_code'])),
          count: count,
        ),
      );
    }

    final lengths = <_LengthBand>[];
    for (final row in objects(stats['by_length'])) {
      final count = integer(row['n']) ?? 0;
      if (count <= 0) continue;
      lengths.add(
        _LengthBand(label: _lengthBandLabel(string(row['k'])), count: count),
      );
    }

    final locations = <_LocationSummary>[];
    for (final row in byLoc) {
      final videos = integer(row['videos']) ?? integer(row['n']) ?? 0;
      final bytes = integer(row['bytes']) ?? 0;
      if (videos <= 0 && bytes <= 0) continue;
      locations.add(
        _LocationSummary(
          label: _locationLabel(string(row['k'])),
          videos: videos,
          bytes: bytes,
        ),
      );
    }

    final performers = <_RankedPerformer>[];
    for (final row in objects(tops['performers'])) {
      final id = integer(row['id']);
      final name = string(row['k']).trim();
      final count = integer(row['n']) ?? 0;
      if (id == null || id <= 0 || name.isEmpty) continue;
      final rep = integer(row['rep']);
      final avatarPath = flag(row['has_image'])
          ? '/entity-image?kind=performer&id=$id&thumb=1'
          : (flag(row['has_avatar']) && rep != null && rep > 0)
          ? '/avatar?id=$rep'
          : null;
      performers.add(
        _RankedPerformer(
          id: id,
          name: name,
          count: count,
          avatarPath: avatarPath,
        ),
      );
    }

    final tagRows = objects(stats['top_tags']).isNotEmpty
        ? objects(stats['top_tags'])
        : objects(tops['tags']);
    final tags = <_RankedTag>[];
    const internalTagPrefixes = (
      'performer:',
      'studio:',
      'series:',
      'creator:',
      'director:',
      'actor:',
      'label:',
    );
    for (final row in tagRows) {
      final name = string(row['k']).trim();
      final count = integer(row['n']) ?? 0;
      if (name.isEmpty) continue;
      final lower = name.toLowerCase();
      if (lower.startsWith(internalTagPrefixes.$1) ||
          lower.startsWith(internalTagPrefixes.$2) ||
          lower.startsWith(internalTagPrefixes.$3) ||
          lower.startsWith(internalTagPrefixes.$4) ||
          lower.startsWith(internalTagPrefixes.$5) ||
          lower.startsWith(internalTagPrefixes.$6) ||
          lower.startsWith(internalTagPrefixes.$7)) {
        continue;
      }
      tags.add(_RankedTag(name: name, count: count));
    }

    final studios = <_RankedStudio>[];
    for (final row in objects(tops['studios'])) {
      final name = string(row['k']).trim();
      final count = integer(row['n']) ?? 0;
      if (name.isEmpty) continue;
      final logoPath = flag(row['has_logo'])
          ? Uri(
              path: '/logo',
              queryParameters: {'studio': name, 'variant': 'icon'},
            ).toString()
          : null;
      studios.add(_RankedStudio(name: name, count: count, logoPath: logoPath));
    }

    final realWatch = _RealWatchData.build(
      stats: stats,
      local: localWatch,
      syncEnabled: syncEnabled,
      fromRemote: hasRemoteStats,
      fromCache: !hasRemoteStats && hasCachedStats,
      cachedSyncedAt: cachedSyncedAt,
    );
    final effectiveDurationSeconds = hasLibraryDuration
        ? durationSeconds
        : (durationSeconds != null ? realWatch.totalPlaySeconds : null);

    return _StatsViewData(
      videoCount: videoCount,
      imageCount: imageCount,
      totalBytes: totalBytes,
      hasLibraryDuration: hasLibraryDuration,
      durationLabel: durationLabel,
      durationSeconds: effectiveDurationSeconds,
      playedCount: playedCount,
      likedCount: likedCount,
      qualities: qualities,
      lengths: lengths,
      locations: locations,
      performers: performers,
      tags: tags,
      studios: studios,
      realWatch: realWatch,
      partialError: partialError,
    );
  }
}

/// 片库统计与榜单页（`GET /api/stats` + `GET /api/tops`）。
class StatsPage extends ConsumerStatefulWidget {
  const StatsPage({super.key});

  @override
  ConsumerState<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends ConsumerState<StatsPage> {
  Future<_StatsViewData> _load(Repository repo) async {
    Future<(Json?, Object?)> safeGet(
      String path, [
      Map<String, dynamic> params = const {},
    ]) async {
      try {
        return (await repo.api.json(path, params), null);
      } catch (error) {
        return (null, error);
      }
    }

    final syncEnabled = await repo.isSyncEnabled();
    final results = await Future.wait([
      safeGet('/api/stats'),
      safeGet('/api/tops', {'n': '20'}),
    ]);
    final (stats, statsError) = results[0];
    final (tops, topsError) = results[1];
    final localWatch = await repo.localWatchSummary();
    final cachedStats = stats == null
        ? await repo.cachedRemoteWatchStats()
        : null;
    final hasLocalWatch =
        localWatch.recent.isNotEmpty ||
        localWatch.playedCount > 0 ||
        localWatch.totalPlaySeconds > 0 ||
        localWatch.watchedCount > 0 ||
        localWatch.totalClimaxCount > 0 ||
        localWatch.totalSeekCount > 0;
    if (stats == null &&
        tops == null &&
        cachedStats == null &&
        !hasLocalWatch) {
      throw statsError ?? topsError ?? const PeachFailure('无法加载片库统计');
    }
    return _StatsViewData.parse(
      stats ?? cachedStats ?? const {},
      tops ?? const {},
      partialError: statsError != null || topsError != null,
      localWatch: localWatch,
      syncEnabled: syncEnabled,
      hasRemoteStats: stats != null,
      hasCachedStats: stats == null && cachedStats != null,
      cachedSyncedAt: integer(cachedStats?['synced_at']),
    );
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(repoProvider);
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(title: const Text('片库统计')),
      body: LoadPane<_StatsViewData>(
        key: ObjectKey(repo),
        load: () => _load(repo),
        builder: (data, refresh) => RefreshIndicator(
          onRefresh: () async {
            if (await repo.isSyncEnabled()) {
              await repo.syncQuietly().timeout(
                const Duration(seconds: 6),
                onTimeout: () => false,
              );
            }
            await refresh();
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
            children: [
              if (data.partialError)
                const Align(
                  alignment: Alignment.centerLeft,
                  child: OfflineBanner(text: '部分统计数据加载失败，已显示可用内容'),
                ),
              _StatsOverviewCard(data: data),
              if (data.realWatch.hasAnyData) ...[
                const SizedBox(height: 16),
                _RealWatchStatsCard(
                  watch: data.realWatch,
                  showDurationTile:
                      data.hasLibraryDuration || data.durationSeconds == null,
                  onOpenAsset: (id) => context.push('/item/$id'),
                ),
              ],
              if (data.locations.isNotEmpty || data.lengths.isNotEmpty) ...[
                const SizedBox(height: 16),
                _InventoryBreakdownCard(data: data),
              ],
              if (data.performers.isNotEmpty) ...[
                const SizedBox(height: 24),
                const PeachSectionHeader(title: '高频艺人'),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < data.performers.length; i++) ...[
                        _TopPerformerCard(
                          rank: i + 1,
                          performer: data.performers[i],
                          onTap: () => context.push(
                            '/person/performer/${data.performers[i].id}',
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                    ],
                  ),
                ),
              ],
              if (data.tags.isNotEmpty) ...[
                const SizedBox(height: 22),
                const PeachSectionHeader(title: '高频标签'),
                const SizedBox(height: 8),
                PeachTagWrap(
                  items: [
                    for (final tag in data.tags.take(24))
                      PeachTagItem(
                        tag.count > 0 ? '${tag.name} · ${tag.count}' : tag.name,
                        onTap: () =>
                            context.push(route('/catalog', {'tag': tag.name})),
                      ),
                  ],
                ),
              ],
              if (data.studios.isNotEmpty) ...[
                const SizedBox(height: 24),
                const PeachSectionHeader(title: '高频厂牌'),
                const SizedBox(height: 10),
                _TopStudiosCard(
                  studios: data.studios,
                  onTap: (studio) => context.push(
                    route('/catalog', {'scope': studio.name, 'kind': 'studio'}),
                  ),
                ),
              ],
              if (data.performers.isEmpty &&
                  data.tags.isEmpty &&
                  data.studios.isEmpty) ...[
                const SizedBox(height: 24),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.surfaceElevated,
                    borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                    border: Border.all(color: t.border),
                  ),
                  child: const PeachEmptyState(
                    icon: Icons.bar_chart_rounded,
                    title: '暂无榜单数据',
                    subtitle: '片库完成扫描与归类后将自动展示排行',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StatsOverviewCard extends StatelessWidget {
  const _StatsOverviewCard({required this.data});

  final _StatsViewData data;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final metrics = [
      (
        icon: Icons.movie_outlined,
        label: '总作品数',
        value: data.videoCount == null
            ? '—'
            : _formatThousands(data.videoCount!),
        sub: data.imageCount > 0
            ? '图片 ${_formatThousands(data.imageCount)}'
            : null,
        highlight: true,
      ),
      (
        icon: Icons.storage_rounded,
        label: '总容量',
        value: data.totalBytes == null
            ? '—'
            : _formatLibraryBytes(data.totalBytes!),
        sub: null,
        highlight: false,
      ),
      (
        icon: Icons.schedule_rounded,
        label: data.durationLabel,
        value: data.durationSeconds == null
            ? '—'
            : _formatStatsDuration(data.durationSeconds!),
        sub: null,
        highlight: false,
      ),
      (
        icon: Icons.visibility_outlined,
        label: '已看作品',
        value: data.playedCount == null
            ? '—'
            : _formatThousands(data.playedCount!),
        sub: data.likedCount > 0
            ? '喜欢 ${_formatThousands(data.likedCount)}'
            : null,
        highlight: false,
      ),
    ];

    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.surfaceElevated,
        borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
        border: Border.all(color: t.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = constraints.maxWidth >= 280 ? 2 : 1;
                const spacing = 10.0;
                final itemWidth = columns == 2
                    ? (constraints.maxWidth - spacing) / 2
                    : constraints.maxWidth;
                return Wrap(
                  spacing: spacing,
                  runSpacing: spacing,
                  children: [
                    for (final metric in metrics)
                      SizedBox(
                        width: itemWidth,
                        child: _MetricTile(
                          icon: metric.icon,
                          label: metric.label,
                          value: metric.value,
                          sub: metric.sub,
                          highlight: metric.highlight,
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 16),
            Divider(height: 1, color: t.border),
            const SizedBox(height: 14),
            _QualityDistributionSection(qualities: data.qualities),
          ],
        ),
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.icon,
    required this.label,
    required this.value,
    this.sub,
    this.highlight = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final String? sub;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: highlight ? t.accentSoft : t.surfaceTonal,
        borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
        border: Border.all(
          color: highlight ? t.accent.withValues(alpha: 0.35) : t.border,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  icon,
                  size: 15,
                  color: highlight ? t.accentText : t.inkSecondary,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: highlight ? t.accentText : t.inkSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                maxLines: 1,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: t.inkPrimary,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (sub != null) ...[
              const SizedBox(height: 2),
              Text(
                sub!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: t.inkSecondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _QualityDistributionSection extends StatelessWidget {
  const _QualityDistributionSection({required this.qualities});

  final List<_QualityBand> qualities;

  static List<Color> _palette(BuildContext context) {
    final t = context.peach;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return [
      t.accent,
      t.leaf,
      dark ? const Color(0xFF7CB7F0) : const Color(0xFF3A7BD5),
      dark ? const Color(0xFFF0BE74) : const Color(0xFFD1882A),
      dark ? const Color(0xFFB59AE8) : const Color(0xFF7E57C2),
      t.inkTertiary,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final total = qualities.fold<int>(0, (sum, item) => sum + item.count);
    final colors = _palette(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '分辨率分布',
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(color: t.inkPrimary),
        ),
        const SizedBox(height: 10),
        if (total <= 0)
          Text(
            '暂无分辨率分布数据',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: t.inkTertiary),
          )
        else ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
            child: SizedBox(
              height: 10,
              child: Row(
                children: [
                  for (var i = 0; i < qualities.length; i++)
                    Expanded(
                      flex: ((qualities[i].count * 1000) / total).round().clamp(
                        1,
                        1000,
                      ),
                      child: ColoredBox(
                        color: colors[i % colors.length],
                        child: const SizedBox.expand(),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              for (var i = 0; i < qualities.length; i++)
                _QualityLegendItem(
                  color: colors[i % colors.length],
                  label: qualities[i].label,
                  count: qualities[i].count,
                  percent: ((qualities[i].count * 100) / total).round(),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _QualityLegendItem extends StatelessWidget {
  const _QualityLegendItem({
    required this.color,
    required this.label,
    required this.count,
    required this.percent,
  });

  final Color color;
  final String label;
  final int count;
  final int percent;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            '$label · ${_formatThousands(count)} ($percent%)',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: t.inkSecondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _InventoryBreakdownCard extends StatelessWidget {
  const _InventoryBreakdownCard({required this.data});

  final _StatsViewData data;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.surfaceElevated,
        borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
        border: Border.all(color: t.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (data.locations.isNotEmpty) ...[
              Text('存储来源', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 10),
              for (var i = 0; i < data.locations.length; i++) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        data.locations[i].label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: t.inkPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        '${_formatThousands(data.locations[i].videos)} 部 · ${_formatLibraryBytes(data.locations[i].bytes)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: t.inkSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
                if (i < data.locations.length - 1) ...[
                  const SizedBox(height: 8),
                  Divider(height: 1, color: t.border),
                  const SizedBox(height: 8),
                ],
              ],
            ],
            if (data.locations.isNotEmpty && data.lengths.isNotEmpty) ...[
              const SizedBox(height: 14),
              Divider(height: 1, color: t.border),
              const SizedBox(height: 14),
            ],
            if (data.lengths.isNotEmpty) ...[
              Text('时长分布', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final item in data.lengths)
                    PeachMetaChip(
                      '${item.label} · ${_formatThousands(item.count)}',
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TopPerformerCard extends StatelessWidget {
  const _TopPerformerCard({
    required this.rank,
    required this.performer,
    required this.onTap,
  });

  final int rank;
  final _RankedPerformer performer;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return SizedBox(
      width: 96,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  children: [
                    SizedBox(
                      width: 72,
                      height: 72,
                      child: PeachImage(
                        performer.avatarPath,
                        ratio: 1,
                        borderRadius: 20,
                        placeholderIcon: Icons.person_outline_rounded,
                      ),
                    ),
                    Positioned(
                      left: 0,
                      top: 0,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 40),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: rank <= 3
                                ? t.accent
                                : const Color(0xCC110E13),
                            borderRadius: const BorderRadius.only(
                              topLeft: Radius.circular(14),
                              bottomRight: Radius.circular(10),
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '$rank',
                                maxLines: 1,
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: rank <= 3
                                          ? t.onAccent
                                          : Colors.white,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  performer.name,
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: t.inkPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (performer.count > 0) ...[
                  const SizedBox(height: 2),
                  Text(
                    '${performer.count} 部',
                    maxLines: 1,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: t.inkSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TopStudiosCard extends StatelessWidget {
  const _TopStudiosCard({required this.studios, required this.onTap});

  final List<_RankedStudio> studios;
  final ValueChanged<_RankedStudio> onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final shown = studios.take(12).toList();
    final maxCount = shown.fold<int>(
      1,
      (best, item) => item.count > best ? item.count : best,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.surfaceElevated,
        borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
        border: Border.all(color: t.border),
      ),
      child: Column(
        children: [
          for (var i = 0; i < shown.length; i++) ...[
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.vertical(
                  top: i == 0
                      ? const Radius.circular(PeachTheme.radiusLg)
                      : Radius.zero,
                  bottom: i == shown.length - 1
                      ? const Radius.circular(PeachTheme.radiusLg)
                      : Radius.zero,
                ),
                onTap: () => onTap(shown[i]),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 24,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '${i + 1}',
                            maxLines: 1,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(
                                  color: i < 3 ? t.accentText : t.inkTertiary,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 34,
                        height: 34,
                        child: shown[i].logoPath != null
                            ? PeachImage(
                                shown[i].logoPath,
                                ratio: 1,
                                fit: BoxFit.contain,
                                borderRadius: 9,
                                placeholderIcon: Icons.business_outlined,
                              )
                            : DecoratedBox(
                                decoration: BoxDecoration(
                                  color: t.surfaceTonal,
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: t.border),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Center(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        shown[i].name.characters.first,
                                        maxLines: 1,
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelLarge
                                            ?.copyWith(color: t.inkSecondary),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              shown[i].name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: t.inkPrimary,
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                            const SizedBox(height: 4),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(
                                PeachTheme.radiusPill,
                              ),
                              child: LinearProgressIndicator(
                                value: (shown[i].count / maxCount).clamp(
                                  0.04,
                                  1.0,
                                ),
                                minHeight: 4,
                                backgroundColor: t.surfaceTonal,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  i < 3 ? t.accent : t.leaf,
                                ),
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${_formatThousands(shown[i].count)} 部作品',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: t.inkSecondary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: t.inkTertiary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (i < shown.length - 1)
              Divider(height: 1, indent: 14, endIndent: 14, color: t.border),
          ],
        ],
      ),
    );
  }
}

class _RealWatchStatsCard extends StatelessWidget {
  const _RealWatchStatsCard({
    required this.watch,
    required this.showDurationTile,
    required this.onOpenAsset,
  });

  final _RealWatchData watch;
  final bool showDurationTile;
  final ValueChanged<int> onOpenAsset;

  String _formatPercent(double ratio) =>
      '${(ratio.clamp(0.0, 9.99) * 100).round()}%';

  List<({String label, int count})> _groupedReplays() {
    var once = 0, twice = 0, threePlus = 0;
    for (final entry in watch.replays) {
      if (entry.plays == 1) {
        once += entry.count;
      } else if (entry.plays == 2) {
        twice += entry.count;
      } else if (entry.plays >= 3) {
        threePlus += entry.count;
      }
    }
    return [
      if (once > 0) (label: '播过 1 次', count: once),
      if (twice > 0) (label: '播过 2 次', count: twice),
      if (threePlus > 0) (label: '3 次及以上', count: threePlus),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final replayChips = _groupedReplays();
    final metrics = [
      if (showDurationTile)
        (
          icon: Icons.play_circle_outline_rounded,
          label: '真实观看时长',
          value: _formatStatsDuration(watch.totalPlaySeconds),
          sub: watch.localSeekCount > 0
              ? '本机跳转 ${_formatThousands(watch.localSeekCount)} 次'
              : null,
          highlight: true,
        )
      else
        (
          icon: Icons.check_circle_outline_rounded,
          label: '标记已看',
          value: '${_formatThousands(watch.seenCount)} 部',
          sub: watch.localSeekCount > 0
              ? '本机跳转 ${_formatThousands(watch.localSeekCount)} 次'
              : null,
          highlight: true,
        ),
      (
        icon: Icons.local_fire_department_rounded,
        label: '累计高潮',
        value: '${_formatThousands(watch.oTotal)} 次',
        sub: null,
        highlight: false,
      ),
      (
        icon: Icons.fast_forward_rounded,
        label: '快进略看',
        value: '${_formatThousands(watch.skimmedCount)} 部',
        sub: watch.activeDays30 > 0 ? '近 30 天观影 ${watch.activeDays30} 天' : null,
        highlight: false,
      ),
      (
        icon: Icons.movie_filter_outlined,
        label: '已播作品',
        value: '${_formatThousands(watch.playedCount)} 部',
        sub: showDurationTile && watch.seenCount > 0
            ? '已看 ${_formatThousands(watch.seenCount)} 部'
            : null,
        highlight: false,
      ),
    ];

    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.surfaceElevated,
        borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
        border: Border.all(color: t.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '真实观看数据',
                  style: Theme.of(
                    context,
                  ).textTheme.titleMedium?.copyWith(color: t.inkPrimary),
                ),
                PeachMetaChip(
                  watch.sourceLabel,
                  positive: watch.syncedWithPeach,
                  icon: watch.syncedWithPeach
                      ? Icons.sync_rounded
                      : Icons.insights_rounded,
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (!watch.hasAnyData)
              Text(
                '播放影片后会自动记录真实观看时长、跳转次数与实看占比，开启 Peach 同步后可与服务端双向汇总。',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: t.inkSecondary),
              )
            else ...[
              LayoutBuilder(
                builder: (context, constraints) {
                  final columns = constraints.maxWidth >= 280 ? 2 : 1;
                  const spacing = 10.0;
                  final itemWidth = columns == 2
                      ? (constraints.maxWidth - spacing) / 2
                      : constraints.maxWidth;
                  return Wrap(
                    spacing: spacing,
                    runSpacing: spacing,
                    children: [
                      for (final metric in metrics)
                        SizedBox(
                          width: itemWidth,
                          child: _MetricTile(
                            icon: metric.icon,
                            label: metric.label,
                            value: metric.value,
                            sub: metric.sub,
                            highlight: metric.highlight,
                          ),
                        ),
                    ],
                  );
                },
              ),
              if (watch.peakHourRange != null) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    PeachMetaChip(
                      '常看时段 ${watch.peakHourRange}',
                      icon: Icons.nights_stay_outlined,
                    ),
                    if (watch.activeDays30 > 0)
                      PeachMetaChip(
                        '近 30 天活跃 ${watch.activeDays30} 天',
                        icon: Icons.calendar_month_outlined,
                      ),
                  ],
                ),
              ],
              if (replayChips.isNotEmpty) ...[
                const SizedBox(height: 14),
                Divider(height: 1, color: t.border),
                const SizedBox(height: 12),
                Text('重刷分布', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final chip in replayChips)
                      PeachMetaChip(
                        '${chip.label} · ${_formatThousands(chip.count)} 部',
                      ),
                  ],
                ),
              ],
              if (watch.recent.isNotEmpty) ...[
                const SizedBox(height: 14),
                Divider(height: 1, color: t.border),
                const SizedBox(height: 12),
                Text('最近真实观看', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                for (var i = 0; i < watch.recent.length; i++) ...[
                  Builder(
                    builder: (context) {
                      final item = watch.recent[i];
                      final real = item.realRatio;
                      final details = <String>[
                        if (item.playSeconds > 0)
                          '实看 ${_formatStatsDuration(item.playSeconds)}',
                        if (real != null) '实看 ${_formatPercent(real)}',
                        if (item.maxReached > 0)
                          '最远 ${_formatPercent(item.maxReached)}',
                        if (item.seekCount > 0) '跳转 ${item.seekCount} 次',
                        if (item.oCount > 0) '高潮 ×${item.oCount}',
                      ];
                      return Material(
                        color: Colors.transparent,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(
                            PeachTheme.radiusMd,
                          ),
                          onTap: () => onOpenAsset(item.assetId),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 64,
                                  child: PeachImage(
                                    item.coverPath,
                                    ratio: 1.5,
                                    borderRadius: 8,
                                    placeholderIcon: Icons.movie_outlined,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodyMedium
                                            ?.copyWith(
                                              color: t.inkPrimary,
                                              fontWeight: FontWeight.w500,
                                            ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        details.isEmpty
                                            ? '已记录观看'
                                            : details.join(' · '),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelSmall
                                            ?.copyWith(
                                              color: t.inkSecondary,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                      ),
                                      if (item.isSkimmed) ...[
                                        const SizedBox(height: 4),
                                        const PeachMetaChip(
                                          '快进略看',
                                          icon: Icons.fast_forward_rounded,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: t.inkTertiary,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  if (i < watch.recent.length - 1)
                    Divider(height: 1, color: t.border),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}
