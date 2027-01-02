import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:local_auth/local_auth.dart';
import 'package:drift/drift.dart' show Variable;

import 'data/models.dart';
import 'data/repository.dart';
import 'features/browse.dart';
import 'features/common.dart';
import 'features/gallery_stats.dart';
import 'features/playlists.dart';
import 'features/setup.dart';
import 'features/updates.dart';
import 'platform/player.dart';
import 'theme/peach_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: PeachCine()));
}

final _router = Provider<GoRouter>((ref) {
  final router = GoRouter(
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) {
          final t = context.peach;
          return Scaffold(
            resizeToAvoidBottomInset: false,
            body: shell,
            bottomNavigationBar: DecoratedBox(
              decoration: BoxDecoration(
                color: t.surface,
                border: Border(top: BorderSide(color: t.border)),
              ),
              child: NavigationBar(
                selectedIndex: shell.currentIndex,
                onDestinationSelected: (index) {
                  ref.read(activeTabProvider.notifier).state = index;
                  shell.goBranch(index);
                },
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.home_outlined),
                    selectedIcon: Icon(Icons.home_rounded),
                    label: '首页',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.video_library_outlined),
                    selectedIcon: Icon(Icons.video_library_rounded),
                    label: '媒体库',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.people_outline_rounded),
                    selectedIcon: Icon(Icons.people_rounded),
                    label: '人物',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.dynamic_feed_outlined),
                    selectedIcon: Icon(Icons.dynamic_feed_rounded),
                    label: '动态',
                  ),
                ],
              ),
            ),
          );
        },
        branches: [
          StatefulShellBranch(
            routes: [GoRoute(path: '/', builder: (_, _) => const HomePage())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/library', builder: _catalog)],
          ),
          StatefulShellBranch(
            initialLocation: '/people/performer',
            routes: [
              GoRoute(
                path: '/people/:kind',
                builder: (_, state) => PeoplePage(
                  state.pathParameters['kind']!,
                  key: ValueKey(state.pathParameters['kind']),
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            initialLocation: '/releases',
            routes: [
              GoRoute(
                path: '/releases',
                builder: (_, _) => const UpdatesPage(follow: false),
              ),
              GoRoute(
                path: '/follow',
                builder: (_, _) => const UpdatesPage(follow: true),
              ),
            ],
          ),
        ],
      ),
      GoRoute(path: '/server', builder: (_, _) => const SetupPage()),
      GoRoute(path: '/settings', builder: (_, _) => const SettingsPage()),
      GoRoute(path: '/catalog', builder: _catalog),
      GoRoute(path: '/playlists', builder: (_, _) => const PlaylistsPage()),
      GoRoute(
        path: '/playlist/:id',
        builder: (_, state) =>
            PlaylistDetailPage(int.parse(state.pathParameters['id']!)),
      ),
      GoRoute(path: '/stats', builder: (_, _) => const StatsPage()),
      GoRoute(
        path: '/photo-set',
        builder: (_, state) {
          final q = state.uri.queryParameters;
          return PhotoSetPage(
            setId: int.tryParse(q['id'] ?? ''),
            code: q['code'],
            sampleCount: int.tryParse(q['n'] ?? '') ?? 0,
            title: q['title'] ?? '',
            subtitle: q['subtitle'] ?? '',
          );
        },
      ),
      GoRoute(path: '/history', builder: (_, _) => const _HistoryPage()),
      GoRoute(
        path: '/item/:id',
        builder: (_, state) => ItemPage(int.parse(state.pathParameters['id']!)),
      ),
      GoRoute(
        path: '/person/:kind/:id',
        builder: (_, state) => PersonPage(
          state.pathParameters['kind']!,
          int.parse(state.pathParameters['id']!),
          state.uri.queryParameters['name'] ?? '',
        ),
      ),
      GoRoute(
        path: '/saved/:kind',
        builder: (_, state) => _SavedPage(state.pathParameters['kind']!),
      ),
      GoRoute(
        path: '/work/:code',
        builder: (_, state) {
          final args = state.uri.queryParameters;
          return JavWorkDetailPage(
            code: state.pathParameters['code']!,
            fallbackTitle: args['title'],
            fallbackCover: args['cover'],
            fallbackDate: args['date'],
            fallbackStudio: args['studio'],
            fallbackPerformers: args['performers'],
          );
        },
      ),
      GoRoute(
        path: '/play',
        pageBuilder: (context, state) {
          final args = state.uri.queryParameters;
          final preview = args['preview'];
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: PlayerPage(
              id: int.tryParse(args['id'] ?? '') ?? 0,
              assetId: int.tryParse(args['asset'] ?? ''),
              title: args['title'] ?? '',
              follow: args['follow'] == '1',
              media: int.tryParse(args['media'] ?? ''),
              initial: int.tryParse(args['position'] ?? '') ?? 0,
              initialFullscreen: args['fullscreen'] == '1',
              previewPath: preview,
            ),
          );
        },
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

Widget _catalog(BuildContext context, GoRouterState state) {
  final query = state.uri.queryParameters;
  return CatalogPageView(
    key: ValueKey(state.uri),
    scope: query['scope'],
    scopeKind: query['kind'],
    initialTag: query['tag'],
    search: query['search'] == '1',
  );
}

class PeachCine extends ConsumerStatefulWidget {
  const PeachCine({super.key});
  @override
  ConsumerState<PeachCine> createState() => _PeachCineState();
}

class _PeachCineState extends ConsumerState<PeachCine>
    with WidgetsBindingObserver {
  bool sessionOpened = false;
  // Registered before Router so Back never reaches a hidden player or dialog.
  @override
  Future<bool> didPopRoute() async => locked;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused) &&
        !unlocking &&
        !locked &&
        ref.read(appLockEnabledProvider)) {
      setState(() => locked = true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool loaded = false, locked = false, unlocking = false;
  bool authenticationFailed = false;
  bool restored = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restore();
  }

  Future<void> _restore() async {
    try {
      final db = ref.read(dbProvider);
      final savedTheme = await db.setting('theme');
      final savedLayout = await db.setting('catalog_layout');
      final lock = await db.setting('lock') == 'true';
      final secure = await db.setting('secure') == 'true';
      final privacyNotification =
          await db.setting('privacy_notification') == 'true';
      if (!mounted) return;
      ref.read(appLockEnabledProvider.notifier).state = lock;
      ref.read(themeModeProvider.notifier).state = parseThemeMode(savedTheme);
      ref.read(catalogLayoutProvider.notifier).state =
          CatalogLayout.fromSetting(savedLayout);
      if (secure) await systemChannel.invokeMethod<void>('secure', true);
      if (privacyNotification) {
        await systemChannel.invokeMethod<void>('privacyNotification', true);
      }
      if (mounted) {
        setState(() {
          locked = lock;
          restored = true;
          loaded = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          restored = false;
          loaded = true;
        });
      }
    }
  }

  Future<void> _unlock() async {
    setState(() {
      unlocking = true;
      authenticationFailed = false;
    });
    try {
      final success = await LocalAuthentication().authenticate(
        localizedReason: '验证身份以打开 PeachCine',
        persistAcrossBackgrounding: true,
      );
      if (mounted) {
        setState(() {
          locked = !success;
          authenticationFailed = !success;
        });
      }
    } catch (_) {
      if (mounted) setState(() => authenticationFailed = true);
    } finally {
      if (mounted) setState(() => unlocking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep the privacy curtain up during the settings PIN prompt. Remove it
    // only once authentication and persistence have both succeeded.
    ref.listen<bool>(appLockEnabledProvider, (before, enabled) {
      if (!enabled && locked) {
        setState(() {
          locked = false;
          authenticationFailed = false;
        });
      }
    });
    final connection = ref.watch(connectionProvider);
    final themeMode = ref.watch(themeModeProvider);
    final router = ref.watch(_router);

    if (connection.value == null && sessionOpened) {
      sessionOpened = false;
    }

    if (loaded &&
        restored &&
        (!locked || sessionOpened) &&
        connection.value != null) {
      sessionOpened = true;
      return MaterialApp.router(
        title: 'PeachCine',
        theme: PeachTheme.light,
        darkTheme: PeachTheme.dark,
        themeMode: themeMode,
        debugShowCheckedModeBanner: false,
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        routerConfig: router,
        builder: (_, child) => Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: locked,
              child: ExcludeFocus(excluding: locked, child: child!),
            ),
            if (locked)
              _AppLockScreen(
                unlocking: unlocking,
                failed: authenticationFailed,
                onUnlock: _unlock,
              ),
          ],
        ),
      );
    }

    return MaterialApp(
      title: 'PeachCine',
      theme: PeachTheme.light,
      darkTheme: PeachTheme.dark,
      themeMode: themeMode,
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: !loaded || connection.isLoading
          ? const _BootSplashView()
          : !restored || connection.hasError
          ? Scaffold(
              body: FailurePanel(
                connection.error ?? const PeachFailure('无法读取本机配置'),
                () {
                  ref.invalidate(connectionProvider);
                  _restore();
                },
              ),
            )
          : locked
          ? _AppLockScreen(
              unlocking: unlocking,
              failed: authenticationFailed,
              onUnlock: _unlock,
            )
          : const SetupPage(first: true),
    );
  }
}

class _BootSplashView extends StatelessWidget {
  const _BootSplashView();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const PeachBrandMark(size: 84),
          const SizedBox(height: 20),
          Text('PeachCine', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 18),
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ],
      ),
    ),
  );
}

class _AppLockScreen extends StatelessWidget {
  const _AppLockScreen({
    required this.unlocking,
    required this.failed,
    required this.onUnlock,
  });

  final bool unlocking;
  final bool failed;
  final VoidCallback onUnlock;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        const PeachBrandMark(size: 80),
                        Positioned(
                          right: -6,
                          bottom: -6,
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: t.surfaceElevated,
                              shape: BoxShape.circle,
                              border: Border.all(color: t.border, width: 1.5),
                            ),
                            child: Icon(
                              Icons.lock_rounded,
                              size: 16,
                              color: t.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'PeachCine 已锁定',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '请使用指纹、面容或系统锁屏密码解锁私有片库',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: unlocking ? null : onUnlock,
                        icon: const Icon(Icons.lock_open_rounded),
                        label: Text(unlocking ? '正在验证...' : '验证身份'),
                      ),
                    ),
                    if (failed) ...[
                      const SizedBox(height: 12),
                      Text(
                        '身份验证未通过，请重试',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HistoryPage extends ConsumerStatefulWidget {
  const _HistoryPage();
  @override
  ConsumerState<_HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends ConsumerState<_HistoryPage> {
  int revision = 0;

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('清空本机播放历史？'),
        content: const Text('仅清空历史时间线，不影响续播进度、已看标识和收藏。'),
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
    if (ok == true && mounted) {
      await ref.read(dbProvider).customStatement('DELETE FROM play_history');
      if (mounted) setState(() => revision++);
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(dbProvider);
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(
        title: const Text('本机播放历史'),
        actions: [TextButton(onPressed: _clearAll, child: const Text('清空'))],
      ),
      body: LoadPane(
        key: ValueKey(revision),
        load: () => db.customSelect('''
          SELECT h.asset_id,MAX(h.played_at) AS last_played,
            COALESCE(l.title,t.title) AS title,l.code,
            COALESCE(l.raw_json,d.raw_json) AS raw_json,
            COALESCE(p.position_ms,h.position_ms) AS position,
            COALESCE(p.duration_ms,l.duration_ms,0) AS duration,p.finished
          FROM play_history h
          LEFT JOIN playback_progress p ON p.asset_id=h.asset_id
          LEFT JOIN library_cache l ON l.asset_id=h.asset_id
          LEFT JOIN item_detail_cache d ON d.asset_id=h.asset_id
          LEFT JOIN play_titles t ON t.asset_id=h.asset_id
          GROUP BY h.asset_id ORDER BY last_played DESC
        ''').get(),
        builder: (rows, refresh) => rows.isEmpty
            ? const PeachEmptyState(icon: Icons.history, title: '暂无播放记录')
            : RefreshIndicator(
                onRefresh: refresh,
                child: ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    final id = row.read<int>('asset_id');
                    final when = DateTime.fromMillisecondsSinceEpoch(
                      row.read<int>('last_played'),
                    ).toString().substring(0, 16);
                    final watched = row.readNullable<int>('finished') == 1;
                    final rawJson = row.readNullable<String>('raw_json');
                    final cachedAsset = _decodeCachedAsset(rawJson);
                    final pos = row.read<int>('position');
                    final rawDur = row.read<int>('duration');
                    final dur = rawDur > 0
                        ? rawDur
                        : milliseconds(cachedAsset?.duration);
                    final progress = watched
                        ? '已看完'
                        : dur > 0
                        ? '${playbackTime(pos)} / ${playbackTime(dur)}'
                        : playbackTime(pos);
                    final cover = cachedAsset?.cover(2);
                    final code =
                        row.readNullable<String>('code') ?? cachedAsset?.code;
                    return Material(
                      color: t.surfaceElevated,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          PeachTheme.radiusMd,
                        ),
                        side: BorderSide(color: t.border),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(
                          PeachTheme.radiusMd,
                        ),
                        onTap: () async {
                          await context.push('/item/$id');
                          if (context.mounted) await refresh();
                        },
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 92,
                                child: Stack(
                                  children: [
                                    PeachImage(
                                      cover,
                                      borderRadius: PeachTheme.radiusSm,
                                    ),
                                    if (watched)
                                      Positioned(
                                        left: 4,
                                        top: 4,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: const Color(0xCC110E13),
                                            borderRadius: BorderRadius.circular(
                                              5,
                                            ),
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
                                                  Icons.check_circle_rounded,
                                                  size: 10,
                                                  color: t.leaf,
                                                ),
                                                const SizedBox(width: 2),
                                                const Text(
                                                  '已看',
                                                  style: TextStyle(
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
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      row.readNullable<String>('title') ??
                                          cachedAsset?.title ??
                                          '馆藏作品 #$id',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w500,
                                            height: 1.32,
                                          ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      [
                                        if (code?.isNotEmpty == true) code!,
                                        progress,
                                        when,
                                      ].join(' · '),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: '删除记录',
                                onPressed: () async {
                                  await db.customStatement(
                                    'DELETE FROM play_history WHERE asset_id=?',
                                    [id],
                                  );
                                  if (context.mounted) await refresh();
                                },
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 19,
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
              ),
      ),
    );
  }
}

class _SavedPage extends ConsumerStatefulWidget {
  const _SavedPage(this.kind);
  final String kind;

  @override
  ConsumerState<_SavedPage> createState() => _SavedPageState();
}

class _SavedPageState extends ConsumerState<_SavedPage> {
  final _search = TextEditingController();
  String query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(repoProvider);
    final db = repo.db;
    final t = context.peach;
    final isWant = widget.kind == 'want';
    return Scaffold(
      appBar: AppBar(title: Text(isWant ? '想要' : '稍后再看')),
      body: LoadPane(
        load: () async {
          final pulled = await repo.pullSaved(widget.kind);
          if (pulled > 0 && isWant) {
            ref.read(savedVersionProvider.notifier).state++;
          }
          return isWant
              ? db
                    .customSelect(
                      'SELECT work_key,title,NULL AS code,NULL AS duration_ms,NULL AS raw_json,0 AS finished FROM saved_works WHERE kind=? ORDER BY rowid DESC',
                      variables: [Variable(widget.kind)],
                    )
                    .get()
              : db
                    .customSelect(
                      '''
                      SELECT s.work_key,COALESCE(l.title,s.title) AS title,
                        l.code,l.duration_ms,
                        COALESCE(l.raw_json,d.raw_json) AS raw_json,
                        COALESCE(p.finished,0) AS finished
                      FROM saved_works s
                      LEFT JOIN library_cache l ON CAST(l.asset_id AS TEXT)=s.work_key
                      LEFT JOIN item_detail_cache d ON CAST(d.asset_id AS TEXT)=s.work_key
                      LEFT JOIN playback_progress p ON CAST(p.asset_id AS TEXT)=s.work_key
                      WHERE s.kind=? ORDER BY s.rowid DESC
                      ''',
                      variables: [Variable(widget.kind)],
                    )
                    .get();
        },
        builder: (rows, refresh) {
          if (rows.isEmpty) {
            return RefreshIndicator(
              onRefresh: refresh,
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight,
                    ),
                    child: Center(
                      child: PeachEmptyState(
                        icon: isWant
                            ? Icons.favorite_outline_rounded
                            : Icons.bookmark_border_rounded,
                        title: isWant ? '还没有加入「想要」的作品' : '还没有加入「稍后再看」的作品',
                        subtitle: isWant
                            ? '在新片详情页点击收藏，开启 Peach 同步后自动与服务端互通'
                            : '在作品详情页点击加入稍后再看，随时继续观影',
                      ),
                    ),
                  ),
                ),
              ),
            );
          }
          final filtered = query.isEmpty
              ? rows
              : rows.where((row) {
                  final title = row.read<String>('title').toLowerCase();
                  final key = row.read<String>('work_key').toLowerCase();
                  final cachedAsset = _decodeCachedAsset(
                    row.readNullable<String>('raw_json'),
                  );
                  final code =
                      (row.readNullable<String>('code') ??
                              cachedAsset?.code ??
                              '')
                          .toLowerCase();
                  return title.contains(query) ||
                      key.contains(query) ||
                      code.contains(query);
                }).toList();
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: TextField(
                  controller: _search,
                  onChanged: (value) =>
                      setState(() => query = value.trim().toLowerCase()),
                  decoration: InputDecoration(
                    hintText: '筛选标题或番号',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _search.text.isNotEmpty
                        ? IconButton(
                            tooltip: '清除搜索',
                            onPressed: () {
                              _search.clear();
                              setState(() => query = '');
                            },
                            icon: const Icon(Icons.close_rounded, size: 20),
                          )
                        : null,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(
                        PeachTheme.radiusPill,
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? LayoutBuilder(
                        builder: (context, constraints) =>
                            SingleChildScrollView(
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: constraints.maxHeight,
                                ),
                                child: const Center(
                                  child: PeachEmptyState(
                                    icon: Icons.search_off_rounded,
                                    title: '没有匹配的收藏',
                                  ),
                                ),
                              ),
                            ),
                      )
                    : RefreshIndicator(
                        onRefresh: refresh,
                        child: ListView.separated(
                          physics: const AlwaysScrollableScrollPhysics(),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final row = filtered[index];
                            final workKey = row.read<String>('work_key');
                            final title = row.read<String>('title');
                            final cachedAsset = _decodeCachedAsset(
                              row.readNullable<String>('raw_json'),
                            );
                            final code =
                                row.readNullable<String>('code') ??
                                cachedAsset?.code;
                            final rawDurationMs =
                                row.readNullable<int>('duration_ms') ?? 0;
                            final durationMs = rawDurationMs > 0
                                ? rawDurationMs
                                : milliseconds(cachedAsset?.duration);
                            final watched = row.read<int>('finished') == 1;
                            final cover = isWant
                                ? (workKey.isEmpty
                                      ? null
                                      : Uri(
                                          path: '/cover',
                                          queryParameters: {
                                            'code': workKey,
                                            'thumb': '2',
                                          },
                                        ).toString())
                                : cachedAsset?.cover(2);
                            final subtitle = [
                              if (isWant && workKey.isNotEmpty) workKey,
                              if (!isWant && code?.isNotEmpty == true) code!,
                              if (durationMs > 0) playbackTime(durationMs),
                            ].join(' · ');
                            return Material(
                              color: t.surfaceElevated,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  PeachTheme.radiusMd,
                                ),
                                side: BorderSide(color: t.border),
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(
                                  PeachTheme.radiusMd,
                                ),
                                onTap: isWant
                                    ? (workKey.isEmpty
                                          ? null
                                          : () async {
                                              await context.push(
                                                route(
                                                  '/work/${Uri.encodeComponent(workKey)}',
                                                  {
                                                    if (title.isNotEmpty)
                                                      'title': title,
                                                  },
                                                ),
                                              );
                                              if (context.mounted) {
                                                await refresh();
                                              }
                                            })
                                    : () async {
                                        await context.push('/item/$workKey');
                                        if (context.mounted) await refresh();
                                      },
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    10,
                                    10,
                                    4,
                                    10,
                                  ),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: 92,
                                        child: Stack(
                                          children: [
                                            PeachImage(
                                              cover,
                                              borderRadius: PeachTheme.radiusSm,
                                            ),
                                            if (watched)
                                              Positioned(
                                                left: 4,
                                                top: 4,
                                                child: DecoratedBox(
                                                  decoration: BoxDecoration(
                                                    color: const Color(
                                                      0xCC110E13,
                                                    ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          5,
                                                        ),
                                                  ),
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 4,
                                                          vertical: 1.5,
                                                        ),
                                                    child: Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        Icon(
                                                          Icons
                                                              .check_circle_rounded,
                                                          size: 10,
                                                          color: t.leaf,
                                                        ),
                                                        const SizedBox(
                                                          width: 2,
                                                        ),
                                                        const Text(
                                                          '已看',
                                                          style: TextStyle(
                                                            color: Colors.white,
                                                            fontSize: 10,
                                                            fontWeight:
                                                                FontWeight.w600,
                                                          ),
                                                        ),
                                                      ],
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
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              title,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodyMedium
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w500,
                                                    height: 1.32,
                                                  ),
                                            ),
                                            if (subtitle.isNotEmpty) ...[
                                              const SizedBox(height: 4),
                                              Text(
                                                subtitle,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodySmall
                                                    ?.copyWith(
                                                      fontFeatures: const [
                                                        FontFeature.tabularFigures(),
                                                      ],
                                                    ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '从列表移除',
                                        onPressed: () async {
                                          final savedVersion = ref.read(
                                            savedVersionProvider.notifier,
                                          );
                                          await repo.removeSaved(
                                            widget.kind,
                                            workKey,
                                          );
                                          savedVersion.state++;
                                          if (context.mounted) {
                                            await refresh();
                                          }
                                        },
                                        icon: Icon(
                                          Icons.bookmark_remove_outlined,
                                          color: t.inkSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

Asset? _decodeCachedAsset(String? rawJson) {
  if (rawJson == null || rawJson.isEmpty) return null;
  try {
    return Asset.fromJson(object(jsonDecode(rawJson)));
  } catch (_) {
    return null;
  }
}
