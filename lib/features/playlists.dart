import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/models.dart';
import '../data/repository.dart';
import '../theme/peach_theme.dart';
import 'common.dart';

class PlaylistFace {
  const PlaylistFace({
    required this.id,
    required this.name,
    required this.kind,
    required this.hasImage,
  });

  factory PlaylistFace.fromJson(Json row) => PlaylistFace(
    id: integer(row['id']) ?? 0,
    name: string(row['name']),
    kind: string(row['kind']).isEmpty ? 'performer' : string(row['kind']),
    hasImage: flag(row['has_image']),
  );

  final int id;
  final String name;
  final String kind;
  final bool hasImage;
}

class PlaylistSummary {
  const PlaylistSummary({
    required this.id,
    required this.name,
    required this.sourceKind,
    required this.itemCount,
    this.currentAssetId,
    this.previewAssetId,
    this.previewIds = const [],
    this.updatedAt = '',
    this.faces = const [],
  });

  factory PlaylistSummary.fromJson(Json row) {
    final id = integer(row['id'])!;
    final rawName = string(row['name']).trim();
    final rawPreviewIds = row['preview_ids'];
    final previewIds = rawPreviewIds is List
        ? [
            for (final value in rawPreviewIds)
              if (integer(value) case final int assetId) assetId,
          ]
        : const <int>[];
    final rawFaces = row['faces'] is List
        ? row['faces']
        : row['performers'] is List
        ? row['performers']
        : row['artists'];
    final faces = <PlaylistFace>[];
    for (final face in objects(rawFaces)) {
      if (string(face['name']).isEmpty) continue;
      try {
        faces.add(PlaylistFace.fromJson(face));
      } catch (_) {
        // Skip malformed face rows.
      }
    }
    return PlaylistSummary(
      id: id,
      name: rawName.isEmpty ? '未命名播放列表' : rawName,
      sourceKind: string(row['source_kind']),
      itemCount: integer(row['item_count']) ?? 0,
      currentAssetId: integer(row['current_asset_id']),
      previewAssetId: integer(row['preview_asset_id']),
      previewIds: previewIds,
      updatedAt: string(row['updated_at']),
      faces: faces,
    );
  }

  final int id;
  final String name;
  final String sourceKind;
  final int itemCount;
  final int? currentAssetId;
  final int? previewAssetId;
  final List<int> previewIds;
  final String updatedAt;
  final List<PlaylistFace> faces;

  bool get isMix => sourceKind == 'mix';

  int? get coverAssetId => previewIds.isNotEmpty
      ? previewIds.first
      : (previewAssetId ?? currentAssetId);

  String? get coverPath =>
      coverAssetId == null ? null : '/poster?id=$coverAssetId&c=4';
}

class PlaylistEntry {
  const PlaylistEntry({
    required this.id,
    required this.name,
    required this.code,
    required this.studio,
    required this.creator,
    required this.position,
    required this.hasThumb,
    required this.disposal,
    this.duration,
    this.width,
    this.height,
  });

  factory PlaylistEntry.fromJson(Json row, int fallbackPosition) =>
      PlaylistEntry(
        id: integer(row['id'])!,
        name: string(row['name']),
        code: string(row['code']),
        studio: string(row['studio']),
        creator: string(row['creator']),
        position: integer(row['position']) ?? fallbackPosition,
        hasThumb: flag(row['has_thumb']),
        disposal: string(row['disposal']),
        duration: row['duration'] is num
            ? row['duration'] as num
            : num.tryParse('${row['duration'] ?? ''}'),
        width: integer(row['width']),
        height: integer(row['height']),
      );

  final int id;
  final String name;
  final String code;
  final String studio;
  final String creator;
  final int position;
  final bool hasThumb;
  final String disposal;
  final num? duration;
  final int? width;
  final int? height;

  bool get vanished => disposal == 'vanished';

  String get title =>
      name.isNotEmpty ? name : (code.isNotEmpty ? code : '作品 $id');

  String? get coverPath {
    if (hasThumb) return '/poster?id=$id&c=4';
    if (code.isNotEmpty) {
      return Uri(
        path: '/cover',
        queryParameters: {'code': code, 'thumb': '2'},
      ).toString();
    }
    return null;
  }
}

class PlaylistDetailData {
  const PlaylistDetailData({
    required this.id,
    required this.name,
    required this.sourceKind,
    required this.itemCount,
    required this.items,
    this.currentAssetId,
  });

  factory PlaylistDetailData.fromJson(Json row, int fallbackId) {
    final rawItems = objects(row['items']);
    final items = <PlaylistEntry>[];
    for (var i = 0; i < rawItems.length; i++) {
      final entry = rawItems[i];
      if (integer(entry['id']) == null) continue;
      try {
        items.add(PlaylistEntry.fromJson(entry, i));
      } catch (_) {
        // Skip malformed playlist entry rows.
      }
    }
    final rawName = string(row['name']).trim();
    return PlaylistDetailData(
      id: integer(row['id']) ?? fallbackId,
      name: rawName.isEmpty ? '未命名播放列表' : rawName,
      sourceKind: string(row['source_kind']),
      itemCount: integer(row['item_count']) ?? items.length,
      currentAssetId: integer(row['current_asset_id']),
      items: items,
    );
  }

  final int id;
  final String name;
  final String sourceKind;
  final int itemCount;
  final int? currentAssetId;
  final List<PlaylistEntry> items;

  bool get isMix => sourceKind == 'mix';

  List<PlaylistEntry> get playableItems =>
      items.where((item) => !item.vanished).toList();

  PlaylistEntry? get firstPlayable =>
      playableItems.isEmpty ? null : playableItems.first;

  PlaylistEntry? get resumeEntry {
    final targetId = currentAssetId;
    if (targetId == null || targetId == firstPlayable?.id) return null;
    for (final item in playableItems) {
      if (item.id == targetId) return item;
    }
    return null;
  }

  int get totalDurationMs => items.fold(
    0,
    (sum, item) =>
        sum +
        (item.duration != null && item.duration! > 0
            ? milliseconds(item.duration)
            : 0),
  );

  String? get coverPath {
    for (final item in playableItems) {
      if (item.coverPath != null) return item.coverPath;
    }
    for (final item in items) {
      if (item.coverPath != null) return item.coverPath;
    }
    return null;
  }
}

class PlaylistsPage extends ConsumerStatefulWidget {
  const PlaylistsPage({super.key});

  @override
  ConsumerState<PlaylistsPage> createState() => _PlaylistsPageState();
}

class _PlaylistsPageState extends ConsumerState<PlaylistsPage> {
  Future<List<PlaylistSummary>> _load() async {
    final data = await ref.read(repoProvider).api.json('/api/playlists');
    final result = <PlaylistSummary>[];
    for (final row in objects(data['items'])) {
      if (integer(row['id']) == null) continue;
      try {
        result.add(PlaylistSummary.fromJson(row));
      } catch (_) {
        // Skip malformed playlist rows rather than failing the whole page.
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(title: const Text('播放列表')),
      body: LoadPane(
        load: _load,
        builder: (playlists, refresh) {
          if (playlists.isEmpty) {
            return RefreshIndicator(
              onRefresh: refresh,
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight,
                    ),
                    child: const Center(
                      child: PeachEmptyState(
                        icon: Icons.queue_music_rounded,
                        title: '暂无播放列表',
                        subtitle: '在 Peach 网页端创建或保存播放列表后，可在此浏览与播放',
                      ),
                    ),
                  ),
                ),
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: refresh,
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              itemCount: playlists.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final playlist = playlists[index];
                final faceNames = playlist.faces
                    .map((face) => face.name)
                    .join(' · ');
                return Material(
                  color: t.surfaceElevated,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                    side: BorderSide(color: t.border),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                    onTap: () => context.push('/playlist/${playlist.id}'),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 112,
                            child: Stack(
                              children: [
                                PeachImage(
                                  playlist.coverPath,
                                  ratio: 16 / 10,
                                  borderRadius: PeachTheme.radiusSm,
                                  placeholderIcon: Icons.queue_music_rounded,
                                ),
                                Positioned(
                                  right: 5,
                                  bottom: 5,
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
                                        '${playlist.itemCount}',
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelSmall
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
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  playlist.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleMedium,
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    PeachMetaChip(
                                      '${playlist.itemCount} 部作品',
                                      icon: Icons.playlist_play_rounded,
                                    ),
                                    if (playlist.isMix)
                                      const PeachMetaChip(
                                        'Mix',
                                        highlighted: true,
                                      ),
                                  ],
                                ),
                                if (faceNames.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    faceNames,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.bodySmall,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                              color: t.inkTertiary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

class PlaylistDetailPage extends ConsumerStatefulWidget {
  const PlaylistDetailPage(this.id, {super.key});
  final int id;

  @override
  ConsumerState<PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends ConsumerState<PlaylistDetailPage> {
  Future<PlaylistDetailData> _load() async {
    final data = await ref.read(repoProvider).api.json('/api/playlist', {
      'id': '${widget.id}',
    });
    return PlaylistDetailData.fromJson(data, widget.id);
  }

  Future<void> _playEntry(PlaylistEntry entry) async {
    await context.push(
      route('/play', {'id': '${entry.id}', 'title': entry.title}),
    );
    if (mounted) {
      ref.read(watchedVersionProvider.notifier).state++;
    }
  }

  Future<void> _openItem(int id) async {
    await context.push('/item/$id');
    if (mounted) {
      ref.read(watchedVersionProvider.notifier).state++;
    }
  }

  @override
  Widget build(BuildContext context) {
    final watchedIds = ref.watch(watchedIdsProvider).value ?? const <int>{};
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(title: const Text('播放列表详情')),
      body: LoadPane(
        load: _load,
        builder: (detail, refresh) {
          final firstPlayable = detail.firstPlayable;
          final resumeEntry = detail.resumeEntry;
          return RefreshIndicator(
            onRefresh: refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.surfaceElevated,
                    borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                    border: Border.all(color: t.border),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (detail.coverPath != null) ...[
                          PeachImage(
                            detail.coverPath,
                            ratio: 16 / 9,
                            borderRadius: PeachTheme.radiusMd,
                            placeholderIcon: Icons.queue_music_rounded,
                          ),
                          const SizedBox(height: 14),
                        ],
                        Text(
                          detail.name,
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            PeachMetaChip(
                              '共 ${detail.itemCount} 部作品',
                              icon: Icons.playlist_play_rounded,
                            ),
                            if (detail.totalDurationMs > 0)
                              PeachMetaChip(
                                spokenPlaybackTime(detail.totalDurationMs),
                                icon: Icons.schedule_rounded,
                              ),
                            if (detail.isMix)
                              const PeachMetaChip('Mix', highlighted: true),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            FilledButton.icon(
                              onPressed: firstPlayable == null
                                  ? null
                                  : () => _playEntry(firstPlayable),
                              icon: const Icon(
                                Icons.play_arrow_rounded,
                                size: 22,
                              ),
                              label: const Text('从头播放'),
                            ),
                            if (resumeEntry != null)
                              OutlinedButton.icon(
                                onPressed: () => _playEntry(resumeEntry),
                                icon: const Icon(
                                  Icons.play_circle_outline_rounded,
                                  size: 20,
                                ),
                                label: const Text('继续播放'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                PeachSectionHeader(
                  title: '作品列表',
                  trailing: Text(
                    '${detail.items.length} 条',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: 10),
                if (detail.items.isEmpty)
                  const PeachEmptyState(
                    icon: Icons.playlist_play_rounded,
                    title: '此播放列表暂无作品',
                    subtitle: '在 Peach 网页端向该列表添加作品后下拉刷新',
                  )
                else
                  for (var index = 0; index < detail.items.length; index++) ...[
                    if (index > 0) const SizedBox(height: 10),
                    _PlaylistEntryTile(
                      index: index + 1,
                      entry: detail.items[index],
                      watched: watchedIds.contains(detail.items[index].id),
                      onOpen: () => _openItem(detail.items[index].id),
                      onPlay: detail.items[index].vanished
                          ? null
                          : () => _playEntry(detail.items[index]),
                    ),
                  ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PlaylistEntryTile extends StatelessWidget {
  const _PlaylistEntryTile({
    required this.index,
    required this.entry,
    required this.watched,
    required this.onOpen,
    required this.onPlay,
  });

  final int index;
  final PlaylistEntry entry;
  final bool watched;
  final VoidCallback onOpen;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Material(
      color: t.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
        side: BorderSide(color: t.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 96,
                child: Stack(
                  children: [
                    PeachImage(
                      entry.coverPath,
                      ratio: 16 / 10,
                      borderRadius: PeachTheme.radiusSm,
                    ),
                    Positioned(
                      left: 5,
                      top: 5,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xCC110E13),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          child: Text(
                            '$index',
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
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        color: entry.vanished ? t.inkTertiary : t.inkPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (entry.vanished) const PeachMetaChip('文件已消失'),
                        if (watched)
                          const PeachMetaChip(
                            '已看',
                            positive: true,
                            icon: Icons.check_circle_rounded,
                          ),
                        if (entry.code.isNotEmpty)
                          PeachMetaChip(entry.code, highlighted: true),
                        if (entry.duration != null && entry.duration! > 0)
                          PeachMetaChip(
                            playbackTime(milliseconds(entry.duration)),
                            icon: Icons.schedule_rounded,
                          ),
                        if (entry.studio.isNotEmpty)
                          PeachMetaChip(entry.studio),
                      ],
                    ),
                  ],
                ),
              ),
              if (onPlay != null)
                IconButton(
                  tooltip: '播放',
                  onPressed: onPlay,
                  icon: Icon(
                    Icons.play_circle_fill_rounded,
                    color: t.accent,
                    size: 28,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
