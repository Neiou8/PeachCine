import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/models.dart';
import '../data/repository.dart';
import '../theme/peach_theme.dart';
import 'common.dart';

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});
  @override
  ConsumerState<HomePage> createState() => _HomeState();
}

class _HomeState extends ConsumerState<HomePage> {
  int revision = 0;
  int recentRevision = 0;
  int syncedProgress = -1;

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
            Text(
              '桃匣',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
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
            Row(
              children: [
                Expanded(
                  child: _ShortcutTile(
                    icon: Icons.bookmark_outline_rounded,
                    label: '稍后再看',
                    onTap: () => _pushAndSync('/saved/later'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _ShortcutTile(
                    icon: Icons.favorite_outline_rounded,
                    label: '想要',
                    onTap: () => _pushAndSync('/saved/want'),
                  ),
                ),
              ],
            ),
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
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(icon, size: 19, color: t.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 18, color: t.inkTertiary),
            ],
          ),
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
  String keyword = '', sort = 'new', library = '';
  late String tag = widget.initialTag ?? '';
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

  Future<void> _refreshCatalog() {
    final repo = ref.read(repoProvider);
    repo.clearMissingImages();
    ref.read(imageEpochProvider.notifier).state++;
    setState(() {
      libraries = repo.api.json('/api/libraries');
      tags = _facets();
    });
    return _load(reset: true);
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
      _load(reset: true);
    }
  }

  void _clearFilters() {
    _query.clear();
    sort = 'new';
    library = '';
    tag = '';
    _search('');
  }

  @override
  Widget build(BuildContext context) {
    final layout = ref.watch(catalogLayoutProvider);
    final watchedIds = ref.watch(watchedIdsProvider).value ?? const <int>{};
    final hasFilters =
        keyword.isNotEmpty ||
        library.isNotEmpty ||
        tag.isNotEmpty ||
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
              child: Wrap(
                spacing: 6,
                children: [
                  for (final option in searchOptions)
                    ActionChip(
                      label: Text(option),
                      onPressed: () {
                        _query.text = option;
                        _search(option);
                      },
                    ),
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
                        : '${hasFilters ? '符合条件' : '馆藏'} · ${more ? '已加载 ' : ''}${items.length} 条',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                if (hasFilters)
                  TextButton(
                    onPressed: _clearFilters,
                    child: const Text('清除条件'),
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
                            items[index],
                            poster: layout == CatalogLayout.poster,
                            watched: watchedIds.contains(items[index].id),
                          ),
                          childCount: items.length,
                        ),
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: switch ((busy, error, items.isEmpty, more)) {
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
                      (_, _, true, _) => PeachEmptyState(
                        icon: Icons.movie_filter_outlined,
                        title: '没有找到符合条件的作品',
                        subtitle: hasFilters ? '试试调整搜索词或清除筛选条件' : null,
                        action: hasFilters
                            ? OutlinedButton(
                                onPressed: _clearFilters,
                                child: const Text('清除筛选'),
                              )
                            : null,
                      ),
                      (_, _, _, true) => Padding(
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
        ),
        builder: (result, refresh) {
          final (data, position, watched) = result;
          final detail = data.detail;
          final item = detail.asset;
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
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (watched)
                      const PeachMetaChip(
                        '已看',
                        positive: true,
                        icon: Icons.check_circle_rounded,
                      ),
                    if (item.code?.isNotEmpty == true)
                      PeachMetaChip(item.code!, highlighted: true),
                    if (item.releaseDate?.isNotEmpty == true)
                      PeachMetaChip(
                        item.releaseDate!,
                        icon: Icons.calendar_today_outlined,
                      ),
                    if (item.duration != null && item.duration! > 0)
                      PeachMetaChip(
                        '${(item.duration! / 60).round()} 分钟',
                        icon: Icons.schedule_rounded,
                      ),
                    if (item.width != null && item.height != null)
                      PeachMetaChip('${item.width} × ${item.height}'),
                    if (item.studio?.isNotEmpty == true)
                      PeachMetaChip(
                        item.studio!,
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
                        icon: Icons.collections_bookmark_outlined,
                        onTap: () => context.push(
                          route('/catalog', {'scope': s, 'kind': 'series'}),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    if (item.medium == 'video')
                      FilledButton.icon(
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
                        icon: const Icon(Icons.play_arrow_rounded, size: 22),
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
                    ),
                    if (item.medium == 'video')
                      OutlinedButton.icon(
                        style: watched
                            ? OutlinedButton.styleFrom(
                                backgroundColor: t.leafSoft,
                                foregroundColor: t.leaf,
                                side: BorderSide(
                                  color: t.leaf.withValues(alpha: 0.45),
                                ),
                              )
                            : null,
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
                          size: 19,
                        ),
                        label: Text(watched ? '已看' : '标为已看'),
                      ),
                  ],
                ),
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
                  const SizedBox(height: 24),
                  const PeachSectionHeader(title: '标签'),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final tag in detail.tags)
                        ActionChip(
                          label: Text(tag),
                          onPressed: () =>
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
