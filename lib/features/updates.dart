import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/models.dart';
import '../data/repository.dart';
import '../theme/peach_theme.dart';
import 'common.dart';

class PeoplePage extends ConsumerStatefulWidget {
  const PeoplePage(this.kind, {super.key});
  final String kind;
  @override
  ConsumerState<PeoplePage> createState() => _PeopleState();
}

class _PeopleState extends ConsumerState<PeoplePage> {
  String query = '';
  final input = TextEditingController();
  final people = <Person>[];
  int offset = 0, generation = 0;
  bool more = true, busy = false, retryReset = false;
  Object? failure;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void _search(String value) {
    query = value.trim();
    people.clear();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && busy) return;
    final version = ++generation;
    setState(() {
      busy = true;
      failure = null;
    });
    try {
      final start = reset ? 0 : offset;
      final data = await ref.read(repoProvider).api.json('/api/index', {
        'kind': '${widget.kind}s',
        'q': query,
        'limit': '60',
        'offset': '$start',
      });
      if (!mounted || version != generation) return;
      final rows = objects(data['items']);
      final page = rows
          .where((row) => row['entity_id'] is int)
          .map((row) => Person.index(row, widget.kind))
          .toList();
      if (reset) people.clear();
      final known = people.map((p) => p.id).toSet();
      people.addAll(page.where((p) => known.add(p.id)));
      offset = start + rows.length;
      more = flag(data['has_more']) && rows.isNotEmpty;
    } catch (error) {
      if (mounted && version == generation) {
        failure = error;
        retryReset = reset;
      }
    } finally {
      if (mounted && version == generation) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(title: const Text('人物')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: 'performer',
                    icon: Icon(Icons.person_outline_rounded, size: 17),
                    label: Text('艺人'),
                  ),
                  ButtonSegment(
                    value: 'creator',
                    icon: Icon(Icons.auto_awesome_outlined, size: 17),
                    label: Text('创作者'),
                  ),
                ],
                selected: {widget.kind},
                onSelectionChanged: (value) =>
                    context.go('/people/${value.single}'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              controller: input,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: '按名称搜索',
                suffixIcon: ValueListenableBuilder(
                  valueListenable: input,
                  builder: (_, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            input.clear();
                            _search('');
                          },
                        ),
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
                  borderSide: BorderSide(color: t.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
                  borderSide: BorderSide(color: t.accent, width: 1.5),
                ),
              ),
              onSubmitted: _search,
            ),
          ),
          Expanded(
            child: people.isEmpty && busy
                ? const Center(child: CircularProgressIndicator())
                : people.isEmpty && failure != null
                ? FailurePanel(failure!, () => _load(reset: true))
                : RefreshIndicator(
                    onRefresh: () => _load(reset: true),
                    child: CustomScrollView(
                      key: ValueKey(query),
                      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        if (people.isEmpty)
                          const SliverFillRemaining(
                            hasScrollBody: false,
                            child: PeachEmptyState(
                              icon: Icons.people_outline_rounded,
                              title: '没有找到相关人物',
                            ),
                          ),
                        if (people.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                            sliver: SliverLayoutBuilder(
                              builder: (context, constraints) => SliverGrid(
                                gridDelegate: responsiveGrid(
                                  context,
                                  constraints.crossAxisExtent,
                                  people: true,
                                ),
                                delegate: SliverChildBuilderDelegate((
                                  context,
                                  index,
                                ) {
                                  final person = people[index];
                                  return Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(
                                        PeachTheme.radiusMd,
                                      ),
                                      onTap: () => context.push(
                                        '/person/${person.kind}/${person.id}',
                                      ),
                                      child: Column(
                                        children: [
                                          Expanded(
                                            child: PeachImage(
                                              person.avatar,
                                              ratio: 1,
                                              borderRadius: PeachTheme.radiusMd,
                                              placeholderIcon:
                                                  Icons.person_outline_rounded,
                                            ),
                                          ),
                                          const SizedBox(height: 5),
                                          Text(
                                            person.name,
                                            maxLines: 1,
                                            textAlign: TextAlign.center,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall
                                                ?.copyWith(
                                                  color: t.inkPrimary,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                }, childCount: people.length),
                              ),
                            ),
                          ),
                        if (failure != null)
                          SliverToBoxAdapter(
                            child: FailurePanel(
                              failure!,
                              () => _load(reset: retryReset || people.isEmpty),
                            ),
                          )
                        else if (more)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.only(bottom: 24),
                              child: Center(
                                child: TextButton(
                                  onPressed: busy ? null : () => _load(),
                                  child: Text(busy ? '加载中…' : '加载更多'),
                                ),
                              ),
                            ),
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

class PersonPage extends ConsumerStatefulWidget {
  const PersonPage(this.kind, this.id, this.name, {super.key});
  final String kind, name;
  final int id;

  @override
  ConsumerState<PersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends ConsumerState<PersonPage> {
  String sort = 'new';

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(repoProvider);
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(title: const Text('人物主页')),
      body: LoadPane(
        load: () async {
          var data = await repo.api.json('/api/entity', {
            'kind': widget.kind,
            if (widget.id > 0) 'id': '${widget.id}' else 'name': widget.name,
          });
          final redirect = object(data['redirect']);
          if (redirect['id'] is int) {
            data = await repo.api.json('/api/entity', {
              'kind': widget.kind,
              'id': '${redirect['id']}',
            });
          }
          final person = Person.detail(data, widget.kind);
          final aliases =
              (data['display_aliases'] as List? ??
                      data['aliases'] as List? ??
                      const [])
                  .whereType<String>()
                  .where((a) => a.isNotEmpty && a != person.name)
                  .toList();
          final assetCount = integer(data['asset_count']);
          final meta = object(data['metadata']);
          final bio = [
            string(data['bio']),
            string(data['note']),
            string(meta['bio']),
            string(meta['note']),
          ].firstWhere((s) => s.isNotEmpty, orElse: () => '');
          final entityTags = [
            for (final row in objects(data['tags']).take(16))
              if (string(row['k']).isNotEmpty)
                (string(row['k']), integer(row['n'])),
          ];
          final catalog = await repo.catalog({
            'scope_kind': widget.kind,
            'scope_name': person.name,
            'sort': sort,
          }, 0);
          return (
            person: person,
            catalog: catalog,
            related: objects(data['related_performers']),
            aliases: aliases,
            assetCount: assetCount,
            bio: bio,
            tags: entityTags,
          );
        },
        builder: (result, refresh) {
          final person = result.person;
          final catalog = result.catalog;
          final related = result.related;
          final aliases = result.aliases;
          final assetCount = result.assetCount;
          final bio = result.bio;
          final entityTags = result.tags;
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
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Container(
                              width: 72,
                              height: 72,
                              padding: const EdgeInsets.all(2),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: t.accent.withValues(alpha: 0.45),
                                  width: 1.5,
                                ),
                              ),
                              child: PeachImage(
                                person.avatar,
                                ratio: 1,
                                borderRadius: 17,
                                showBorder: false,
                                placeholderIcon: Icons.person_outline_rounded,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    person.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleLarge
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      PeachMetaChip(
                                        widget.kind == 'creator' ? '创作者' : '艺人',
                                        highlighted: true,
                                      ),
                                      if (assetCount != null && assetCount > 0)
                                        PeachMetaChip('$assetCount 部作品'),
                                    ],
                                  ),
                                  if (aliases.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      aliases.take(4).join(' · '),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodySmall,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (bio.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(
                            bio,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: t.inkSecondary, height: 1.45),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (entityTags.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,
                    child: Row(
                      children: [
                        for (final (tagName, count) in entityTags) ...[
                          ActionChip(
                            label: Text(
                              count == null ? tagName : '$tagName · $count',
                            ),
                            onPressed: () => context.push(
                              route('/catalog', {'tag': tagName}),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ),
                ],
                if (related.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  const PeachSectionHeader(title: '相关艺人'),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final row
                          in related.where((row) => row['id'] is int).take(24))
                        ActionChip(
                          avatar: Icon(
                            Icons.person_outline_rounded,
                            size: 16,
                            color: t.accent,
                          ),
                          label: Text(string(row['k'])),
                          onPressed: () =>
                              context.push('/person/performer/${row['id']}'),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 20),
                PeachSectionHeader(
                  title: '馆藏作品',
                  trailing: TextButton(
                    onPressed: () => context.push(
                      route('/catalog', {
                        'scope': person.name,
                        'kind': widget.kind,
                      }),
                    ),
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
                _PersonWorks(
                  key: ObjectKey(catalog),
                  first: catalog,
                  name: person.name,
                  kind: widget.kind,
                  initialSort: sort,
                  onSortChanged: (value) => sort = value,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class UpdatesPage extends ConsumerStatefulWidget {
  const UpdatesPage({required this.follow, super.key});
  final bool follow;
  @override
  ConsumerState<UpdatesPage> createState() => _UpdatesState();
}

class _UpdatesState extends ConsumerState<UpdatesPage> {
  final _releaseQuery = TextEditingController();
  String status = 'new', source = '', releaseKeyword = '';
  int page = 0;
  static const size = 30;

  @override
  void dispose() {
    _releaseQuery.dispose();
    super.dispose();
  }

  void _submitReleaseSearch(String value) {
    FocusManager.instance.primaryFocus?.unfocus();
    final trimmed = value.trim();
    if (trimmed == releaseKeyword) return;
    setState(() {
      releaseKeyword = trimmed;
      page = 0;
    });
  }

  Widget _filterChip(
    String title,
    String value,
    Map<String, String> options,
    ValueChanged<String> onSelect, {
    bool highlight = false,
  }) => PopupMenuButton<String>(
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
      active: highlight,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(repoProvider).api;
    final wantedCodes = widget.follow
        ? const <String>{}
        : (ref.watch(wantedCodesProvider).value ?? const <String>{});
    final t = context.peach;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(title: const Text('动态')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: true,
                    icon: Icon(Icons.rss_feed_rounded, size: 17),
                    label: Text('关注更新'),
                  ),
                  ButtonSegment(
                    value: false,
                    icon: Icon(Icons.new_releases_outlined, size: 17),
                    label: Text('女优新作'),
                  ),
                ],
                selected: {widget.follow},
                onSelectionChanged: (value) =>
                    context.go(value.single ? '/follow' : '/releases'),
              ),
            ),
          ),
          if (!widget.follow)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _releaseQuery,
                textInputAction: TextInputAction.search,
                onSubmitted: _submitReleaseSearch,
                decoration: InputDecoration(
                  hintText: '搜索新作标题、番号或艺人',
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: ValueListenableBuilder(
                    valueListenable: _releaseQuery,
                    builder: (_, value, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (value.text.isNotEmpty)
                          IconButton(
                            tooltip: '清除搜索',
                            onPressed: () {
                              _releaseQuery.clear();
                              if (releaseKeyword.isNotEmpty) {
                                _submitReleaseSearch('');
                              } else {
                                FocusManager.instance.primaryFocus?.unfocus();
                              }
                            },
                            icon: const Icon(Icons.close_rounded, size: 20),
                          ),
                        IconButton(
                          tooltip: '搜索',
                          onPressed: () =>
                              _submitReleaseSearch(_releaseQuery.text),
                          icon: const Icon(
                            Icons.arrow_forward_rounded,
                            size: 20,
                          ),
                        ),
                      ],
                    ),
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
                    borderSide: BorderSide(color: t.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
                    borderSide: BorderSide(color: t.accent, width: 1.5),
                  ),
                ),
              ),
            ),
          Expanded(
            child: LoadPane(
              key: ValueKey((status, source, releaseKeyword, page)),
              load: () async {
                if (widget.follow) {
                  return api.json('/api/follow', {
                    'status': status,
                    'sort': 'new',
                    'limit': '$size',
                    'offset': '${page * size}',
                    if (source.isNotEmpty) 'source': source,
                  });
                }
                final repo = ref.read(repoProvider);
                final savedVersion = ref.read(savedVersionProvider.notifier);
                final data = await api.json('/api/jav/releases', {
                  'page': '${page + 1}',
                  'size': '$size',
                  if (releaseKeyword.isNotEmpty) 'q': releaseKeyword,
                });
                final pulled = await repo.pullSaved('want');
                if (pulled > 0) savedVersion.state++;
                return data;
              },
              builder: (data, refresh) {
                final sources = <String, String>{
                  '': '全部来源',
                  if (source.isNotEmpty) source: '当前来源',
                  for (final row in objects(data['sources']))
                    '${row['id']}': string(row['label']),
                };
                final posts = objects(data['groups'])
                    .map((row) => object(row['primary']))
                    .where((row) => row['id'] is int && row['id'] > 0)
                    .map(FollowPost.new)
                    .toList();
                final releases = objects(
                  data['items'],
                ).map(ReleaseWork.new).toList();
                final more = widget.follow
                    ? flag(data['has_more'])
                    : (integer(data['total']) ?? 0) > (page + 1) * size;
                final count = widget.follow ? posts.length : releases.length;

                return RefreshIndicator(
                  onRefresh: refresh,
                  child: ListView.builder(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
                    itemCount: 2 + count,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            DecoratedBox(
                              decoration: BoxDecoration(
                                color: t.surfaceElevated,
                                borderRadius: BorderRadius.circular(
                                  PeachTheme.radiusMd,
                                ),
                                border: Border.all(color: t.border),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  10,
                                  6,
                                  10,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            widget.follow
                                                ? '${object(data['counts'])['new'] ?? 0} 条未看更新'
                                                : '${data['total'] ?? 0} 部新作',
                                            style: Theme.of(context)
                                                .textTheme
                                                .titleMedium
                                                ?.copyWith(
                                                  fontFeatures: const [
                                                    FontFeature.tabularFigures(),
                                                  ],
                                                ),
                                          ),
                                          if (widget.follow) ...[
                                            const SizedBox(height: 2),
                                            Text(
                                              '订阅源与更新检查请前往 Peach 管理端',
                                              style: Theme.of(
                                                context,
                                              ).textTheme.bodySmall,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '刷新列表',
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
                            if (widget.follow) ...[
                              const SizedBox(height: 10),
                              SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  children: [
                                    _filterChip(
                                      '状态',
                                      status,
                                      const {
                                        'new': '未看',
                                        'seen': '已看',
                                        'saved': '已保存',
                                        'ignored': '已忽略',
                                      },
                                      (value) => setState(() {
                                        status = value;
                                        page = 0;
                                      }),
                                      highlight: status != 'new',
                                    ),
                                    const SizedBox(width: 8),
                                    _filterChip(
                                      '来源',
                                      source,
                                      sources,
                                      (value) => setState(() {
                                        source = value;
                                        page = 0;
                                      }),
                                      highlight: source.isNotEmpty,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            if (posts.isEmpty && releases.isEmpty)
                              const PeachEmptyState(
                                icon: Icons.inbox_outlined,
                                title: '暂无条目',
                              ),
                          ],
                        );
                      }
                      if (index == count + 1) {
                        if (page == 0 && !more) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (page > 0)
                                OutlinedButton.icon(
                                  onPressed: () => setState(() => page--),
                                  icon: const Icon(
                                    Icons.chevron_left_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('上一页'),
                                ),
                              if (page > 0 && more) const SizedBox(width: 10),
                              if (more)
                                OutlinedButton.icon(
                                  onPressed: () => setState(() => page++),
                                  icon: const Icon(
                                    Icons.chevron_right_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('下一页'),
                                ),
                            ],
                          ),
                        );
                      }
                      if (widget.follow) {
                        final post = posts[index - 1];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _MediaRowCard(
                            cover: post.cover.isEmpty ? null : post.cover,
                            title: post.title,
                            subtitle: [
                              post.source,
                              post.published,
                            ].where((s) => s.isNotEmpty).join(' · '),
                            playable: post.playable || post.videos.isNotEmpty,
                            onTap: () =>
                                Navigator.of(context, rootNavigator: true).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => _FollowDetail(post),
                                  ),
                                ),
                          ),
                        );
                      }
                      final work = releases[index - 1];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _MediaRowCard(
                          cover: work.cover,
                          title: work.title.isEmpty ? work.code : work.title,
                          wanted: wantedCodes.contains(work.code),
                          subtitle: [
                            work.code,
                            work.performers,
                            work.date,
                          ].where((s) => s.isNotEmpty).join(' · '),
                          onTap: () =>
                              Navigator.of(context, rootNavigator: true).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => _ReleaseDetail(work),
                                ),
                              ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _MediaRowCard extends StatelessWidget {
  const _MediaRowCard({
    required this.cover,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.playable = false,
    this.watched = false,
    this.wanted = false,
  });

  final String? cover;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool playable;
  final bool watched;
  final bool wanted;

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
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              SizedBox(
                width: 96,
                child: Stack(
                  children: [
                    PeachImage(cover, borderRadius: PeachTheme.radiusSm),
                    if (watched || wanted)
                      Positioned(
                        left: 4,
                        top: 4,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0xCC110E13),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1.5,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  watched
                                      ? Icons.check_circle_rounded
                                      : Icons.favorite_rounded,
                                  size: 10,
                                  color: watched ? t.leaf : t.accent,
                                ),
                                const SizedBox(width: 2),
                                Text(
                                  watched ? '已看' : '想要',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (playable)
                      Positioned(
                        right: 5,
                        bottom: 5,
                        child: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: t.accent,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.play_arrow_rounded,
                            size: 16,
                            color: t.onAccent,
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
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        height: 1.32,
                      ),
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, size: 20, color: t.inkTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

class _FollowDetail extends StatelessWidget {
  const _FollowDetail(this.post);
  final FollowPost post;
  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(title: const Text('关注详情')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: [
          PeachImage(
            post.cover.isEmpty ? null : post.cover,
            borderRadius: PeachTheme.radiusLg,
          ),
          const SizedBox(height: 16),
          Text(post.title, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (post.source.isNotEmpty)
                PeachMetaChip(post.source, highlighted: true),
              if (post.published.isNotEmpty)
                PeachMetaChip(post.published, icon: Icons.schedule_rounded),
            ],
          ),
          if (post.description.isNotEmpty) ...[
            const SizedBox(height: 16),
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.surfaceElevated,
                borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
                border: Border.all(color: t.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(
                  post.description,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ),
          ],
          if (post.videos.isNotEmpty) ...[
            const SizedBox(height: 20),
            const PeachSectionHeader(title: '视频附件'),
            for (final video in post.videos)
              ListTile(
                leading: const Icon(Icons.play_circle_outline_rounded),
                title: Text(
                  video.name.isEmpty ? '视频 ${video.index + 1}' : video.name,
                ),
                onTap: () => context.push(
                  route('/play', {
                    'id': '${post.id}',
                    'title': video.name.isEmpty
                        ? post.title
                        : '${post.title} · ${video.name}',
                    'follow': '1',
                    'media': '${video.index}',
                  }),
                ),
              ),
          ] else if (post.playable) ...[
            const SizedBox(height: 20),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: () => context.push(
                  route('/play', {
                    'id': '${post.id}',
                    'title': post.title,
                    'follow': '1',
                  }),
                ),
                icon: const Icon(Icons.play_arrow_rounded, size: 22),
                label: const Text('立即播放'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ReleaseDetail extends StatelessWidget {
  const _ReleaseDetail(this.work);
  final ReleaseWork work;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('新作详情')),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      children: [
        PeachImage(work.cover, borderRadius: PeachTheme.radiusLg),
        const SizedBox(height: 16),
        Text(
          work.title.isEmpty ? work.code : work.title,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (work.code.isNotEmpty)
              PeachMetaChip(work.code, highlighted: true),
            if (work.date.isNotEmpty)
              PeachMetaChip(work.date, icon: Icons.calendar_today_outlined),
            if (work.studio.isNotEmpty) PeachMetaChip(work.studio),
            if (work.performers.isNotEmpty)
              PeachMetaChip(
                work.performers,
                icon: Icons.person_outline_rounded,
              ),
          ],
        ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerLeft,
          child: SavedButton(
            kind: 'want',
            id: work.code,
            title: work.title,
            label: '想要',
          ),
        ),
      ],
    ),
  );
}

class _PersonWorks extends ConsumerStatefulWidget {
  const _PersonWorks({
    super.key,
    required this.first,
    required this.kind,
    required this.name,
    required this.initialSort,
    required this.onSortChanged,
  });
  final CatalogPage first;
  final String kind, name, initialSort;
  final ValueChanged<String> onSortChanged;
  @override
  ConsumerState<_PersonWorks> createState() => _PersonWorksState();
}

class _PersonWorksState extends ConsumerState<_PersonWorks> {
  late final works = [...widget.first.items];
  late int offset = works.length;
  late bool more = widget.first.more;
  late bool cached = widget.first.cached;
  late String sort = widget.initialSort;
  int generation = 0;
  bool busy = false;
  Object? failure;

  Future<void> _load({bool reset = false}) async {
    if (!reset && busy) return;
    final version = ++generation;
    setState(() {
      busy = true;
      failure = null;
      if (reset) {
        works.clear();
        offset = 0;
        more = true;
        cached = false;
      }
    });
    try {
      final page = await ref.read(repoProvider).catalog({
        'scope_kind': widget.kind,
        'scope_name': widget.name,
        'sort': sort,
      }, offset);
      if (!mounted || version != generation) return;
      final ids = works.map((work) => work.id).toSet();
      works.addAll(page.items.where((work) => ids.add(work.id)));
      offset += page.items.length;
      more = page.more && page.items.isNotEmpty;
      cached = cached || page.cached;
    } catch (error) {
      if (mounted && version == generation) failure = error;
    } finally {
      if (mounted && version == generation) setState(() => busy = false);
    }
  }

  void _changeSort(String value) {
    if (value == sort) return;
    sort = value;
    widget.onSortChanged(value);
    _load(reset: true);
  }

  @override
  Widget build(BuildContext context) {
    final watchedIds = ref.watch(watchedIdsProvider).value ?? const <int>{};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (value, label) in const [
                ('new', '最近入库'),
                ('release', '发行日期'),
                ('dur', '时长'),
              ]) ...[
                ChoiceChip(
                  label: Text(label),
                  selected: sort == value,
                  onSelected: (_) => _changeSort(value),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        if (cached) const OfflineBanner(),
        const SizedBox(height: 10),
        if (works.isEmpty && busy)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (works.isEmpty && failure == null)
          const PeachEmptyState(icon: Icons.movie_outlined, title: '暂无馆藏作品'),
        for (final work in works) ...[
          _MediaRowCard(
            cover: work.cover(2),
            title: work.title,
            watched: watchedIds.contains(work.id),
            subtitle: [
              work.code,
              if (work.duration != null && work.duration! > 0)
                playbackTime(milliseconds(work.duration)),
            ].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
            onTap: () => context.push('/item/${work.id}'),
          ),
          const SizedBox(height: 10),
        ],
        if (failure != null)
          FailurePanel(failure!, () => _load(reset: works.isEmpty))
        else if (more)
          Center(
            child: OutlinedButton(
              onPressed: busy ? null : () => _load(),
              child: Text(busy ? '加载中…' : '加载更多作品'),
            ),
          ),
      ],
    );
  }
}
