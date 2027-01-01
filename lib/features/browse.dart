import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/models.dart';
import '../data/repository.dart';
import '../theme/peach_theme.dart';
import 'common.dart';

enum WatchFilter {
  all('', '全部'),
  unwatched('unwatched', '仅未看'),
  watched('watched', '仅已看');

  const WatchFilter(this.key, this.label);
  final String key;
  final String label;

  static WatchFilter fromKey(String value) => switch (value) {
    'unwatched' => WatchFilter.unwatched,
    'watched' => WatchFilter.watched,
    _ => WatchFilter.all,
  };
}

List<Asset> buildRandomDeck(
  List<Asset> candidates,
  Set<int> watchedIds, {
  WatchFilter filter = WatchFilter.all,
  Set<int> excludeIds = const {},
  bool onlyFresh = false,
  int? avoidFirstId,
  Random? random,
}) {
  if (candidates.isEmpty) return const [];
  final rng = random ?? Random();
  final unique = <Asset>[];
  final seen = <int>{};
  for (final item in candidates) {
    if (seen.add(item.id)) unique.add(item);
  }
  List<Asset> shuffled(List<Asset> source) {
    final copy = List<Asset>.of(source);
    copy.shuffle(rng);
    return copy;
  }

  final ordered = switch (filter) {
    WatchFilter.unwatched => shuffled(
      unique.where((item) => !watchedIds.contains(item.id)).toList(),
    ),
    WatchFilter.watched => shuffled(
      unique.where((item) => watchedIds.contains(item.id)).toList(),
    ),
    WatchFilter.all => [
      ...shuffled(
        unique.where((item) => !watchedIds.contains(item.id)).toList(),
      ),
      ...shuffled(
        unique.where((item) => watchedIds.contains(item.id)).toList(),
      ),
    ],
  };
  if (ordered.isEmpty) return const [];
  if (excludeIds.isNotEmpty) {
    final fresh = ordered
        .where((item) => !excludeIds.contains(item.id))
        .toList();
    if (fresh.isNotEmpty) {
      if (onlyFresh) return fresh;
      final older = ordered
          .where((item) => excludeIds.contains(item.id))
          .toList();
      return [...fresh, ...older];
    }
  }
  if (avoidFirstId != null &&
      ordered.length > 1 &&
      ordered.first.id == avoidFirstId) {
    final first = ordered.removeAt(0);
    ordered.add(first);
  }
  return ordered;
}

Asset? pickRandomCandidate(
  List<Asset> candidates,
  Set<int> watchedIds, {
  WatchFilter filter = WatchFilter.all,
  Set<int> excludeIds = const {},
  Random? random,
}) {
  final deck = buildRandomDeck(
    candidates,
    watchedIds,
    filter: filter,
    excludeIds: excludeIds,
    random: random,
  );
  return deck.isEmpty ? null : deck.first;
}

List<Asset> _parseAssets(Object? raw) {
  final list = <Asset>[];
  for (final row in objects(raw)) {
    if (row['id'] is! int) continue;
    try {
      list.add(Asset.fromJson(row));
    } catch (_) {
      // Skip malformed rows defensively.
    }
  }
  return list;
}

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});
  @override
  ConsumerState<HomePage> createState() => _HomeState();
}

class _HomeState extends ConsumerState<HomePage> {
  int revision = 0;
  int recentRevision = 0;
  int syncedProgress = -1;
  bool _pickingRandom = false;
  final Set<int> _seenRandomIds = {};
  int? _lastRandomId;

  void _syncProgressIfChanged() {
    final current = ref.read(repoProvider).progressVersion;
    if (syncedProgress != current) {
      setState(() {
        syncedProgress = current;
        recentRevision++;
      });
      ref.read(watchedVersionProvider.notifier).state++;
    }
  }

  Future<void> _pushAndSync(String location) async {
    await context.push(location);
    if (mounted) _syncProgressIfChanged();
  }

  Future<void> _pickRandom() async {
    if (_pickingRandom) return;
    setState(() => _pickingRandom = true);
    final repo = ref.read(repoProvider);
    List<Asset> candidates = const [];
    Object? failure;
    try {
      final data = await repo.api.json('/api/items', {
        'sort': 'rand',
        'limit': '60',
        'count': '0',
      });
      candidates = _parseAssets(data['items']);
    } catch (err) {
      failure = err;
      try {
        final fallback = await repo.catalog({'sort': 'new'}, 0);
        if (fallback.items.isNotEmpty) {
          candidates = fallback.items;
          failure = null;
        }
      } catch (_) {}
    }
    Set<int> watched = const {};
    try {
      watched = ref.read(watchedIdsProvider).value ?? await repo.watchedIds();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _pickingRandom = false);
    final fullPool = buildRandomDeck(candidates, watched);
    if (fullPool.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(failure != null ? errorText(failure) : '媒体库暂无可推荐的作品'),
        ),
      );
      return;
    }
    if (fullPool.every((item) => _seenRandomIds.contains(item.id))) {
      _seenRandomIds.clear();
    }
    final deck = buildRandomDeck(
      fullPool,
      watched,
      excludeIds: _seenRandomIds,
      onlyFresh: true,
      avoidFirstId: _lastRandomId,
    );
    final choice = await _showRandomRecommendationSheet(
      context,
      deck: deck,
      allCandidates: fullPool,
      watchedIds: watched,
      scopeLabel: '全片库 · 优先未看',
      onSeen: (id) {
        _seenRandomIds.add(id);
        _lastRandomId = id;
      },
      onCycleReset: () => _seenRandomIds.clear(),
    );
    if (!mounted || choice == null) return;
    if (choice.play) {
      final asset = choice.asset;
      await _pushAndSync(
        route('/play', {
          'id': '${asset.followItemId ?? asset.id}',
          'title': asset.title,
          if (asset.followItemId != null) ...{
            'follow': '1',
            'asset': '${asset.id}',
          },
        }),
      );
    } else {
      await _pushAndSync('/item/${choice.asset.id}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(repoProvider);
    final watchedIds = ref.watch(watchedIdsProvider).value ?? const <int>{};
    ref.listen<int>(activeTabProvider, (_, next) {
      if (next == 0) _syncProgressIfChanged();
    });
    ref.listen<int>(watchedVersionProvider, (_, _) {
      if (mounted) {
        setState(() {
          syncedProgress = repo.progressVersion;
          recentRevision++;
        });
      }
    });
    if (syncedProgress < 0) syncedProgress = repo.progressVersion;
    final t = context.peach;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const PeachBrandMark(size: 28, elevated: false),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                'PeachCine',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '搜索',
            onPressed: () => _pushAndSync('/catalog?search=1'),
            icon: const Icon(Icons.search_rounded),
          ),
          IconButton(
            tooltip: '设置',
            onPressed: () => context.push('/settings'),
            icon: const Icon(Icons.tune_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await repo.syncQuietly().timeout(
            const Duration(seconds: 8),
            onTimeout: () => false,
          );
          if (!mounted) return;
          _seenRandomIds.clear();
          setState(() {
            revision++;
            recentRevision++;
            syncedProgress = repo.progressVersion;
          });
        },
        child: ListView(
          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
          children: [
            LoadPane(
              key: ValueKey((revision, 'summary')),
              loading: _ServerBannerSkeleton(),
              load: () => repo.api.json('/api/items', {'summary_only': '1'}),
              builder: (stats, refresh) => Material(
                color: t.surfaceElevated,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                  side: BorderSide(color: t.border),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                  onTap: () {
                    ref.read(activeTabProvider.notifier).state = 1;
                    context.go('/library');
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                    child: Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: t.leafSoft,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            Icons.dns_rounded,
                            size: 20,
                            color: t.leaf,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${stats['work_total'] ?? 0} 部作品 · ${stats['total'] ?? 0} 个馆藏',
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                              ),
                              const SizedBox(height: 3),
                              Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: t.leaf,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      '已直连 · ${repo.api.server.display}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodySmall,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '检查连接',
                          onPressed: refresh,
                          icon: Icon(
                            Icons.refresh_rounded,
                            color: t.inkSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final laterTile = _ShortcutTile(
                  icon: Icons.bookmark_outline_rounded,
                  label: '稍后再看',
                  onTap: () => _pushAndSync('/saved/later'),
                );
                final wantTile = _ShortcutTile(
                  icon: Icons.favorite_outline_rounded,
                  label: '想要',
                  onTap: () => _pushAndSync('/saved/want'),
                );
                final playlistTile = _ShortcutTile(
                  icon: Icons.queue_music_rounded,
                  label: '播放列表',
                  onTap: () => _pushAndSync('/playlists'),
                );
                final statsTile = _ShortcutTile(
                  icon: Icons.bar_chart_rounded,
                  label: '统计榜单',
                  onTap: () => _pushAndSync('/stats'),
                );
                if (constraints.maxWidth >= 640) {
                  return IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: laterTile),
                        const SizedBox(width: 10),
                        Expanded(child: wantTile),
                        const SizedBox(width: 10),
                        Expanded(child: playlistTile),
                        const SizedBox(width: 10),
                        Expanded(child: statsTile),
                      ],
                    ),
                  );
                }
                return Column(
                  children: [
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: laterTile),
                          const SizedBox(width: 10),
                          Expanded(child: wantTile),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: playlistTile),
                          const SizedBox(width: 10),
                          Expanded(child: statsTile),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 10),
            _RandomBannerTile(busy: _pickingRandom, onTap: _pickRandom),
            const SizedBox(height: 24),
            PeachSectionHeader(
              title: '继续观看',
              trailing: TextButton.icon(
                onPressed: () => _pushAndSync('/history'),
                icon: const Icon(Icons.history_rounded),
                label: const Text('播放历史'),
              ),
            ),
            const SizedBox(height: 10),
            LoadPane(
              key: ValueKey((revision, recentRevision, 'recent')),
              load: () async {
                await repo.progressSaved;
                final local = await repo.db
                    .customSelect(
                      'SELECT p.asset_id, p.position_ms, p.duration_ms, p.updated_at, COALESCE(l.title,t.title) AS title, COALESCE(l.raw_json,d.raw_json) AS raw_json FROM playback_progress p LEFT JOIN play_titles t ON t.asset_id=p.asset_id LEFT JOIN library_cache l ON l.asset_id=p.asset_id LEFT JOIN item_detail_cache d ON d.asset_id=p.asset_id WHERE p.finished=0 AND p.position_ms>0 ORDER BY p.updated_at DESC LIMIT 8',
                    )
                    .get();
                final finishedIds = await repo.watchedIds();
                List<Json> remote = [];
                try {
                  remote = objects(
                    (await repo.api.json('/api/player/recent'))['items'],
                  );
                } on PeachFailure {
                  if (local.isEmpty) rethrow;
                }
                final remoteById = <int, Json>{
                  for (final row in remote)
                    if (row['kind'] == 'item' && row['id'] is int)
                      row['id'] as int: row,
                };
                final ids = {
                  ...local.map((row) => row.read<int>('asset_id')),
                  ...finishedIds,
                };
                return [
                  for (final row in local)
                    () {
                      final id = row.read<int>('asset_id');
                      final localPos = row.read<int>('position_ms');
                      final localUpdated = row.read<int>('updated_at');
                      final remoteRow = remoteById[id];
                      final remotePos = remoteRow == null
                          ? 0
                          : remotePositionMs(remoteRow['position']);
                      final remoteUpdated = remoteRow == null
                          ? 0
                          : remotePositionUpdatedAt(remoteRow['position']);
                      final pos = remotePos > 0 && remoteUpdated > localUpdated
                          ? remotePos
                          : localPos;
                      return (
                        id,
                        row.readNullable<String>('title') ?? '馆藏作品',
                        pos,
                        row.read<int>('duration_ms'),
                        row.readNullable<String>('raw_json') == null
                            ? null
                            : Asset.fromJson(
                                object(
                                  jsonDecode(row.read<String>('raw_json')),
                                ),
                              ).cover(2),
                      );
                    }(),
                  for (final row in remote)
                    if (row['kind'] == 'item' &&
                        row['id'] is int &&
                        !ids.contains(row['id']))
                      (
                        row['id'] as int,
                        Asset.fromJson(row).title,
                        remotePositionMs(row['position']),
                        milliseconds(row['duration']),
                        Asset.fromJson(row).cover(2),
                      ),
                ];
              },
              builder: (rows, refresh) {
                if (rows.isEmpty) {
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      color: t.surfaceElevated,
                      borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
                      border: Border.all(color: t.border),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 18,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.history_rounded,
                            size: 20,
                            color: t.inkTertiary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '暂无未看完的播放记录',
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(color: t.inkSecondary),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                return SizedBox(
                  height: 206,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,
                    itemCount: rows.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (context, index) {
                      final (id, title, position, duration, cover) =
                          rows[index];
                      final progress = duration > 0
                          ? (position / duration).clamp(0.0, 1.0)
                          : 0.0;
                      return SizedBox(
                        width: 224,
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(
                              PeachTheme.radiusMd,
                            ),
                            onTap: () async {
                              await context.push(
                                route('/play', {
                                  'id': '$id',
                                  'title': title,
                                  'position': '$position',
                                }),
                              );
                              if (context.mounted) {
                                syncedProgress = repo.progressVersion;
                                await refresh();
                              }
                            },
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Stack(
                                  children: [
                                    PeachImage(
                                      cover,
                                      ratio: 16 / 10,
                                      borderRadius: PeachTheme.radiusMd,
                                    ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 0,
                                      height: 48,
                                      child: IgnorePointer(
                                        child: ClipRRect(
                                          borderRadius:
                                              const BorderRadius.vertical(
                                                bottom: Radius.circular(
                                                  PeachTheme.radiusMd,
                                                ),
                                              ),
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              gradient: LinearGradient(
                                                begin: Alignment.topCenter,
                                                end: Alignment.bottomCenter,
                                                colors: [
                                                  Colors.transparent,
                                                  Colors.black.withValues(
                                                    alpha: 0.78,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 8,
                                      bottom: 11,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: const Color(0xCC110E13),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 3,
                                          ),
                                          child: Text(
                                            duration > 0
                                                ? '${playbackTime(position)} / ${playbackTime(duration)}'
                                                : playbackTime(position),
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
                                    Positioned(
                                      right: 8,
                                      bottom: 10,
                                      child: Container(
                                        width: 32,
                                        height: 32,
                                        decoration: BoxDecoration(
                                          color: t.accent,
                                          shape: BoxShape.circle,
                                        ),
                                        child: Icon(
                                          Icons.play_arrow_rounded,
                                          size: 20,
                                          color: t.onAccent,
                                        ),
                                      ),
                                    ),
                                    if (duration > 0)
                                      Positioned(
                                        left: 1,
                                        right: 1,
                                        bottom: 1,
                                        child: ClipRRect(
                                          borderRadius:
                                              const BorderRadius.vertical(
                                                bottom: Radius.circular(
                                                  PeachTheme.radiusMd,
                                                ),
                                              ),
                                          child: LinearProgressIndicator(
                                            minHeight: 3.5,
                                            value: progress,
                                            backgroundColor: Colors.white
                                                .withValues(alpha: 0.24),
                                            valueColor:
                                                AlwaysStoppedAnimation<Color>(
                                                  t.accent,
                                                ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(
                                        fontWeight: FontWeight.w500,
                                        height: 1.32,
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
            const SizedBox(height: 22),
            PeachSectionHeader(
              title: '最近入库',
              trailing: TextButton(
                onPressed: () {
                  ref.read(activeTabProvider.notifier).state = 1;
                  context.go('/library');
                },
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('查看全部'),
                    SizedBox(width: 2),
                    Icon(Icons.chevron_right_rounded, size: 18),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            LoadPane(
              key: ValueKey((revision, 'new')),
              load: () => repo.catalog({'sort': 'new'}, 0),
              builder: (page, _) {
                final recentItems = page.items.take(6).toList();
                if (recentItems.isEmpty) {
                  return const PeachEmptyState(
                    icon: Icons.video_library_outlined,
                    title: '媒体库暂无馆藏',
                    subtitle: '在 Peach 服务端完成扫描后下拉刷新',
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (page.cached) const OfflineBanner(),
                    LayoutBuilder(
                      builder: (context, constraints) => GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        gridDelegate: responsiveGrid(
                          context,
                          constraints.maxWidth,
                        ),
                        itemCount: recentItems.length,
                        itemBuilder: (_, index) {
                          final item = recentItems[index];
                          return AssetCard(
                            item,
                            watched: watchedIds.contains(item.id),
                            onTap: () => _pushAndSync('/item/${item.id}'),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ServerBannerSkeleton extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.surfaceElevated,
        borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
        border: Border.all(color: t.border),
      ),
      child: const SizedBox(
        height: 70,
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
    );
  }
}

class _ShortcutTile extends StatelessWidget {
  const _ShortcutTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final scaledFont = MediaQuery.textScalerOf(
      context,
    ).scale(Theme.of(context).textTheme.bodyMedium?.fontSize ?? 14);
    final compact = scaledFont >= 20 || MediaQuery.sizeOf(context).width < 360;
    return Material(
      color: t.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
        side: BorderSide(color: t.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 12 : 14,
            vertical: 12,
          ),
          child: Row(
            children: [
              Icon(icon, size: 19, color: t.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                    height: 1.25,
                  ),
                ),
              ),
              if (!compact) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: t.inkTertiary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _RandomBannerTile extends StatelessWidget {
  const _RandomBannerTile({required this.busy, required this.onTap});

  final bool busy;
  final VoidCallback onTap;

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
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: t.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: busy
                    ? Center(
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: t.accent,
                          ),
                        ),
                      )
                    : Icon(
                        Icons.auto_awesome_rounded,
                        size: 19,
                        color: t.accent,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '随便看',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '不知道看什么？随机推荐一部',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: t.inkSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, size: 19, color: t.inkTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

typedef _RandomSheetChoice = ({Asset asset, bool play});

Future<_RandomSheetChoice?> _showRandomRecommendationSheet(
  BuildContext context, {
  required List<Asset> deck,
  required List<Asset> allCandidates,
  required Set<int> watchedIds,
  required String scopeLabel,
  required ValueChanged<int> onSeen,
  required VoidCallback onCycleReset,
}) {
  return showModalBottomSheet<_RandomSheetChoice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _RandomRecommendationSheet(
      initialDeck: deck,
      allCandidates: allCandidates,
      watchedIds: watchedIds,
      scopeLabel: scopeLabel,
      onSeen: onSeen,
      onCycleReset: onCycleReset,
    ),
  );
}

class _RandomRecommendationSheet extends StatefulWidget {
  const _RandomRecommendationSheet({
    required this.initialDeck,
    required this.allCandidates,
    required this.watchedIds,
    required this.scopeLabel,
    required this.onSeen,
    required this.onCycleReset,
  });

  final List<Asset> initialDeck;
  final List<Asset> allCandidates;
  final Set<int> watchedIds;
  final String scopeLabel;
  final ValueChanged<int> onSeen;
  final VoidCallback onCycleReset;

  @override
  State<_RandomRecommendationSheet> createState() =>
      _RandomRecommendationSheetState();
}

class _RandomRecommendationSheetState
    extends State<_RandomRecommendationSheet> {
  late List<Asset> _deck = List<Asset>.of(widget.initialDeck);
  int _index = 0;
  bool _reshuffled = false;

  @override
  void initState() {
    super.initState();
    widget.onSeen(_deck.first.id);
  }

  void _next() {
    if (widget.allCandidates.length <= 1) return;
    final currentId = _deck[_index].id;
    if (_index + 1 < _deck.length) {
      setState(() {
        _index++;
        _reshuffled = false;
      });
      widget.onSeen(_deck[_index].id);
      return;
    }
    final nextDeck = List<Asset>.of(widget.allCandidates)..shuffle();
    if (nextDeck.length > 1 && nextDeck.first.id == currentId) {
      final moved = nextDeck.removeAt(0);
      nextDeck.add(moved);
    }
    widget.onCycleReset();
    setState(() {
      _deck = nextDeck;
      _index = 0;
      _reshuffled = true;
    });
    widget.onSeen(_deck.first.id);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final current = _deck[_index];
    final watched = widget.watchedIds.contains(current.id);
    final canShuffle = widget.allCandidates.length > 1;
    final scaledBody = MediaQuery.textScalerOf(context).scale(14);
    final stackActions =
        scaledBody >= 21 || MediaQuery.sizeOf(context).width < 340;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_awesome_rounded, size: 20, color: t.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '随便看',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        '${widget.scopeLabel} · 第 ${_index + 1} / ${_deck.length} 部',
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall?.copyWith(color: t.inkSecondary),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '关闭推荐',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Stack(
              children: [
                PeachImage(
                  current.cover(0),
                  key: ValueKey(current.id),
                  ratio: 1.5,
                  borderRadius: PeachTheme.radiusLg,
                ),
                if (watched)
                  Positioned(
                    left: 8,
                    top: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xCC110E13),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: t.leaf.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.check_circle_rounded,
                              size: 12,
                              color: t.leaf,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '已看',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (current.duration != null && current.duration! > 0)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xCC110E13),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        child: Text(
                          playbackTime(milliseconds(current.duration)),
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
            const SizedBox(height: 14),
            Text(
              current.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
            if (current.code?.isNotEmpty == true ||
                current.releaseDate?.isNotEmpty == true ||
                current.studio?.isNotEmpty == true) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (current.code?.isNotEmpty == true)
                    PeachMetaChip(current.code!, highlighted: true),
                  if (current.releaseDate?.isNotEmpty == true)
                    PeachMetaChip(current.releaseDate!),
                  if (current.studio?.isNotEmpty == true)
                    PeachMetaChip(current.studio!),
                ],
              ),
            ],
            if (!canShuffle) ...[
              const SizedBox(height: 10),
              Text(
                '当前筛选范围仅 1 部候选作品',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: t.inkSecondary),
              ),
            ] else if (_reshuffled) ...[
              const SizedBox(height: 10),
              Text(
                '已轮完本轮候选，已为你重新洗牌',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: t.accentText),
              ),
            ],
            const SizedBox(height: 16),
            if (stackActions)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.icon(
                    onPressed: () => Navigator.of(
                      context,
                    ).pop((asset: current, play: false)),
                    icon: const Icon(Icons.open_in_new_rounded, size: 19),
                    label: const Text('查看详情'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: canShuffle ? _next : null,
                    icon: const Icon(Icons.refresh_rounded, size: 19),
                    label: const Text('换一部'),
                  ),
                  if (current.medium == 'video') ...[
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      onPressed: () => Navigator.of(
                        context,
                      ).pop((asset: current, play: true)),
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      label: const Text('立即播放'),
                    ),
                  ],
                ],
              )
            else ...[
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: canShuffle ? _next : null,
                      icon: const Icon(Icons.refresh_rounded, size: 19),
                      label: const Text('换一部'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => Navigator.of(
                        context,
                      ).pop((asset: current, play: false)),
                      icon: const Icon(Icons.open_in_new_rounded, size: 19),
                      label: const Text('查看详情'),
                    ),
                  ),
                ],
              ),
              if (current.medium == 'video') ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    onPressed: () =>
                        Navigator.of(context).pop((asset: current, play: true)),
                    icon: const Icon(Icons.play_arrow_rounded, size: 20),
                    label: const Text('立即播放'),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class CatalogPageView extends ConsumerStatefulWidget {
  const CatalogPageView({
    this.scope,
    this.scopeKind,
    this.initialTag,
    this.search = false,
    super.key,
  });
  final String? scope, scopeKind, initialTag;
  final bool search;
  @override
  ConsumerState<CatalogPageView> createState() => _CatalogPageState();
}

class _CatalogPageState extends ConsumerState<CatalogPageView> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  String keyword = '', sort = 'new', library = '', watchFilter = '';
  bool _pickingRandom = false;
  int _randomRequestId = 0;
  final Set<int> _seenRandomIds = {};
  int? _lastRandomId;
  late String tag = widget.initialTag ?? '';

  (String, String, String, String, String?, String?) get _filterSnapshot =>
      (keyword, library, tag, watchFilter, widget.scope, widget.scopeKind);

  void _invalidateRandomPick() {
    _randomRequestId++;
    _pickingRandom = false;
    _seenRandomIds.clear();
    _lastRandomId = null;
  }

  late Future<Json> libraries = ref
      .read(repoProvider)
      .api
      .json('/api/libraries');
  late Future<Json> tags = _facets();
  List<String> searchOptions = [];
  int searchVersion = 0;

  Future<Json> _facets() {
    final future = ref.read(repoProvider).api.json('/api/facets', {
      if (keyword.isNotEmpty) 'q': keyword,
      if (library.isNotEmpty) 'library': library,
      if (widget.scope != null) 'scope_name': widget.scope!,
      if (widget.scopeKind != null) 'scope_kind': widget.scopeKind!,
    });
    future.ignore();
    return future;
  }

  Future<void> _suggest(String input) async {
    final version = ++searchVersion;
    final query = input.trim();
    final composing = _query.value.composing;
    if (query.length < 2 || composing.isValid && !composing.isCollapsed) {
      setState(() => searchOptions = []);
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted || version != searchVersion) return;
    try {
      final data = await ref.read(repoProvider).api.json('/api/suggest', {
        'q': query,
      });
      final choices = {
        for (final group in objects(data['groups']))
          for (final item in objects(group['items']))
            if (string(item['value']).isNotEmpty) string(item['value']),
      };
      if (mounted && version == searchVersion) {
        setState(() => searchOptions = choices.take(8).toList());
      }
    } on PeachFailure {
      if (mounted && version == searchVersion) {
        setState(() => searchOptions = []);
      }
    }
  }

  int generation = 0, offset = 0;
  bool more = true, busy = false, cached = false;
  Object? error;
  final items = <Asset>[];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_loadNearEnd);
    _load();
  }

  void _loadNearEnd() {
    if (_scroll.position.extentAfter < 320 && more && !busy && error == null) {
      _load();
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool reset = false}) async {
    if (busy && !reset) return;
    if (reset) {
      generation++;
      items.clear();
      offset = 0;
      cached = false;
      more = true;
    }
    final version = generation;
    setState(() {
      busy = true;
      error = null;
    });
    if (reset && _scroll.hasClients && _scroll.offset > 0) _scroll.jumpTo(0);
    try {
      final next = await ref.read(repoProvider).catalog({
        'sort': sort,
        if (keyword.isNotEmpty) 'q': keyword,
        if (library.isNotEmpty) 'library': library,
        if (tag.isNotEmpty) 'tag': tag,
        if (widget.scope != null) 'scope_name': widget.scope!,
        if (widget.scopeKind != null) 'scope_kind': widget.scopeKind!,
      }, offset);
      if (!mounted || version != generation) return;
      setState(() {
        final existing = items.map((item) => item.id).toSet();
        items.addAll(next.items.where((item) => existing.add(item.id)));
        offset += next.items.length;
        more = next.more && next.items.isNotEmpty;
        cached = cached || next.cached;
      });
    } catch (failure) {
      if (mounted && version == generation) setState(() => error = failure);
    } finally {
      if (mounted && version == generation) setState(() => busy = false);
    }
  }

  Future<void> _searchHistory() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final db = ref.read(repoProvider).db;
    final chosen = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: LoadPane(
          load: () => db
              .customSelect(
                'SELECT keyword FROM search_history ORDER BY searched_at DESC,rowid DESC LIMIT 50',
              )
              .get(),
          builder: (rows, refresh) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: const Text('最近搜索'),
                trailing: rows.isEmpty
                    ? null
                    : TextButton(
                        onPressed: () async {
                          final ok = await showDialog<bool>(
                            context: sheet,
                            builder: (dialog) => AlertDialog(
                              title: const Text('清空本机搜索历史？'),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dialog),
                                  child: const Text('取消'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(dialog, true),
                                  child: const Text('清空'),
                                ),
                              ],
                            ),
                          );
                          if (ok == true) {
                            await db.customStatement(
                              'DELETE FROM search_history',
                            );
                            await refresh();
                          }
                        },
                        child: const Text('清空'),
                      ),
              ),
              if (rows.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(28),
                  child: Text('暂无搜索记录'),
                ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: rows.length,
                  itemBuilder: (_, index) {
                    final word = rows[index].read<String>('keyword');
                    return ListTile(
                      leading: const Icon(Icons.history),
                      title: Text(
                        word,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.pop(sheet, word),
                      trailing: IconButton(
                        tooltip: '移除记录',
                        icon: const Icon(Icons.close),
                        onPressed: () async {
                          await db.customStatement(
                            'DELETE FROM search_history WHERE keyword=?',
                            [word],
                          );
                          await refresh();
                        },
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (chosen != null && mounted) {
      _query.text = chosen;
      await _search(chosen);
    }
  }

  Future<void> _search(String value) async {
    FocusManager.instance.primaryFocus?.unfocus();
    keyword = value.trim();
    searchVersion++;
    _invalidateRandomPick();
    setState(() {
      searchOptions = [];
      tags = _facets();
    });
    if (keyword.isNotEmpty) {
      final repo = ref.read(repoProvider);
      unawaited(repo.db.rememberSearch(keyword).catchError((Object _) {}));
    }
    if (mounted) await _load(reset: true);
  }

  Future<void> _refreshCatalog() async {
    final repo = ref.read(repoProvider);
    repo.clearMissingImages();
    ref.read(imageEpochProvider.notifier).state++;
    _invalidateRandomPick();
    setState(() {
      libraries = repo.api.json('/api/libraries');
      tags = _facets();
    });
    await Future.wait([
      repo.syncQuietly().timeout(
        const Duration(seconds: 8),
        onTimeout: () => false,
      ),
      _load(reset: true),
    ]);
  }

  Widget _filter(
    String title,
    String value,
    Map<String, String> options,
    ValueChanged<String> onSelect,
  ) => PopupMenuButton<String>(
    tooltip: title,
    initialValue: value,
    onSelected: onSelect,
    itemBuilder: (_) => [
      for (final entry in options.entries)
        CheckedPopupMenuItem(
          value: entry.key,
          checked: value == entry.key,
          child: Text(entry.value),
        ),
    ],
    child: PeachFilterPill(
      label: '$title · ${options[value] ?? '全部'}',
      active: value.isNotEmpty && value != 'new',
    ),
  );

  Future<void> _pickTag() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _TagPicker(
        initialFuture: tags,
        selected: tag,
        onRetry: () {
          final next = _facets();
          if (mounted) {
            setState(() {
              tags = next;
            });
          }
          return next;
        },
      ),
    );
    if (chosen != null && mounted && chosen != tag) {
      tag = chosen;
      _invalidateRandomPick();
      _load(reset: true);
    }
  }

  void _clearFilters() {
    _query.clear();
    sort = 'new';
    library = '';
    tag = '';
    watchFilter = '';
    _invalidateRandomPick();
    _search('');
  }

  Future<void> _pickRandom() async {
    if (_pickingRandom) return;
    final requestId = ++_randomRequestId;
    final snapshot = _filterSnapshot;
    final filter = WatchFilter.fromKey(watchFilter);
    setState(() => _pickingRandom = true);
    final repo = ref.read(repoProvider);
    List<Asset> candidates = const [];
    bool sampleHasMore = false;
    Object? failure;
    try {
      final data = await repo.api.json('/api/items', {
        'sort': 'rand',
        'limit': '60',
        'count': '0',
        if (keyword.isNotEmpty) 'q': keyword,
        if (library.isNotEmpty) 'library': library,
        if (tag.isNotEmpty) 'tag': tag,
        if (widget.scope != null) 'scope_name': widget.scope!,
        if (widget.scopeKind != null) 'scope_kind': widget.scopeKind!,
      });
      candidates = _parseAssets(data['items']);
      sampleHasMore = flag(data['has_more']);
    } catch (err) {
      failure = err;
    }
    if (!mounted ||
        requestId != _randomRequestId ||
        _filterSnapshot != snapshot) {
      return;
    }
    if (candidates.isEmpty && items.isNotEmpty) {
      candidates = List<Asset>.of(items);
      failure = null;
    }
    Set<int> watched = const {};
    try {
      watched = ref.read(watchedIdsProvider).value ?? await repo.watchedIds();
    } catch (_) {}
    if (!mounted ||
        requestId != _randomRequestId ||
        _filterSnapshot != snapshot) {
      return;
    }
    setState(() => _pickingRandom = false);
    final merged = <Asset>[...candidates, ...items];
    final fullPool = buildRandomDeck(merged, watched, filter: filter);
    if (fullPool.isNotEmpty) {
      if (fullPool.every((item) => _seenRandomIds.contains(item.id))) {
        _seenRandomIds.clear();
      }
      final deck = buildRandomDeck(
        fullPool,
        watched,
        filter: filter,
        excludeIds: _seenRandomIds,
        onlyFresh: true,
        avoidFirstId: _lastRandomId,
      );
      final scopeLabel = switch (filter) {
        WatchFilter.unwatched => '当前筛选 · 仅未看',
        WatchFilter.watched => '当前筛选 · 仅已看',
        WatchFilter.all => '当前筛选 · 优先未看',
      };
      final choice = await _showRandomRecommendationSheet(
        context,
        deck: deck,
        allCandidates: fullPool,
        watchedIds: watched,
        scopeLabel: scopeLabel,
        onSeen: (id) {
          _seenRandomIds.add(id);
          _lastRandomId = id;
        },
        onCycleReset: () => _seenRandomIds.clear(),
      );
      if (!mounted || choice == null) return;
      if (choice.play) {
        final asset = choice.asset;
        await context.push(
          route('/play', {
            'id': '${asset.followItemId ?? asset.id}',
            'title': asset.title,
            if (asset.followItemId != null) ...{
              'follow': '1',
              'asset': '${asset.id}',
            },
          }),
        );
      } else {
        await context.push('/item/${choice.asset.id}');
      }
      return;
    }
    final bool hasMorePages = more || sampleHasMore;
    final emptyMessage =
        (filter == WatchFilter.unwatched || filter == WatchFilter.watched) &&
            hasMorePages
        ? '当前抽样未命中，可继续加载或再试一次'
        : switch (filter) {
            WatchFilter.unwatched => '当前筛选下没有未看作品',
            WatchFilter.watched => '当前筛选下没有已看作品',
            WatchFilter.all => '当前筛选下没有可挑选的作品',
          };
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(failure != null ? errorText(failure) : emptyMessage),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = ref.watch(catalogLayoutProvider);
    final watchedIds = ref.watch(watchedIdsProvider).value ?? const <int>{};
    final visibleItems = switch (WatchFilter.fromKey(watchFilter)) {
      WatchFilter.unwatched =>
        items.where((item) => !watchedIds.contains(item.id)).toList(),
      WatchFilter.watched =>
        items.where((item) => watchedIds.contains(item.id)).toList(),
      WatchFilter.all => items,
    };
    final hasFilters =
        keyword.isNotEmpty ||
        library.isNotEmpty ||
        tag.isNotEmpty ||
        watchFilter.isNotEmpty ||
        sort != 'new';
    final layoutIcon = switch (layout) {
      CatalogLayout.adaptive => Icons.grid_view_rounded,
      CatalogLayout.compact => Icons.grid_on_rounded,
      CatalogLayout.poster => Icons.crop_portrait_rounded,
    };
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        title: Text(
          widget.scope ?? '媒体库',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          PopupMenuButton<CatalogLayout>(
            tooltip: '切换布局',
            initialValue: layout,
            icon: Icon(
              layoutIcon,
              color: layout == CatalogLayout.adaptive
                  ? null
                  : context.peach.accent,
            ),
            onSelected: (next) {
              if (next == layout) return;
              ref.read(catalogLayoutProvider.notifier).state = next;
              unawaited(
                ref
                    .read(repoProvider)
                    .db
                    .setSetting('catalog_layout', next.name)
                    .catchError((Object _) {}),
              );
            },
            itemBuilder: (_) => [
              for (final option in CatalogLayout.values)
                CheckedPopupMenuItem(
                  value: option,
                  checked: layout == option,
                  child: Text(option.label),
                ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: TextField(
              controller: _query,
              autofocus: widget.search,
              textInputAction: TextInputAction.search,
              onChanged: _suggest,
              onSubmitted: _search,
              decoration: InputDecoration(
                hintText: '搜索标题、番号或艺人',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
                  borderSide: BorderSide(color: context.peach.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
                  borderSide: BorderSide(
                    color: context.peach.accent,
                    width: 1.5,
                  ),
                ),
                prefixIcon: IconButton(
                  tooltip: '最近搜索',
                  onPressed: _searchHistory,
                  icon: const Icon(Icons.history_rounded),
                ),
                suffixIcon: ValueListenableBuilder(
                  valueListenable: _query,
                  builder: (_, value, _) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (value.text.isNotEmpty)
                        IconButton(
                          tooltip: '清除搜索',
                          onPressed: () {
                            _query.clear();
                            if (keyword.isNotEmpty) {
                              _search('');
                            } else {
                              FocusManager.instance.primaryFocus?.unfocus();
                              searchVersion++;
                              if (searchOptions.isNotEmpty) {
                                setState(() => searchOptions = []);
                              }
                            }
                          },
                          icon: const Icon(Icons.close_rounded, size: 20),
                        ),
                      IconButton(
                        tooltip: '搜索',
                        onPressed: () => _search(_query.text),
                        icon: const Icon(Icons.arrow_forward_rounded, size: 20),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (searchOptions.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                children: [
                  for (final option in searchOptions) ...[
                    PeachTagChip(
                      label: option,
                      onTap: () {
                        _query.text = option;
                        _search(option);
                      },
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
            child: Row(
              children: [
                _filter(
                  '排序',
                  sort,
                  const {'new': '最近入库', 'release': '发行日期', 'dur': '时长'},
                  (value) {
                    if (value == sort) return;
                    sort = value;
                    _load(reset: true);
                  },
                ),
                const SizedBox(width: 8),
                FutureBuilder<Json>(
                  future: libraries,
                  builder: (context, snapshot) {
                    final rows = objects(
                      snapshot.data?['libraries'],
                    ).where((e) => e['id'] is String && e['id'] != '').toList();
                    return _filter(
                      '媒体库',
                      library,
                      {
                        '': '全部',
                        for (final row in rows)
                          row['id'] as String: string(row['name']),
                      },
                      (value) {
                        if (value == library) return;
                        library = value;
                        _invalidateRandomPick();
                        tags = _facets();
                        _load(reset: true);
                      },
                    );
                  },
                ),
                const SizedBox(width: 8),
                PeachFilterPill(
                  label: '标签 · ${tag.isEmpty ? '全部' : tag}',
                  active: tag.isNotEmpty,
                  onTap: _pickTag,
                ),
                const SizedBox(width: 8),
                _filter(
                  '观看',
                  watchFilter,
                  const {'': '全部', 'unwatched': '仅未看', 'watched': '仅已看'},
                  (value) {
                    if (value == watchFilter) return;
                    setState(() {
                      watchFilter = value;
                      _invalidateRandomPick();
                    });
                  },
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    busy && items.isEmpty
                        ? '正在载入…'
                        : error != null && items.isEmpty
                        ? '馆藏加载失败'
                        : watchFilter.isNotEmpty
                        ? '符合条件 · ${more ? '已筛出 ' : ''}${visibleItems.length} 条'
                        : '${hasFilters ? '符合条件' : '馆藏'} · ${more ? '已加载 ' : ''}${items.length} 条',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: _pickingRandom ? null : _pickRandom,
                  icon: _pickingRandom
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_awesome_rounded, size: 16),
                  label: const Text('随便看', maxLines: 1, softWrap: false),
                ),
                if (hasFilters)
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: _clearFilters,
                    child: const Text('清除条件', maxLines: 1, softWrap: false),
                  ),
              ],
            ),
          ),
          if (cached)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OfflineBanner(),
              ),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refreshCatalog,
              child: CustomScrollView(
                controller: _scroll,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    sliver: SliverLayoutBuilder(
                      builder: (context, constraints) => SliverGrid(
                        gridDelegate: responsiveGrid(
                          context,
                          constraints.crossAxisExtent,
                          layout: layout,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (_, index) => AssetCard(
                            visibleItems[index],
                            poster: layout == CatalogLayout.poster,
                            watched: watchedIds.contains(
                              visibleItems[index].id,
                            ),
                          ),
                          childCount: visibleItems.length,
                        ),
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: switch ((busy, error, visibleItems.isEmpty, more)) {
                      (true, _, _, _) => const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(
                          child: SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2.5),
                          ),
                        ),
                      ),
                      (_, final Object failure, _, _) => FailurePanel(
                        failure,
                        () => items.isEmpty ? _refreshCatalog() : _load(),
                      ),
                      (_, _, true, true) => PeachEmptyState(
                        icon: watchFilter == 'watched'
                            ? Icons.check_circle_outline_rounded
                            : Icons.visibility_off_outlined,
                        title: watchFilter == 'watched'
                            ? '已加载作品中暂无已看条目'
                            : '已加载作品中暂无未看条目',
                        subtitle: '可以继续加载更多馆藏，或清除筛选条件',
                        action: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.tonal(
                              onPressed: _load,
                              child: const Text('继续加载'),
                            ),
                            OutlinedButton(
                              onPressed: _clearFilters,
                              child: const Text('清除筛选'),
                            ),
                          ],
                        ),
                      ),
                      (_, _, true, false) => PeachEmptyState(
                        icon: watchFilter == 'watched'
                            ? Icons.check_circle_outline_rounded
                            : watchFilter == 'unwatched'
                            ? Icons.visibility_off_outlined
                            : Icons.movie_filter_outlined,
                        title: watchFilter == 'watched'
                            ? '没有已看作品'
                            : watchFilter == 'unwatched'
                            ? '当前筛选下的作品都已看过'
                            : '没有找到符合条件的作品',
                        subtitle: hasFilters ? '试试调整搜索词或清除筛选条件' : null,
                        action: hasFilters
                            ? OutlinedButton(
                                onPressed: _clearFilters,
                                child: const Text('清除筛选'),
                              )
                            : null,
                      ),
                      (_, _, false, true) => Padding(
                        padding: const EdgeInsets.only(bottom: 24),
                        child: Center(
                          child: TextButton(
                            onPressed: _load,
                            child: const Text('加载更多'),
                          ),
                        ),
                      ),
                      _ => const SizedBox(height: 24),
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TagPicker extends StatefulWidget {
  const _TagPicker({
    required this.initialFuture,
    required this.selected,
    required this.onRetry,
  });
  final Future<Json> initialFuture;
  final String selected;
  final Future<Json> Function() onRetry;

  @override
  State<_TagPicker> createState() => _TagPickerState();
}

class _TagPickerState extends State<_TagPicker> {
  final _controller = TextEditingController();
  late Future<Json> _future = widget.initialFuture;
  String query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<(String, int?)> _parseTags(Json? data) {
    final raw = objects(data?['tags']);
    final seen = <String>{};
    final result = <(String, int?)>[
      for (final row in raw)
        if (string(row['k']).isNotEmpty && seen.add(string(row['k'])))
          (string(row['k']), integer(row['n'])),
    ];
    if (widget.selected.isNotEmpty && !seen.contains(widget.selected)) {
      result.insert(0, (widget.selected, null));
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final insetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: AnimatedPadding(
        duration: const Duration(milliseconds: 160),
        padding: EdgeInsets.only(bottom: insetsBottom),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxHeight = constraints.maxHeight;
            final targetHeight = maxHeight.isFinite
                ? (insetsBottom > 0 ? maxHeight : maxHeight * 0.85)
                : null;
            final searchField = Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _controller,
                onChanged: (value) =>
                    setState(() => query = value.trim().toLowerCase()),
                decoration: InputDecoration(
                  labelText: '搜索标签',
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _controller.text.isNotEmpty
                      ? IconButton(
                          tooltip: '清除搜索',
                          onPressed: () {
                            _controller.clear();
                            setState(() => query = '');
                          },
                          icon: const Icon(Icons.close_rounded, size: 20),
                        )
                      : null,
                  border: const OutlineInputBorder(),
                ),
              ),
            );
            final listArea = FutureBuilder<Json>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    ),
                  );
                }
                if (snapshot.hasError) {
                  return SingleChildScrollView(
                    child: FailurePanel(snapshot.error!, () {
                      final next = widget.onRetry();
                      setState(() {
                        _future = next;
                      });
                    }),
                  );
                }
                final allTags = _parseTags(snapshot.data);
                final matches = allTags
                    .where((tag) => tag.$1.toLowerCase().contains(query))
                    .toList();
                if (matches.isEmpty && query.isNotEmpty) {
                  return const Center(child: Text('没有匹配的标签'));
                }
                return ListView.builder(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: matches.length + (query.isEmpty ? 1 : 0),
                  itemBuilder: (context, index) {
                    final (name, count) = query.isEmpty
                        ? index == 0
                              ? ('', null)
                              : matches[index - 1]
                        : matches[index];
                    final selected = name == widget.selected;
                    return ListTile(
                      selected: selected,
                      title: Text(name.isEmpty ? '全部标签' : name),
                      trailing: count == null && !selected
                          ? null
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (count != null)
                                  Flexible(child: PeachMetaChip('$count')),
                                if (selected)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 8),
                                    child: Icon(Icons.check_rounded),
                                  ),
                              ],
                            ),
                      onTap: () => Navigator.pop(context, name),
                    );
                  },
                );
              },
            );
            if (targetHeight != null && targetHeight < 136) {
              return SizedBox(
                height: targetHeight,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      searchField,
                      SizedBox(height: 120, child: listArea),
                    ],
                  ),
                ),
              );
            }
            return SizedBox(
              height: targetHeight,
              child: Column(
                children: [
                  searchField,
                  Expanded(child: listArea),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class ItemPage extends ConsumerStatefulWidget {
  const ItemPage(this.id, {super.key});
  final int id;

  @override
  ConsumerState<ItemPage> createState() => _ItemPageState();
}

class _ItemPageState extends ConsumerState<ItemPage> {
  int _siblingsRevision = 0;

  @override
  Widget build(BuildContext context) {
    final id = widget.id;
    final repo = ref.watch(repoProvider);
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(title: const Text('作品详情')),
      body: LoadPane(
        load: () async => (
          await repo.detail(id),
          await repo.position(id),
          await repo.isWatched(id),
          await repo.assetWatchStats(id),
          await repo.feedbackState(id),
        ),
        builder: (result, refresh) {
          final (data, position, watched, localWatch, feedback) = result;
          final detail = data.detail;
          final item = detail.asset;
          final effectiveWatch =
              localWatch ??
              ((detail.playCount ?? 0) > 0 ||
                      (detail.playSeconds ?? 0) > 0 ||
                      (detail.maxReached ?? 0) > 0
                  ? AssetWatchStats(
                      assetId: id,
                      playCount: detail.playCount ?? 0,
                      playSeconds: detail.playSeconds ?? 0,
                      seekCount: detail.seekCount ?? 0,
                      maxReached: detail.maxReached ?? 0,
                      leaveRatio: detail.leaveRatio,
                      durationSeconds: (item.duration ?? 0).toDouble(),
                    )
                  : null);
          final samplePaths = item.code?.isNotEmpty != true
              ? const <String>[]
              : [
                  for (final n in detail.samples)
                    Uri(
                      path: '/sample-thumb',
                      queryParameters: {'code': item.code!, 'n': '$n'},
                    ).toString(),
                ];

          return RefreshIndicator(
            onRefresh: () {
              repo.clearMissingImages();
              ref.read(imageEpochProvider.notifier).state++;
              setState(() => _siblingsRevision++);
              return refresh();
            },
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.surfaceElevated,
                    borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                    border: Border.all(color: t.border),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                    child: PeachImage(
                      item.cover(1),
                      fit: BoxFit.contain,
                      borderRadius: PeachTheme.radiusLg,
                      showBorder: false,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  item.title,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                if (data.cached)
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: OfflineBanner(),
                  ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (watched)
                      const PeachMetaChip(
                        '已看',
                        positive: true,
                        dense: true,
                        icon: Icons.check_circle_rounded,
                      ),
                    if (item.code?.isNotEmpty == true)
                      PeachMetaChip(item.code!, highlighted: true, dense: true),
                    if (item.releaseDate?.isNotEmpty == true)
                      PeachMetaChip(
                        item.releaseDate!,
                        dense: true,
                        icon: Icons.calendar_today_outlined,
                      ),
                    if (item.duration != null && item.duration! > 0)
                      PeachMetaChip(
                        '${(item.duration! / 60).round()}分钟',
                        dense: true,
                        icon: Icons.schedule_rounded,
                      ),
                    if ((item.width ?? 0) > 0 && (item.height ?? 0) > 0)
                      PeachMetaChip(
                        '${item.width}×${item.height}',
                        dense: true,
                      ),
                    if (item.studio?.isNotEmpty == true)
                      PeachMetaChip(
                        item.studio!,
                        dense: true,
                        icon: Icons.business_outlined,
                        onTap: () => context.push(
                          route('/catalog', {
                            'scope': item.studio!,
                            'kind': 'studio',
                          }),
                        ),
                      ),
                    for (final s in detail.series.where((e) => e.isNotEmpty))
                      PeachMetaChip(
                        s,
                        dense: true,
                        icon: Icons.collections_bookmark_outlined,
                        onTap: () => context.push(
                          route('/catalog', {'scope': s, 'kind': 'series'}),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 0,
                  children: [
                    if (item.medium == 'video')
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(48, 36),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 6,
                          ),
                          tapTargetSize: MaterialTapTargetSize.padded,
                        ),
                        onPressed: () async {
                          await context.push(
                            route('/play', {
                              'id': '${item.followItemId ?? id}',
                              'title': item.title,
                              if (item.followItemId != null) ...{
                                'follow': '1',
                                'asset': '$id',
                              },
                            }),
                          );
                          if (context.mounted) {
                            ref.read(watchedVersionProvider.notifier).state++;
                            await refresh();
                          }
                        },
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: Text(
                          (position ?? 0) > 0
                              ? '继续播放 · ${playbackTime(position!)}'
                              : watched
                              ? '重新播放'
                              : '立即播放',
                        ),
                      ),
                    SavedButton(
                      kind: 'later',
                      id: '$id',
                      title: item.title,
                      label: '稍后再看',
                      compact: true,
                    ),
                    if (item.medium == 'video')
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor: watched ? t.leafSoft : null,
                          foregroundColor: watched ? t.leaf : null,
                          side: watched
                              ? BorderSide(
                                  color: t.leaf.withValues(alpha: 0.45),
                                )
                              : null,
                          minimumSize: const Size(48, 36),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          tapTargetSize: MaterialTapTargetSize.padded,
                        ),
                        onPressed: () async {
                          await repo.setWatched(
                            id,
                            !watched,
                            duration: milliseconds(item.duration),
                          );
                          if (context.mounted) {
                            ref.read(watchedVersionProvider.notifier).state++;
                            await refresh();
                          }
                        },
                        icon: Icon(
                          watched
                              ? Icons.check_circle_rounded
                              : Icons.check_circle_outline_rounded,
                          size: 16,
                        ),
                        label: Text(watched ? '已看' : '标为已看'),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                _ItemFeedbackCard(
                  key: ValueKey(
                    'item-feedback-$id-${feedback.liked}-${feedback.disliked}-${feedback.rating}',
                  ),
                  assetId: id,
                  initial: feedback,
                  onWatchedAffected: () async {
                    ref.read(watchedVersionProvider.notifier).state++;
                    if (context.mounted) await refresh();
                  },
                ),
                if (effectiveWatch != null && effectiveWatch.hasData) ...[
                  const SizedBox(height: 16),
                  _ItemWatchStatsCard(stats: effectiveWatch),
                ],
                _ItemSiblingsSection(id: id, revision: _siblingsRevision),
                if (detail.performers.isNotEmpty ||
                    detail.performerNames.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  const PeachSectionHeader(title: '艺人'),
                  const SizedBox(height: 10),
                  SizedBox(
                    height:
                        (70 +
                                MediaQuery.textScalerOf(context).scale(
                                      Theme.of(
                                            context,
                                          ).textTheme.bodySmall?.fontSize ??
                                          12,
                                    ) *
                                    1.45 +
                                8)
                            .ceilToDouble(),
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      clipBehavior: Clip.none,
                      itemCount:
                          detail.performers.length +
                          detail.performerNames
                              .where(
                                (name) => !detail.performers.any(
                                  (p) => p.name == name,
                                ),
                              )
                              .length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (context, index) {
                        if (index < detail.performers.length) {
                          final person = detail.performers[index];
                          return _PerformerAvatarTile(
                            name: person.name,
                            avatar: person.avatar,
                            onTap: () =>
                                context.push('/person/performer/${person.id}'),
                          );
                        }
                        final fallbackNames = detail.performerNames
                            .where(
                              (name) =>
                                  !detail.performers.any((p) => p.name == name),
                            )
                            .toList();
                        final name =
                            fallbackNames[index - detail.performers.length];
                        return _PerformerAvatarTile(
                          name: name,
                          avatar: null,
                          onTap: () => context.push(
                            route('/person/performer/0', {'name': name}),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                if (detail.tags.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  const PeachSectionHeader(title: '标签'),
                  const SizedBox(height: 8),
                  PeachTagWrap(
                    key: ValueKey('item-tags-$id'),
                    items: [
                      for (final tag in detail.tags)
                        PeachTagItem(
                          tag,
                          onTap: () =>
                              context.push(route('/catalog', {'tag': tag})),
                        ),
                    ],
                  ),
                ],
                if (samplePaths.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  PeachSectionHeader(
                    title: '预览图',
                    trailing: Text(
                      '${samplePaths.length} 张 · 点击放大',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 130,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      clipBehavior: Clip.none,
                      itemCount: samplePaths.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 10),
                      itemBuilder: (context, index) => SizedBox(
                        width: 194,
                        child: Semantics(
                          button: true,
                          label: '预览图 ${index + 1} / ${samplePaths.length}',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(
                              PeachTheme.radiusMd,
                            ),
                            onTap: () => showPeachImagePreview(
                              context,
                              samplePaths,
                              index,
                            ),
                            child: PeachImage(samplePaths[index]),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                _ItemRelatedSection(id: id, revision: _siblingsRevision),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PerformerAvatarTile extends StatelessWidget {
  const _PerformerAvatarTile({
    required this.name,
    required this.avatar,
    required this.onTap,
  });
  final String name;
  final String? avatar;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return SizedBox(
      width: 72,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 56,
                  height: 56,
                  child: PeachImage(
                    avatar,
                    ratio: 1,
                    borderRadius: 16,
                    placeholderIcon: Icons.person_outline_rounded,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: t.inkPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ItemSiblingsSection extends ConsumerStatefulWidget {
  const _ItemSiblingsSection({required this.id, required this.revision});
  final int id;
  final int revision;

  @override
  ConsumerState<_ItemSiblingsSection> createState() =>
      _ItemSiblingsSectionState();
}

class _ItemSiblingsSectionState extends ConsumerState<_ItemSiblingsSection> {
  late Future<List<SiblingAsset>> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant _ItemSiblingsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.revision != widget.revision) {
      _future = _load();
    }
  }

  Future<List<SiblingAsset>> _load() => ref
      .read(repoProvider)
      .siblings(widget.id)
      .catchError((Object _) => const <SiblingAsset>[]);

  @override
  Widget build(BuildContext context) => FutureBuilder<List<SiblingAsset>>(
    future: _future,
    builder: (context, snapshot) {
      final siblings = snapshot.data ?? const <SiblingAsset>[];
      if (siblings.length <= 1) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 22),
          const PeachSectionHeader(title: '版本 / 分卷'),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final sibling in siblings)
                ChoiceChip(
                  label: Text(
                    sibling.duration != null && sibling.duration! > 0
                        ? '${sibling.displayLabel} · ${playbackTime(milliseconds(sibling.duration))}'
                        : sibling.displayLabel,
                  ),
                  selected: sibling.id == widget.id,
                  onSelected: (_) {
                    if (sibling.id != widget.id) {
                      context.pushReplacement('/item/${sibling.id}');
                    }
                  },
                ),
            ],
          ),
        ],
      );
    },
  );
}

class _ItemRelatedSection extends ConsumerStatefulWidget {
  const _ItemRelatedSection({required this.id, required this.revision});
  final int id;
  final int revision;

  @override
  ConsumerState<_ItemRelatedSection> createState() =>
      _ItemRelatedSectionState();
}

class _ItemRelatedSectionState extends ConsumerState<_ItemRelatedSection> {
  late Future<List<Asset>> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant _ItemRelatedSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.revision != widget.revision) {
      _future = _load();
    }
  }

  Future<List<Asset>> _load() async {
    try {
      final data = await ref.read(repoProvider).api.json('/api/related', {
        'id': '${widget.id}',
        'limit': '12',
      });
      final list = <Asset>[];
      final seen = <int>{widget.id};
      for (final row in objects(data['items'])) {
        if (row['id'] is! int) continue;
        try {
          final asset = Asset.fromJson(row);
          if (seen.add(asset.id)) list.add(asset);
        } catch (_) {
          // Skip malformed entries silently.
        }
      }
      return list;
    } catch (_) {
      return const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final watchedIds = ref.watch(watchedIdsProvider).value ?? const <int>{};
    return FutureBuilder<List<Asset>>(
      future: _future,
      builder: (context, snapshot) {
        final related = snapshot.data ?? const <Asset>[];
        if (related.isEmpty) return const SizedBox.shrink();
        final type = Theme.of(context).textTheme;
        final scaler = MediaQuery.textScalerOf(context);
        const cardWidth = 176.0;
        final titleLine = scaler.scale(type.bodyMedium?.fontSize ?? 14) * 1.35;
        final metaLine = scaler.scale(type.bodySmall?.fontSize ?? 12) * 1.35;
        final stripHeight = (cardWidth / 1.5 + titleLine * 2 + metaLine + 20)
            .ceilToDouble();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 24),
            const PeachSectionHeader(title: '相关作品'),
            const SizedBox(height: 10),
            SizedBox(
              height: stripHeight,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                itemCount: related.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  final item = related[index];
                  return SizedBox(
                    width: cardWidth,
                    child: AssetCard(
                      item,
                      watched: watchedIds.contains(item.id),
                      onTap: () => context.push('/item/${item.id}'),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ItemWatchStatsCard extends StatelessWidget {
  const _ItemWatchStatsCard({required this.stats});

  final AssetWatchStats stats;

  String _formatDuration(double seconds) {
    if (seconds <= 0) return '0 分钟';
    if (seconds < 60) return '< 1 分钟';
    if (seconds < 3600) return '${(seconds / 60).round()} 分钟';
    return '${(seconds / 3600).toStringAsFixed(1)} 小时';
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final realRatio = stats.realRatio;
    final realPct = realRatio != null
        ? (realRatio.clamp(0.0, 9.99) * 100).round()
        : null;
    final maxPct = (stats.maxReached.clamp(0.0, 1.0) * 100).round();
    return DecoratedBox(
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
            Row(
              children: [
                Icon(Icons.insights_rounded, size: 17, color: t.accentText),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '真实观看数据',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: t.inkPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (stats.playCount > 0)
                  PeachMetaChip(
                    '播放 ${stats.playCount} 次',
                    dense: true,
                    icon: Icons.play_arrow_rounded,
                  ),
                if (stats.playSeconds > 0)
                  PeachMetaChip(
                    '实看 ${_formatDuration(stats.playSeconds)}',
                    highlighted: true,
                    dense: true,
                    icon: Icons.timer_outlined,
                  ),
                if (realPct != null && stats.playSeconds > 0)
                  PeachMetaChip(
                    '实看 $realPct%',
                    positive: realPct >= 80,
                    dense: true,
                    icon: Icons.donut_large_rounded,
                  ),
                if (maxPct > 0 &&
                    (realPct == null || (maxPct - realPct).abs() >= 10))
                  PeachMetaChip(
                    '最远 $maxPct%',
                    dense: true,
                    icon: Icons.flag_outlined,
                  ),
                if (stats.seekCount > 0)
                  PeachMetaChip(
                    '跳转 ${stats.seekCount} 次',
                    dense: true,
                    icon: Icons.fast_forward_outlined,
                  ),
                if (stats.isSkimmed)
                  const PeachMetaChip(
                    '快进略看',
                    dense: true,
                    icon: Icons.fast_forward_rounded,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ItemFeedbackCard extends ConsumerStatefulWidget {
  const _ItemFeedbackCard({
    required this.assetId,
    required this.initial,
    this.onWatchedAffected,
    super.key,
  });

  final int assetId;
  final AssetFeedbackState initial;
  final Future<void> Function()? onWatchedAffected;

  @override
  ConsumerState<_ItemFeedbackCard> createState() => _ItemFeedbackCardState();
}

class _ItemFeedbackCardState extends ConsumerState<_ItemFeedbackCard> {
  late AssetFeedbackState _state = widget.initial;
  bool _busy = false;

  Future<void> _run(
    Future<AssetFeedbackState> Function(Repository repo) fn,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final next = await fn(ref.read(repoProvider));
      if (mounted) setState(() => _state = next);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(errorText(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final stars = _state.stars;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.surfaceElevated,
        borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
        border: Border.all(color: t.border),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 0,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: _state.liked ? t.accentSoft : null,
                    foregroundColor: _state.liked ? t.accentText : null,
                    side: _state.liked
                        ? BorderSide(color: t.accent.withValues(alpha: 0.45))
                        : null,
                    minimumSize: const Size(48, 30),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    textStyle: Theme.of(context).textTheme.labelMedium,
                  ),
                  onPressed: _busy
                      ? null
                      : () => _run(
                          (repo) =>
                              repo.setLiked(widget.assetId, !_state.liked),
                        ),
                  icon: Icon(
                    _state.liked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 15,
                  ),
                  label: Text(_state.liked ? '已喜欢' : '喜欢'),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: _state.disliked ? t.surfaceTonal : null,
                    foregroundColor: _state.disliked ? t.inkPrimary : null,
                    side: _state.disliked ? BorderSide(color: t.border) : null,
                    minimumSize: const Size(48, 30),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    textStyle: Theme.of(context).textTheme.labelMedium,
                  ),
                  onPressed: _busy
                      ? null
                      : () => _run((repo) async {
                          final nextDisliked = !_state.disliked;
                          final next = await repo.setDisliked(
                            widget.assetId,
                            nextDisliked,
                          );
                          if (nextDisliked) {
                            await widget.onWatchedAffected?.call();
                          }
                          return next;
                        }),
                  icon: Icon(
                    _state.disliked
                        ? Icons.thumb_down_rounded
                        : Icons.thumb_down_outlined,
                    size: 15,
                  ),
                  label: Text(_state.disliked ? '已不喜欢' : '不喜欢'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 2,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(
                    stars > 0 ? '评分 · $stars 星' : '评分',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: t.inkSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                for (var s = 1; s <= 5; s++)
                  IconButton(
                    tooltip: stars == s ? '取消评分' : '评 $s 星',
                    visualDensity: VisualDensity.compact,
                    onPressed: _busy
                        ? null
                        : () => _run(
                            (repo) => repo.setRating(
                              widget.assetId,
                              stars == s ? 0 : s * 20,
                            ),
                          ),
                    icon: Icon(
                      s <= stars
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: s <= stars ? t.accent : t.inkTertiary,
                      size: 24,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
