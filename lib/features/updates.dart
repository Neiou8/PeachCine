import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/models.dart';
import '../data/repository.dart';
import '../theme/peach_theme.dart';
import 'common.dart';
import 'gallery_stats.dart';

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
  bool _showOnline = false;
  String? _selectedOnlineActress;
  int _onlineRefreshToken = 0;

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
            onRefresh: () async {
              await refresh();
              if (mounted && _showOnline) {
                setState(() => _onlineRefreshToken++);
              }
            },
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
                  const SizedBox(height: 14),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,
                    child: Row(
                      children: [
                        for (final (tagName, count) in entityTags) ...[
                          PeachTagChip(
                            label: count == null
                                ? tagName
                                : '$tagName · $count',
                            onTap: () => context.push(
                              route('/catalog', {'tag': tagName}),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
                  ),
                ],
                if (related.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  const PeachSectionHeader(title: '相关艺人'),
                  const SizedBox(height: 8),
                  PeachTagWrap(
                    key: ValueKey('person-related-${person.id}'),
                    items: [
                      for (final row
                          in related.where((row) => row['id'] is int).take(24))
                        PeachTagItem(
                          string(row['k']),
                          icon: Icons.person_outline_rounded,
                          onTap: () =>
                              context.push('/person/performer/${row['id']}'),
                        ),
                    ],
                  ),
                ],
                EntityPhotosSection(person.kind, person.id, name: person.name),
                const SizedBox(height: 20),
                if (widget.kind == 'performer') ...[
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                          value: false,
                          icon: Icon(Icons.video_library_outlined, size: 17),
                          label: Text('馆藏作品'),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: Icon(Icons.public_rounded, size: 17),
                          label: Text('在线作品'),
                        ),
                      ],
                      selected: {_showOnline},
                      onSelectionChanged: (value) =>
                          setState(() => _showOnline = value.single),
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                if (!_showOnline || widget.kind != 'performer') ...[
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
                ] else ...[
                  const PeachSectionHeader(title: '在线作品'),
                  const SizedBox(height: 8),
                  _PersonOnlineWorks(
                    key: ValueKey(
                      'online-${repo.api.server.display}-${person.id}-${person.name}',
                    ),
                    performerName: person.name,
                    selectedActress: _selectedOnlineActress,
                    onActressChanged: (value) {
                      if (_selectedOnlineActress != value) {
                        setState(() => _selectedOnlineActress = value);
                      }
                    },
                    refreshToken: _onlineRefreshToken,
                    knownLibraryAssets: {
                      for (final item in catalog.items)
                        if ((item.code ?? '').trim().isNotEmpty)
                          normalizeWorkCode(item.code!): item.id,
                    },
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

class UpdatesPage extends ConsumerStatefulWidget {
  const UpdatesPage({required this.follow, super.key});
  final bool follow;
  @override
  ConsumerState<UpdatesPage> createState() => _UpdatesState();
}

class _UpdatesState extends ConsumerState<UpdatesPage> {
  final _releaseQuery = TextEditingController();
  String status = 'new', source = '', releaseKeyword = '';
  String selectedPerformer = '';
  int? selectedPerformerEntityId;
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
                    value: false,
                    icon: Icon(Icons.new_releases_outlined, size: 17),
                    label: Text('女优新作'),
                  ),
                  ButtonSegment(
                    value: true,
                    icon: Icon(Icons.rss_feed_rounded, size: 17),
                    label: Text('关注更新'),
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
            child: LoadPane<({Json data, List<FollowedActress> followed})>(
              key: ValueKey((
                status,
                source,
                releaseKeyword,
                selectedPerformer,
                page,
              )),
              load: () async {
                if (widget.follow) {
                  final data = await api.json('/api/follow', {
                    'status': status,
                    'sort': 'new',
                    'limit': '$size',
                    'offset': '${page * size}',
                    if (source.isNotEmpty) 'source': source,
                  });
                  return (data: data, followed: const <FollowedActress>[]);
                }
                final repo = ref.read(repoProvider);
                final savedVersion = ref.read(savedVersionProvider.notifier);
                late Json data;
                var followed = const <FollowedActress>[];
                await Future.wait<void>([
                  api
                      .json('/api/jav/releases', {
                        'page': '${page + 1}',
                        'size': '$size',
                        if (releaseKeyword.isNotEmpty) 'q': releaseKeyword,
                        if (selectedPerformer.isNotEmpty)
                          'performer': selectedPerformer,
                      })
                      .then((value) => data = value),
                  repo
                      .followedActresses()
                      .then((value) => followed = value)
                      .catchError((Object _) => const <FollowedActress>[]),
                ]);
                final pulled = await repo.pullSaved('want');
                if (pulled > 0) savedVersion.state++;
                return (data: data, followed: followed);
              },
              builder: (loaded, refresh) {
                final data = loaded.data;
                final followed = loaded.followed;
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
                                                : selectedPerformer.isNotEmpty
                                                ? '$selectedPerformer · ${data['total'] ?? 0} 部新作'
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
                                          ] else if (selectedPerformer
                                              .isNotEmpty) ...[
                                            const SizedBox(height: 2),
                                            Text(
                                              '已按关注女优筛选，点击「全部」可恢复',
                                              style: Theme.of(
                                                context,
                                              ).textTheme.bodySmall,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    if (!widget.follow &&
                                        selectedPerformer.isNotEmpty) ...[
                                      TextButton(
                                        onPressed: () => setState(() {
                                          selectedPerformer = '';
                                          selectedPerformerEntityId = null;
                                          page = 0;
                                        }),
                                        child: const Text('清除'),
                                      ),
                                      TextButton(
                                        onPressed: () {
                                          final eid = selectedPerformerEntityId;
                                          if (eid != null && eid > 0) {
                                            context.push(
                                              '/person/performer/$eid',
                                            );
                                          } else {
                                            context.push(
                                              route('/person/performer/0', {
                                                'name': selectedPerformer,
                                              }),
                                            );
                                          }
                                        },
                                        child: const Text('主页'),
                                      ),
                                    ],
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
                            if (!widget.follow && followed.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Text(
                                    '已关注女优（${followed.length}）',
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelMedium
                                        ?.copyWith(color: t.inkSecondary),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  children: [
                                    ChoiceChip(
                                      label: const Text('全部'),
                                      selected: selectedPerformer.isEmpty,
                                      onSelected: (_) {
                                        if (selectedPerformer.isEmpty) return;
                                        setState(() {
                                          selectedPerformer = '';
                                          selectedPerformerEntityId = null;
                                          page = 0;
                                        });
                                      },
                                    ),
                                    const SizedBox(width: 8),
                                    for (final actress in followed) ...[
                                      ChoiceChip(
                                        avatar: actress.avatarPath != null
                                            ? ClipOval(
                                                child: SizedBox(
                                                  width: 22,
                                                  height: 22,
                                                  child: PeachImage(
                                                    actress.avatarPath,
                                                    ratio: 1,
                                                    borderRadius: 11,
                                                    showBorder: false,
                                                    placeholderIcon: Icons
                                                        .person_outline_rounded,
                                                  ),
                                                ),
                                              )
                                            : const Icon(
                                                Icons.person_outline_rounded,
                                                size: 16,
                                              ),
                                        label: Text(actress.name),
                                        selected:
                                            selectedPerformer == actress.name,
                                        onSelected: (_) {
                                          final next =
                                              selectedPerformer == actress.name
                                              ? ''
                                              : actress.name;
                                          setState(() {
                                            selectedPerformer = next;
                                            selectedPerformerEntityId =
                                                next.isEmpty
                                                ? null
                                                : actress.entityId;
                                            page = 0;
                                          });
                                        },
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                  ],
                                ),
                              ),
                            ],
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
                      final wantedNormalized = {
                        for (final code in wantedCodes) normalizeWorkCode(code),
                      };
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _MediaRowCard(
                          cover: work.cover,
                          title: work.title.isEmpty ? work.code : work.title,
                          wanted: wantedNormalized.contains(
                            normalizeWorkCode(work.code),
                          ),
                          subtitle: [
                            work.code,
                            work.performers,
                            work.date,
                          ].where((s) => s.isNotEmpty).join(' · '),
                          onTap: () => context.push(
                            route('/work/${Uri.encodeComponent(work.code)}', {
                              if (work.title.isNotEmpty) 'title': work.title,
                              if (work.cover != null && work.cover!.isNotEmpty)
                                'cover': work.cover!,
                              if (work.date.isNotEmpty) 'date': work.date,
                              if (work.studio.isNotEmpty) 'studio': work.studio,
                              if (work.performers.isNotEmpty)
                                'performers': work.performers,
                            }),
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
    this.inLibrary = false,
  });

  final String? cover;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool playable;
  final bool watched;
  final bool wanted;
  final bool inLibrary;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final hasBadge = watched || inLibrary || wanted;
    final badgeIcon = watched
        ? Icons.check_circle_rounded
        : inLibrary
        ? Icons.inventory_2_rounded
        : Icons.favorite_rounded;
    final badgeColor = watched || inLibrary ? t.leaf : t.accent;
    final badgeLabel = watched
        ? '已看'
        : inLibrary
        ? '已入库'
        : '想要';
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
                    if (hasBadge)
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
                                Icon(badgeIcon, size: 10, color: badgeColor),
                                const SizedBox(width: 2),
                                Text(
                                  badgeLabel,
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

class JavWorkDetailPage extends ConsumerStatefulWidget {
  const JavWorkDetailPage({
    required this.code,
    this.fallbackTitle,
    this.fallbackCover,
    this.fallbackDate,
    this.fallbackStudio,
    this.fallbackPerformers,
    super.key,
  });

  final String code;
  final String? fallbackTitle;
  final String? fallbackCover;
  final String? fallbackDate;
  final String? fallbackStudio;
  final String? fallbackPerformers;

  @override
  ConsumerState<JavWorkDetailPage> createState() => _JavWorkDetailPageState();
}

class _JavWorkDetailPageState extends ConsumerState<JavWorkDetailPage> {
  JavWorkDetail? _detail;
  int? _libraryAssetId;
  bool _loadingMeta = true;
  Object? _metaError;
  int _metaGen = 0;

  bool _previewBusy = false;
  String? _previewState;
  String? _previewMessage;
  int _previewGen = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String get _effectiveCode {
    final fromDetail = _detail?.code.trim() ?? '';
    return fromDetail.isNotEmpty ? fromDetail : widget.code.trim();
  }

  String get _effectiveTitle {
    final fromDetail = _detail?.title.trim() ?? '';
    if (fromDetail.isNotEmpty) return fromDetail;
    final fromFallback = widget.fallbackTitle?.trim() ?? '';
    if (fromFallback.isNotEmpty) return fromFallback;
    return _effectiveCode;
  }

  String? get _effectiveCover {
    final fromDetail = sanitizeSameOriginImagePath(_detail?.bestCoverPath);
    if (fromDetail != null) return fromDetail;
    return sanitizeSameOriginImagePath(widget.fallbackCover);
  }

  String get _effectiveDate {
    final fromDetail = _detail?.releaseDate.trim() ?? '';
    return fromDetail.isNotEmpty
        ? fromDetail
        : (widget.fallbackDate?.trim() ?? '');
  }

  String get _effectiveStudio {
    final fromDetail = _detail?.studio.trim() ?? '';
    return fromDetail.isNotEmpty
        ? fromDetail
        : (widget.fallbackStudio?.trim() ?? '');
  }

  List<String> get _fallbackPerformerNames {
    final raw = (_detail?.performers.trim().isNotEmpty == true)
        ? _detail!.performers.trim()
        : (widget.fallbackPerformers?.trim() ?? '');
    if (raw.isEmpty) return const [];
    final seen = <String>{};
    final result = <String>[];
    for (final part in raw.split(RegExp(r'[,，、/]+'))) {
      final name = part.trim();
      if (name.isNotEmpty && seen.add(name)) {
        result.add(name);
      }
    }
    return result;
  }

  Future<void> _load({bool refresh = false}) async {
    final gen = ++_metaGen;
    setState(() {
      _loadingMeta = true;
      _metaError = null;
    });
    final repo = ref.read(repoProvider);
    JavWorkDetail? loadedDetail;
    Object? detailError;
    int? assetId;
    var libraryChecked = false;

    await Future.wait<void>([
      repo
          .javDetail(widget.code, refresh: refresh)
          .then((value) {
            loadedDetail = value;
          })
          .catchError((Object error) {
            detailError = error;
          }),
      repo
          .findLibraryAssetIdByCode(widget.code, bypassCache: refresh)
          .then((value) {
            assetId = value;
            libraryChecked = true;
          })
          .catchError((Object _) {}),
    ]);

    if (assetId == null &&
        loadedDetail != null &&
        normalizeWorkCode(loadedDetail!.code).isNotEmpty &&
        normalizeWorkCode(loadedDetail!.code) !=
            normalizeWorkCode(widget.code)) {
      try {
        assetId = await repo.findLibraryAssetIdByCode(
          loadedDetail!.code,
          bypassCache: refresh,
        );
        libraryChecked = true;
      } catch (_) {}
    }

    if (!mounted || gen != _metaGen) return;
    setState(() {
      if (loadedDetail != null) {
        _detail = loadedDetail;
      }
      if (libraryChecked) {
        _libraryAssetId = assetId;
      }
      _metaError = detailError;
      _loadingMeta = false;
    });
  }

  Future<void> _playPreview() async {
    if (_previewBusy) return;
    final code = _effectiveCode;
    if (code.isEmpty) return;
    final gen = ++_previewGen;
    setState(() {
      _previewBusy = true;
      _previewState = null;
      _previewMessage = null;
    });
    try {
      final result = await ref.read(repoProvider).javPreview(code);
      if (!mounted || gen != _previewGen) return;
      if (result.isReady && isValidPreviewVideoPath(result.videoUrl)) {
        setState(() => _previewBusy = false);
        await context.push(
          route('/play', {
            'preview': result.videoUrl,
            'title': _effectiveTitle,
          }),
        );
        return;
      }
      if (result.isMissing) {
        setState(() {
          _previewBusy = false;
          _previewState = 'missing';
          _previewMessage = result.message.isNotEmpty
              ? result.message
              : '暂无可用预告片';
        });
        return;
      }
      setState(() {
        _previewBusy = false;
        _previewState = 'unavailable';
        _previewMessage = result.message.isNotEmpty
            ? result.message
            : '预告片服务暂不可用，请稍后重试';
      });
    } catch (error) {
      if (!mounted || gen != _previewGen) return;
      setState(() {
        _previewBusy = false;
        _previewState = 'error';
        _previewMessage = errorText(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final detail = _detail;
    final coverPath = _effectiveCover;
    final samplePaths = detail?.sampleImagePaths ?? const <String>[];
    final performerRefs = detail?.performerRefs ?? const <JavDetailPerson>[];
    final fallbackNames = performerRefs.isEmpty
        ? _fallbackPerformerNames
        : const <String>[];
    final tags = detail?.tags ?? const <String>[];
    final director = detail?.director.trim() ?? '';
    final publisher = detail?.publisher.trim() ?? '';
    final durationMinutes = detail?.duration;
    final duration = durationMinutes != null && durationMinutes > 0
        ? '$durationMinutes 分钟'
        : '';
    final rawScore = detail?.score;
    final score = rawScore != null ? rawScore.toStringAsFixed(1) : '';
    final summary = detail?.summary.trim() ?? '';

    return Scaffold(
      appBar: AppBar(
        title: const Text('作品详情'),
        actions: [
          IconButton(
            tooltip: '刷新元数据',
            onPressed: _loadingMeta ? null : () => _load(refresh: true),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _load(refresh: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
          children: [
            GestureDetector(
              onTap: coverPath == null
                  ? null
                  : () => showPeachImagePreview(context, [coverPath], 0),
              child: PeachImage(coverPath, borderRadius: PeachTheme.radiusLg),
            ),
            const SizedBox(height: 16),
            Text(
              _effectiveTitle,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (_effectiveCode.isNotEmpty)
                  PeachMetaChip(_effectiveCode, highlighted: true),
                if (_effectiveDate.isNotEmpty)
                  PeachMetaChip(
                    _effectiveDate,
                    icon: Icons.calendar_today_outlined,
                  ),
                if (duration.isNotEmpty)
                  PeachMetaChip(duration, icon: Icons.schedule_rounded),
                if (_effectiveStudio.isNotEmpty)
                  PeachMetaChip(_effectiveStudio),
                if (score.isNotEmpty)
                  PeachMetaChip(score, icon: Icons.star_outline_rounded),
                if (director.isNotEmpty) PeachMetaChip('导演 · $director'),
                if (publisher.isNotEmpty && publisher != _effectiveStudio)
                  PeachMetaChip('发行 · $publisher'),
              ],
            ),
            if (_loadingMeta) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '正在加载完整元数据…',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ] else if (_metaError != null) ...[
              const SizedBox(height: 12),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: t.surfaceElevated,
                  borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
                  border: Border.all(color: t.border),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 18,
                        color: t.inkSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          errorText(_metaError!),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      TextButton(
                        onPressed: () => _load(refresh: true),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              ),
            ] else if (detail != null &&
                detail.message.isNotEmpty &&
                detail.state != 'ready') ...[
              const SizedBox(height: 12),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: t.surfaceElevated,
                  borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
                  border: Border.all(color: t.border),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Text(
                    detail.message,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                if (_libraryAssetId != null)
                  FilledButton.icon(
                    onPressed: () => context.push('/item/$_libraryAssetId'),
                    icon: const Icon(Icons.play_arrow_rounded, size: 20),
                    label: const Text('已入库 · 打开馆藏'),
                  ),
                FilledButton.tonalIcon(
                  onPressed: _previewBusy ? null : _playPreview,
                  icon: _previewBusy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.smart_display_outlined, size: 20),
                  label: Text(_previewBusy ? '正在获取预告…' : '播放预告'),
                ),
                if (_effectiveCode.isNotEmpty)
                  SavedButton(
                    kind: 'want',
                    id: _effectiveCode,
                    title: _effectiveTitle,
                    label: '想要',
                  ),
              ],
            ),
            if (_previewMessage != null) ...[
              const SizedBox(height: 10),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: t.surfaceElevated,
                  borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
                  border: Border.all(color: t.border),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _previewState == 'missing'
                            ? Icons.videocam_off_outlined
                            : Icons.info_outline_rounded,
                        size: 18,
                        color: t.inkSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _previewMessage!,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      if (_previewState != 'missing')
                        TextButton(
                          onPressed: _previewBusy ? null : _playPreview,
                          child: const Text('重试'),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            if (summary.isNotEmpty) ...[
              const SizedBox(height: 20),
              const PeachSectionHeader(title: '简介'),
              const SizedBox(height: 8),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: t.surfaceElevated,
                  borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
                  border: Border.all(color: t.border),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    summary,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyMedium?.copyWith(height: 1.5),
                  ),
                ),
              ),
            ],
            if (performerRefs.isNotEmpty || fallbackNames.isNotEmpty) ...[
              const SizedBox(height: 20),
              const PeachSectionHeader(title: '出演女优'),
              const SizedBox(height: 8),
              PeachTagWrap(
                key: ValueKey('jav-detail-performers-$_effectiveCode'),
                items: performerRefs.isNotEmpty
                    ? [
                        for (final p in performerRefs)
                          PeachTagItem(
                            p.name,
                            icon: Icons.person_outline_rounded,
                            onTap: () => (p.id != null && p.id! > 0)
                                ? context.push('/person/performer/${p.id}')
                                : context.push(
                                    route('/person/performer/0', {
                                      'name': p.name,
                                    }),
                                  ),
                          ),
                      ]
                    : [
                        for (final name in fallbackNames)
                          PeachTagItem(
                            name,
                            icon: Icons.person_outline_rounded,
                            onTap: () => context.push(
                              route('/person/performer/0', {'name': name}),
                            ),
                          ),
                      ],
              ),
            ],
            if (tags.isNotEmpty) ...[
              const SizedBox(height: 20),
              const PeachSectionHeader(title: '标签'),
              const SizedBox(height: 8),
              PeachTagWrap(
                key: ValueKey('jav-detail-tags-$_effectiveCode'),
                items: [
                  for (final tag in tags)
                    PeachTagItem(
                      tag,
                      onTap: () =>
                          context.push(route('/catalog', {'tag': tag})),
                    ),
                ],
              ),
            ],
            if (samplePaths.isNotEmpty) ...[
              const SizedBox(height: 20),
              PeachSectionHeader(title: '官方样张（${samplePaths.length}）'),
              const SizedBox(height: 10),
              SizedBox(
                height: 112,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: samplePaths.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (context, index) => SizedBox(
                    width: 150,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(PeachTheme.radiusSm),
                      onTap: () =>
                          showPeachImagePreview(context, samplePaths, index),
                      child: PeachImage(
                        samplePaths[index],
                        ratio: null,
                        fit: BoxFit.cover,
                        borderRadius: PeachTheme.radiusSm,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PersonOnlineWorks extends ConsumerStatefulWidget {
  const _PersonOnlineWorks({
    super.key,
    required this.performerName,
    this.selectedActress,
    this.onActressChanged,
    this.refreshToken = 0,
    this.knownLibraryAssets = const {},
  });

  final String performerName;
  final String? selectedActress;
  final ValueChanged<String>? onActressChanged;
  final int refreshToken;
  final Map<String, int> knownLibraryAssets;

  @override
  ConsumerState<_PersonOnlineWorks> createState() => _PersonOnlineWorksState();
}

class _PersonOnlineWorksState extends ConsumerState<_PersonOnlineWorks> {
  final _items = <OnlineCatalogItem>[];
  List<OnlinePerformerOption> _options = const [];
  late String? _selectedActress = widget.selectedActress;
  int _page = 1;
  int _pages = 1;
  int _total = 0;
  bool _busy = false;
  Object? _failure;
  int _catalogGen = 0;
  int _pageGen = 0;
  late final Map<String, int> _libraryAssetIds = {...widget.knownLibraryAssets};

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void didUpdateWidget(covariant _PersonOnlineWorks oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.knownLibraryAssets.isNotEmpty) {
      _libraryAssetIds.addAll(widget.knownLibraryAssets);
    }
    if (widget.selectedActress != null &&
        widget.selectedActress != oldWidget.selectedActress &&
        widget.selectedActress != _selectedActress) {
      _selectedActress = widget.selectedActress;
    }
    if (widget.refreshToken != oldWidget.refreshToken) {
      _load(reset: true);
    }
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && _busy) return;
    final catalogGen = reset ? ++_catalogGen : _catalogGen;
    final pageGen = ++_pageGen;
    final targetPage = reset ? 1 : _page + 1;
    setState(() {
      _busy = true;
      _failure = null;
      if (reset) {
        _items.clear();
        _page = 1;
        _pages = 1;
        _total = 0;
      }
    });
    try {
      final repo = ref.read(repoProvider);
      final result = await repo.onlineCatalog(
        performer: widget.performerName,
        actress: _selectedActress ?? '',
        page: targetPage,
      );
      if (!mounted || catalogGen != _catalogGen || pageGen != _pageGen) return;
      final existingKeys = _items
          .map((item) => item.id.isNotEmpty ? item.id : item.effectiveCode)
          .toSet();
      final added = <OnlineCatalogItem>[];
      for (final item in result.items) {
        final key = item.id.isNotEmpty ? item.id : item.effectiveCode;
        if (key.isEmpty || existingKeys.add(key)) {
          added.add(item);
        }
      }
      setState(() {
        _items.addAll(added);
        _page = result.page;
        _pages = result.pages;
        _total = result.total;
        if (result.performerOptions.isNotEmpty) {
          _options = result.performerOptions;
        }
        if (result.selectedActress.isNotEmpty) {
          _selectedActress = result.selectedActress;
          widget.onActressChanged?.call(result.selectedActress);
        }
        _busy = false;
      });
      final unresolvedCodes = [
        for (final item in added)
          if (item.effectiveCode.isNotEmpty &&
              !_libraryAssetIds.containsKey(
                normalizeWorkCode(item.effectiveCode),
              ))
            item.effectiveCode,
      ];
      if (unresolvedCodes.isNotEmpty) {
        final matched = await repo.libraryAssetIdsByCodes(unresolvedCodes);
        if (mounted && catalogGen == _catalogGen && matched.isNotEmpty) {
          setState(() => _libraryAssetIds.addAll(matched));
        }
      }
    } catch (error) {
      if (mounted && catalogGen == _catalogGen && pageGen == _pageGen) {
        setState(() {
          _failure = error;
          _busy = false;
        });
      }
    }
  }

  void _selectActress(String actressId) {
    if (actressId == _selectedActress) return;
    _selectedActress = actressId;
    widget.onActressChanged?.call(actressId);
    _load(reset: true);
  }

  @override
  Widget build(BuildContext context) {
    final wantedRaw = ref.watch(wantedCodesProvider).value ?? const <String>{};
    final wantedNormalized = {
      for (final code in wantedRaw) normalizeWorkCode(code),
    };
    final hasMore = _page < _pages;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_options.length > 1) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final opt in _options) ...[
                  ChoiceChip(
                    label: Text(opt.displayName),
                    selected: opt.id == _selectedActress,
                    onSelected: (_) => _selectActress(opt.id),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (_items.isEmpty && _busy)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_items.isEmpty && _failure != null)
          FailurePanel(_failure!, () => _load(reset: true))
        else if (_items.isEmpty)
          const PeachEmptyState(icon: Icons.public_outlined, title: '暂无在线作品')
        else ...[
          for (final item in _items) ...[
            Builder(
              builder: (context) {
                final code = item.effectiveCode;
                final norm = normalizeWorkCode(code);
                final libraryAssetId = norm.isEmpty
                    ? null
                    : _libraryAssetIds[norm];
                final isWanted =
                    norm.isNotEmpty && wantedNormalized.contains(norm);
                final subtitle = [
                  code,
                  item.date,
                  item.studioName,
                  if (item.preOrder) '预购',
                  if (libraryAssetId != null && isWanted) '想要',
                ].where((s) => s.isNotEmpty).join(' · ');
                return _MediaRowCard(
                  cover: item.coverUrl,
                  title: item.title.isEmpty ? code : item.title,
                  subtitle: subtitle,
                  inLibrary: libraryAssetId != null,
                  wanted: isWanted,
                  onTap: () {
                    if (libraryAssetId != null) {
                      context.push('/item/$libraryAssetId');
                    } else if (code.isNotEmpty) {
                      context.push(
                        route('/work/${Uri.encodeComponent(code)}', {
                          if (item.title.isNotEmpty) 'title': item.title,
                          if (item.coverUrl != null &&
                              item.coverUrl!.isNotEmpty)
                            'cover': item.coverUrl!,
                          if (item.date.isNotEmpty) 'date': item.date,
                          if (item.studioName.isNotEmpty)
                            'studio': item.studioName,
                          if (item.people.isNotEmpty)
                            'performers': item.people
                                .map((p) => p.name)
                                .join('、'),
                        }),
                      );
                    }
                  },
                );
              },
            ),
            const SizedBox(height: 10),
          ],
          if (_failure != null)
            FailurePanel(_failure!, () => _load(reset: _items.isEmpty))
          else if (hasMore)
            Center(
              child: OutlinedButton(
                onPressed: _busy ? null : () => _load(),
                child: Text(
                  _busy ? '加载中…' : '加载更多（第 $_page / $_pages 页 · 共 $_total 部）',
                ),
              ),
            ),
        ],
      ],
    );
  }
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
