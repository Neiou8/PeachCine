import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:local_auth/local_auth.dart';

import '../core/app_updater.dart';
import '../core/server.dart';
import '../data/models.dart';
import '../data/repository.dart';
import '../platform/player.dart';
import '../theme/peach_theme.dart';
import 'common.dart';

const systemChannel = MethodChannel('app.peachcine.android/system');

final appUpdaterProvider = Provider<AppUpdater>((ref) {
  final updater = AppUpdater();
  ref.onDispose(updater.close);
  return updater;
});

class SetupPage extends ConsumerStatefulWidget {
  const SetupPage({this.first = false, super.key});
  final bool first;
  @override
  ConsumerState<SetupPage> createState() => _SetupState();
}

class _SetupState extends ConsumerState<SetupPage> {
  late final address = TextEditingController(
    text: ref.read(connectionProvider).value?.server.display ?? '',
  );
  final token = TextEditingController();
  bool tested = false, busy = false, ok = false;
  String? message;

  @override
  void dispose() {
    address.dispose();
    token.dispose();
    super.dispose();
  }

  Future<void> submit({required bool save}) async {
    setState(() {
      busy = true;
      message = null;
      ok = false;
    });
    try {
      final server = ServerAddress.parse(address.text);
      final connection = ref.read(connectionProvider.notifier);
      final credential = token.text.trim();
      if (save) {
        if (credential.isEmpty) {
          throw const FormatException('请输入 Peach 访问口令或 API Token');
        }
        await connection.save(server, credential);
        if (mounted && !widget.first) context.go('/');
        return;
      }
      final authenticated = await connection.test(server, credential);
      if (mounted) {
        setState(() {
          tested = true;
          ok = authenticated;
          message = authenticated
              ? '连接成功，可以保存进入片库'
              : '服务器可访问，请输入 Peach 访问口令或 API Token';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (error is PeachFailure && error.status == 401) tested = true;
          ok = false;
          message = error is FormatException ? error.message : errorText(error);
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(title: Text(widget.first ? '连接服务器' : '服务器与 Token')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
              children: [
                Column(
                  children: [
                    const PeachBrandMark(size: 76),
                    const SizedBox(height: 16),
                    Text(
                      widget.first ? '欢迎使用 PeachCine' : 'Peach 服务器配置',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '支持局域网/VPN 私有 IPv4（HTTP）或反代域名（HTTPS）直连你的 Peach 媒体库',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.surfaceElevated,
                    borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                    border: Border.all(color: t.border),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: address,
                          enabled: !busy,
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.next,
                          onChanged: (_) => setState(() {
                            tested = false;
                            message = null;
                            ok = false;
                          }),
                          decoration: const InputDecoration(
                            labelText: '服务器地址',
                            hintText:
                                '192.168.0.2:8900 或 https://peach.example.com',
                            prefixIcon: Icon(Icons.dns_outlined),
                          ),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: busy ? null : () => submit(save: false),
                          icon: const Icon(Icons.wifi_find_rounded, size: 19),
                          label: const Text('测试连接'),
                        ),
                        if (tested || !widget.first) ...[
                          const SizedBox(height: 16),
                          const Divider(),
                          const SizedBox(height: 16),
                          TextField(
                            controller: token,
                            enabled: !busy,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) =>
                                busy ? null : submit(save: true),
                            decoration: const InputDecoration(
                              labelText: 'Peach 访问口令或 API Token',
                              prefixIcon: Icon(Icons.key_outlined),
                            ),
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: busy ? null : () => submit(save: true),
                            child: Text(widget.first ? '保存并进入首页' : '保存更改'),
                          ),
                        ],
                        if (busy) ...[
                          const SizedBox(height: 14),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: const LinearProgressIndicator(minHeight: 3),
                          ),
                        ],
                        if (message != null) ...[
                          const SizedBox(height: 14),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: ok ? t.leafSoft : t.accentSoft,
                              borderRadius: BorderRadius.circular(
                                PeachTheme.radiusSm,
                              ),
                              border: Border.all(
                                color: (ok ? t.leaf : t.accent).withValues(
                                  alpha: 0.35,
                                ),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    ok
                                        ? Icons.check_circle_outline_rounded
                                        : Icons.info_outline_rounded,
                                    size: 18,
                                    color: ok ? t.leaf : t.accentText,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      message!,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: ok ? t.leaf : t.accentText,
                                            fontWeight: FontWeight.w500,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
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

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  static const _repoUrl = 'https://github.com/Neiou8/PeachCine';
  static const _issuesUrl = 'https://github.com/Neiou8/PeachCine/issues';
  static const _settingKeys = [
    'seek_step',
    'codec',
    'background',
    'lock',
    'secure',
    'privacy_notification',
    'theme',
    'peach_sync',
    'last_sync_at',
    'alt_server_url',
    'sync_readonly_paused',
  ];

  String? _appVersion;
  String? _buildNumber;
  bool _loadingAppVersion = true;
  bool syncing = false;
  bool _switchingEndpoint = false;
  final Set<String> _busyKeys = {};
  Map<String, String?>? _settings;
  int _cacheBytes = 0;
  Object? _loadError;
  bool _loading = true;
  int _loadGeneration = 0;
  ServerVersionInfo? _serverVersion;
  bool _loadingServerVersion = false;
  Object? _serverVersionError;
  int _serverVersionGen = 0;
  AppUpdateCheckResult? _appUpdateResult;
  bool _checkingAppUpdate = false;
  String? _appUpdateError;
  int _appUpdateGen = 0;

  @override
  void initState() {
    super.initState();
    _loadAppVersion();
    _reload(showSpinner: true);
    _loadServerVersion();
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await systemChannel.invokeMapMethod<String, dynamic>(
        'getAppVersion',
      );
      if (!mounted) return;
      final v = '${info?['version'] ?? ''}'.trim();
      final b = '${info?['build'] ?? ''}'.trim();
      setState(() {
        _loadingAppVersion = false;
        if (v.isNotEmpty) {
          _appVersion = v;
          if (b.isNotEmpty) _buildNumber = b;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingAppVersion = false);
    }
  }

  Future<void> _checkAppUpdate() async {
    final currentVersion = _appVersion;
    if (_checkingAppUpdate || _loadingAppVersion || currentVersion == null) {
      return;
    }
    final gen = ++_appUpdateGen;
    setState(() {
      _checkingAppUpdate = true;
      _appUpdateError = null;
    });
    try {
      final result = await ref
          .read(appUpdaterProvider)
          .checkLatest(currentVersion);
      if (!mounted || gen != _appUpdateGen) return;
      setState(() {
        _appUpdateResult = result;
        _checkingAppUpdate = false;
      });
      if (result.hasUpdate && result.release != null) {
        await _showUpdateSheet(result.release!);
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('当前已是最新版本（v$currentVersion）')));
      }
    } catch (error) {
      if (!mounted || gen != _appUpdateGen) return;
      final msg = error is AppUpdateException ? error.message : '检查更新失败，请稍后重试';
      setState(() {
        _appUpdateError = msg;
        _checkingAppUpdate = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Future<void> _showUpdateSheet(AppReleaseInfo release) async {
    final currentVersion = _appVersion;
    if (!mounted || currentVersion == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _AppUpdateSheet(
        currentVersion: currentVersion,
        release: release,
        updater: ref.read(appUpdaterProvider),
        onOpenBrowser: () => _openExternalUrl(release.htmlUrl),
      ),
    );
  }

  Future<void> _editAlternateServer(String currentAlt) async {
    final addrController = TextEditingController(text: currentAlt);
    final tokenController = TextEditingController();
    var hasSavedToken = false;
    if (currentAlt.isNotEmpty) {
      try {
        hasSavedToken = await ref
            .read(connectionProvider.notifier)
            .hasAlternateToken(ServerAddress.parse(currentAlt));
      } catch (_) {}
    }
    if (!mounted) {
      addrController.dispose();
      tokenController.dispose();
      return;
    }
    String? err;
    var saving = false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('备用地址（内外网切换）'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '为备用地址单独填写访问 Token（绝不复用当前连接凭据），切换后会默认暂停同步。留空地址并保存可清除。',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: addrController,
                enabled: !saving,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: '备用服务器地址',
                  hintText: 'https://peach.example.com 或 192.168.0.2:8900',
                  errorText: err,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: tokenController,
                enabled: !saving,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: '备用地址 Token',
                  hintText: hasSavedToken
                      ? '已保存，留空则沿用已存 Token'
                      : '输入备用地址的访问 Token',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      final raw = addrController.text.trim();
                      final altToken = tokenController.text.trim();
                      setDialogState(() {
                        saving = true;
                        err = null;
                      });
                      try {
                        final parsed = raw.isEmpty
                            ? null
                            : ServerAddress.parse(raw);
                        await ref
                            .read(connectionProvider.notifier)
                            .saveAlternateServer(parsed, token: altToken);
                        if (ctx.mounted) Navigator.of(ctx).pop(true);
                      } catch (error) {
                        setDialogState(() {
                          saving = false;
                          err = error is FormatException
                              ? error.message
                              : errorText(error);
                        });
                      }
                    },
              child: Text(saving ? '验证中…' : '保存'),
            ),
          ],
        ),
      ),
    );
    addrController.dispose();
    tokenController.dispose();
    if (saved == true && mounted) {
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已更新备用地址')));
      }
    }
  }

  Future<void> _switchToAlternateServer() async {
    if (_switchingEndpoint) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('切换到备用地址？'),
        content: const Text(
          '切换后将使用备用地址的独立凭据连接，并暂停观影同步、清空当前连接的本机缓存、播放记录与待同步队列。确定切换吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认切换'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _switchingEndpoint = true);
    try {
      final switched = await ref
          .read(connectionProvider.notifier)
          .switchToAlternateServer();
      if (!mounted) return;
      await _reload();
      _loadServerVersion();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('已切换到 ${switched.display}')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(errorText(error))));
      }
    } finally {
      if (mounted) setState(() => _switchingEndpoint = false);
    }
  }

  Future<void> _loadServerVersion() async {
    final gen = ++_serverVersionGen;
    if (mounted) {
      setState(() {
        _loadingServerVersion = true;
        _serverVersionError = null;
      });
    }
    try {
      final info = await ref.read(repoProvider).fetchServerVersion();
      if (!mounted || gen != _serverVersionGen) return;
      setState(() {
        _serverVersion = info;
        _serverVersionError = null;
        _loadingServerVersion = false;
      });
    } catch (error) {
      if (!mounted || gen != _serverVersionGen) return;
      setState(() {
        _serverVersionError = error;
        _loadingServerVersion = false;
      });
    }
  }

  Future<void> _reload({bool showSpinner = false}) async {
    final gen = ++_loadGeneration;
    if (showSpinner && mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final db = ref.read(dbProvider);
      final repo = ref.read(repoProvider);
      final values = <String, String?>{
        for (final key in _settingKeys) key: await db.setting(key),
      };
      final cacheBytes = await repo.totalCacheBytes(
        decodedImageBytes: PaintingBinding.instance.imageCache.currentSizeBytes,
      );
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _settings = values;
        _cacheBytes = cacheBytes;
        _loadError = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        if (_settings == null) _loadError = error;
        _loading = false;
      });
    }
  }

  Future<void> _confirmDisconnectServer() async {
    if (_busyKeys.contains('disconnect') || _switchingEndpoint) return;
    var clearLocalData = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('退出当前服务器'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('断开后将清除当前服务器的登录凭据并暂停双向同步，需要重新输入服务器地址与 Token 才能进入片库。'),
              const SizedBox(height: 12),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('同时清除本机缓存、观影历史与备用地址'),
                subtitle: const Text('若将设备交给他人或更换不同服务器，建议勾选'),
                value: clearLocalData,
                onChanged: (value) =>
                    setDialogState(() => clearLocalData = value ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error,
                foregroundColor: Theme.of(dialogContext).colorScheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('确认退出'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busyKeys.add('disconnect'));
    try {
      await ref
          .read(connectionProvider.notifier)
          .disconnect(clearLocalData: clearLocalData);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(errorText(error))));
      }
    } finally {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      if (mounted) setState(() => _busyKeys.remove('disconnect'));
    }
  }

  Future<void> _openExternalUrl(String url) async {
    var opened = false;
    try {
      opened = await systemChannel.invokeMethod<bool>('openUrl', url) == true;
    } catch (_) {
      opened = false;
    }
    if (opened || !mounted) return;
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: url));
      copied = true;
    } catch (_) {}
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(copied ? '无法打开浏览器，已复制链接' : '无法打开浏览器，请手动访问项目主页')),
    );
  }

  String _formatSyncTime(String? raw) {
    final ms = int.tryParse(raw ?? '');
    if (ms == null || ms <= 0) return '将本机记录与 NAS 端 Peach 合并，离线或只读时自动保留在本机';
    final formatted = DateTime.fromMillisecondsSinceEpoch(
      ms,
    ).toString().substring(0, 16);
    return '上次同步：$formatted';
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(dbProvider);
    final themeMode = ref.watch(themeModeProvider);
    final loadedSettings = _settings;

    Widget body;
    if (_loading && loadedSettings == null) {
      body = const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        ),
      );
    } else if (_loadError != null && loadedSettings == null) {
      body = FailurePanel(_loadError!, () => _reload(showSpinner: true));
    } else {
      final settings = loadedSettings ?? const <String, String?>{};
      final cacheBytes = _cacheBytes;
      Future<void> set(String name, String value) async {
        _loadGeneration++;
        setState(() {
          _busyKeys.add(name);
          _settings = {...?_settings, name: value};
        });
        try {
          await db.setSetting(name, value);
        } finally {
          if (mounted) {
            setState(() => _busyKeys.remove(name));
            await _reload();
          }
        }
      }

      final seekStep = parseSeekStepSeconds(settings['seek_step']);

      body = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _SettingsGroup(
                title: '外观与主题',
                children: [
                  Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '主题模式',
                              style: Theme.of(context).textTheme.bodyLarge
                                  ?.copyWith(fontWeight: FontWeight.w500),
                            ),
                            Text(
                              themeModeLabel(themeMode),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<ThemeMode>(
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment(
                                value: ThemeMode.system,
                                icon: Icon(
                                  Icons.brightness_auto_rounded,
                                  size: 17,
                                ),
                                label: Text('系统', maxLines: 1, softWrap: false),
                              ),
                              ButtonSegment(
                                value: ThemeMode.light,
                                icon: Icon(Icons.light_mode_rounded, size: 17),
                                label: Text('浅色', maxLines: 1, softWrap: false),
                              ),
                              ButtonSegment(
                                value: ThemeMode.dark,
                                icon: Icon(Icons.dark_mode_rounded, size: 17),
                                label: Text('深色', maxLines: 1, softWrap: false),
                              ),
                            ],
                            selected: {themeMode},
                            onSelectionChanged: (selection) async {
                              final next = selection.single;
                              ref.read(themeModeProvider.notifier).state = next;
                              await db.setSetting(
                                'theme',
                                encodeThemeMode(next),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              _SettingsGroup(
                title: '连接与播放',
                children: [
                  Builder(
                    builder: (context) {
                      final server = ref.watch(repoProvider).api.server;
                      final modeLabel = server.isHttps
                          ? 'HTTPS 加密'
                          : 'HTTP 局域网';
                      return ListTile(
                        leading: Icon(
                          server.isHttps
                              ? Icons.lock_outline_rounded
                              : Icons.dns_outlined,
                        ),
                        title: const Text('服务器与 Token'),
                        subtitle: Text('$modeLabel · ${server.display}'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => context.push('/server'),
                      );
                    },
                  ),
                  const Divider(indent: 52),
                  Builder(
                    builder: (context) {
                      final altRaw = (settings['alt_server_url'] ?? '').trim();
                      ServerAddress? altAddr;
                      if (altRaw.isNotEmpty) {
                        try {
                          altAddr = ServerAddress.parse(altRaw);
                        } catch (_) {}
                      }
                      return ListTile(
                        leading: const Icon(Icons.swap_horiz_rounded),
                        title: const Text('备用地址（内外网切换）'),
                        subtitle: Text(
                          altAddr == null
                              ? '未配置，可添加外网 HTTPS 或局域网备用入口'
                              : '${altAddr.isHttps ? 'HTTPS' : 'HTTP'} · ${altAddr.display}',
                        ),
                        trailing: altAddr == null
                            ? const Icon(Icons.chevron_right_rounded)
                            : FilledButton.tonal(
                                onPressed: _switchingEndpoint
                                    ? null
                                    : _switchToAlternateServer,
                                child: _switchingEndpoint
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Text('切换'),
                              ),
                        onTap: _switchingEndpoint
                            ? null
                            : () => _editAlternateServer(
                                altAddr?.display ?? altRaw,
                              ),
                      );
                    },
                  ),
                  const Divider(indent: 52),
                  ListTile(
                    leading: Icon(
                      Icons.logout_rounded,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(
                      '退出当前服务器',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    subtitle: const Text('断开连接并清除当前登录凭据，返回连接配置页'),
                    trailing: _busyKeys.contains('disconnect')
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.chevron_right_rounded),
                    onTap:
                        _busyKeys.contains('disconnect') || _switchingEndpoint
                        ? null
                        : _confirmDisconnectServer,
                  ),
                  const Divider(indent: 52),
                  ListTile(
                    leading: const Icon(Icons.system_update_alt_rounded),
                    title: const Text('Peach 服务器版本'),
                    subtitle: Text(
                      _loadingServerVersion && _serverVersion == null
                          ? '正在读取服务端版本与更新状态…'
                          : _serverVersion != null &&
                                _serverVersionError != null
                          ? '当前 v${_serverVersion!.currentVersion} · 刷新更新状态失败，点击重试'
                          : _serverVersion != null
                          ? switch (_serverVersion!.updateState) {
                              'available' when _serverVersion!.hasUpdate =>
                                '当前 v${_serverVersion!.currentVersion} · 发现新版本 v${_serverVersion!.latestVersion}',
                              'pending'
                                  when _serverVersion!.latestVersion != null =>
                                '当前 v${_serverVersion!.currentVersion} · 新版本 v${_serverVersion!.latestVersion} 构建中',
                              'current' =>
                                '当前 v${_serverVersion!.currentVersion} · 已是最新版本',
                              'ahead' =>
                                '当前 v${_serverVersion!.currentVersion} · 领先正式版',
                              _ =>
                                '当前 v${_serverVersion!.currentVersion} · 服务端暂未检出更新状态（点此刷新）',
                            }
                          : _serverVersionError != null
                          ? '暂时无法获取服务器版本，点击重试'
                          : '点击检查服务器版本',
                    ),
                    trailing: _loadingServerVersion
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : _serverVersionError != null
                        ? const Icon(Icons.refresh_rounded, size: 20)
                        : _serverVersion != null
                        ? _serverVersion!.hasUpdate
                              ? const PeachMetaChip('有更新', highlighted: true)
                              : _serverVersion!.updateState == 'current'
                              ? const PeachMetaChip('最新', positive: true)
                              : PeachMetaChip(
                                  'v${_serverVersion!.currentVersion}',
                                )
                        : const Icon(Icons.refresh_rounded, size: 20),
                    onTap: _loadingServerVersion ? null : _loadServerVersion,
                  ),
                  const Divider(indent: 16),
                  Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '快进 / 快退步长',
                              style: Theme.of(context).textTheme.bodyLarge
                                  ?.copyWith(fontWeight: FontWeight.w500),
                            ),
                            Text(
                              '$seekStep 秒',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<int>(
                            showSelectedIcon: false,
                            segments: [
                              for (final step in seekStepOptions)
                                ButtonSegment(
                                  value: step,
                                  label: Text(
                                    '${step}s',
                                    maxLines: 1,
                                    softWrap: false,
                                  ),
                                ),
                            ],
                            selected: {seekStep},
                            onSelectionChanged: (selection) =>
                                set('seek_step', '${selection.single}'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '双击画面左右两侧或点击快进/快退按钮时的跳转时长',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  const Divider(indent: 16),
                  SwitchListTile(
                    secondary: const Icon(Icons.developer_board_outlined),
                    title: const Text('显示解码器信息'),
                    value: settings['codec'] == 'true',
                    onChanged: (value) => set('codec', '$value'),
                  ),
                  const Divider(indent: 52),
                  SwitchListTile(
                    secondary: const Icon(Icons.headphones_outlined),
                    title: const Text('后台播放'),
                    subtitle: const Text('切到后台或锁屏时保持音频继续播放'),
                    value: settings['background'] == 'true',
                    onChanged: (value) => set('background', '$value'),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              _SettingsGroup(
                title: '隐私与安全',
                children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.lock_outline_rounded),
                    title: const Text('应用锁'),
                    subtitle: const Text('启动及从后台返回时验证指纹、面容或系统密码'),
                    value: settings['lock'] == 'true',
                    onChanged: _busyKeys.contains('lock')
                        ? null
                        : (value) async {
                            _loadGeneration++;
                            setState(() => _busyKeys.add('lock'));
                            try {
                              final ok = await LocalAuthentication()
                                  .authenticate(
                                    localizedReason: '验证身份以更改应用锁设置',
                                  );
                              if (ok && context.mounted) {
                                _loadGeneration++;
                                setState(() {
                                  _settings = {...?_settings, 'lock': '$value'};
                                });
                                await db.setSetting('lock', '$value');
                                if (!context.mounted) return;
                                ref
                                        .read(appLockEnabledProvider.notifier)
                                        .state =
                                    value;
                              }
                            } catch (_) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('请先配置系统锁屏密码、指纹或面容'),
                                  ),
                                );
                              }
                            } finally {
                              if (mounted) {
                                setState(() => _busyKeys.remove('lock'));
                                await _reload();
                              }
                            }
                          },
                  ),
                  const Divider(indent: 52),
                  SwitchListTile(
                    secondary: const Icon(Icons.screenshot_monitor_outlined),
                    title: const Text('禁止截屏'),
                    subtitle: const Text('防止系统截屏与多任务预览泄露画面'),
                    value: settings['secure'] == 'true',
                    onChanged: _busyKeys.contains('secure')
                        ? null
                        : (value) async {
                            _loadGeneration++;
                            setState(() {
                              _busyKeys.add('secure');
                              _settings = {...?_settings, 'secure': '$value'};
                            });
                            try {
                              await systemChannel.invokeMethod<void>(
                                'secure',
                                value,
                              );
                              await db.setSetting('secure', '$value');
                            } finally {
                              if (mounted) {
                                setState(() => _busyKeys.remove('secure'));
                                await _reload();
                              }
                            }
                          },
                  ),
                  const Divider(indent: 52),
                  SwitchListTile(
                    secondary: const Icon(Icons.notifications_off_outlined),
                    title: const Text('通知栏信息脱敏'),
                    subtitle: const Text('播放时在锁屏与下拉通知栏隐藏真实作品标题'),
                    value: settings['privacy_notification'] == 'true',
                    onChanged: _busyKeys.contains('privacy_notification')
                        ? null
                        : (value) async {
                            _loadGeneration++;
                            setState(() {
                              _busyKeys.add('privacy_notification');
                              _settings = {
                                ...?_settings,
                                'privacy_notification': '$value',
                              };
                            });
                            try {
                              await systemChannel.invokeMethod<void>(
                                'privacyNotification',
                                value,
                              );
                              await db.setSetting(
                                'privacy_notification',
                                '$value',
                              );
                            } finally {
                              if (mounted) {
                                setState(
                                  () =>
                                      _busyKeys.remove('privacy_notification'),
                                );
                                await _reload();
                              }
                            }
                          },
                  ),
                ],
              ),
              const SizedBox(height: 18),
              _SettingsGroup(
                title: 'Peach 同步与列表',
                children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.sync_rounded),
                    title: const Text('同步观影记录到 Peach'),
                    subtitle: const Text(
                      '双向同步续播进度、历史、已看、高潮次数、稍后再看与想要；首页与媒体库下拉时也会静默同步',
                    ),
                    value: settings['peach_sync'] == 'true',
                    onChanged: _busyKeys.contains('peach_sync')
                        ? null
                        : (value) async {
                            _loadGeneration++;
                            setState(() {
                              _busyKeys.add('peach_sync');
                              _settings = {
                                ...?_settings,
                                'peach_sync': '$value',
                              };
                            });
                            try {
                              await ref
                                  .read(repoProvider)
                                  .setSyncEnabled(value);
                            } finally {
                              if (mounted) {
                                setState(() => _busyKeys.remove('peach_sync'));
                                await _reload();
                              }
                            }
                          },
                  ),
                  const Divider(indent: 52),
                  ListTile(
                    leading: syncing
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : const Icon(Icons.cloud_sync_outlined),
                    title: const Text('立即双向同步'),
                    subtitle: Text(
                      (settings['sync_readonly_paused'] == 'true' ||
                              ref.watch(repoProvider).serverReadOnly)
                          ? '服务端只读已暂停自动写入 · 点击重试恢复'
                          : _formatSyncTime(settings['last_sync_at']),
                    ),
                    enabled: !syncing && settings['peach_sync'] == 'true',
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () async {
                      final repo = ref.read(repoProvider);
                      final watchedVersion = ref.read(
                        watchedVersionProvider.notifier,
                      );
                      final savedVersion = ref.read(
                        savedVersionProvider.notifier,
                      );
                      final watchStatsVersion = ref.read(
                        watchStatsVersionProvider.notifier,
                      );
                      setState(() => syncing = true);
                      try {
                        final report = await repo.syncWithPeach();
                        watchedVersion.state++;
                        savedVersion.state++;
                        watchStatsVersion.state++;
                        if (mounted) await _reload();
                        if (context.mounted) {
                          final message = report.readOnly
                              ? 'Peach 当前为只读模式：已拉取 ${report.pulledTotal} 项，本机修改保留在本机'
                              : report.failedWrites > 0
                              ? '同步部分完成：拉取 ${report.pulledTotal} 项，上传 ${report.pushedTotal} 项，${report.failedWrites} 项待确认或重试'
                              : (report.pulledTotal == 0 &&
                                    report.pushedTotal == 0)
                              ? '已与 Peach 同步，暂无新变更'
                              : '同步完成：拉取 ${report.pulledTotal} 项，上传 ${report.pushedTotal} 项';
                          ScaffoldMessenger.of(
                            context,
                          ).showSnackBar(SnackBar(content: Text(message)));
                        }
                      } catch (error) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(errorText(error))),
                          );
                        }
                      } finally {
                        if (mounted) setState(() => syncing = false);
                      }
                    },
                  ),
                  const Divider(indent: 52),
                  ListTile(
                    leading: const Icon(Icons.bookmark_outline_rounded),
                    title: const Text('稍后再看'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/saved/later'),
                  ),
                  const Divider(indent: 52),
                  ListTile(
                    leading: const Icon(Icons.favorite_outline_rounded),
                    title: const Text('想要'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push('/saved/want'),
                  ),
                  const Divider(indent: 52),
                  ListTile(
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: const Text('清除图片和数据缓存'),
                    subtitle: const Text('保留播放进度、收藏列表与服务器设置'),
                    trailing: PeachMetaChip(
                      formatByteSize(cacheBytes),
                      highlighted: cacheBytes > 0,
                    ),
                    onTap: () async {
                      final repo = ref.read(repoProvider);
                      final before = await repo.totalCacheBytes(
                        decodedImageBytes: PaintingBinding
                            .instance
                            .imageCache
                            .currentSizeBytes,
                      );
                      await repo.clearAllCaches();
                      if (!context.mounted) return;
                      ref.read(imageEpochProvider.notifier).state++;
                      PaintingBinding.instance.imageCache.clear();
                      PaintingBinding.instance.imageCache.clearLiveImages();
                      if (mounted) await _reload();
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              before > 0
                                  ? '已清除缓存，清理前约 ${formatByteSize(before)}'
                                  : '当前没有可清除的缓存',
                            ),
                          ),
                        );
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 18),
              _SettingsGroup(
                title: '关于',
                children: [
                  ListTile(
                    leading: const PeachBrandMark(size: 40, elevated: false),
                    title: const Text('PeachCine'),
                    subtitle: Text(
                      _loadingAppVersion
                          ? '正在读取应用版本… · app.peachcine.android'
                          : _appVersion == null
                          ? '版本未知 · app.peachcine.android'
                          : '版本 $_appVersion${_buildNumber != null ? ' ($_buildNumber)' : ''} · app.peachcine.android',
                    ),
                    trailing: _appVersion != null
                        ? PeachMetaChip('v$_appVersion', highlighted: true)
                        : null,
                    onTap: _appVersion == null
                        ? null
                        : () async {
                            await Clipboard.setData(
                              ClipboardData(
                                text:
                                    'PeachCine $_appVersion${_buildNumber != null ? ' ($_buildNumber)' : ''}',
                              ),
                            );
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('已复制版本信息')),
                            );
                          },
                  ),
                  const Divider(indent: 52),
                  ListTile(
                    leading: const Icon(Icons.system_update_outlined),
                    title: const Text('检查更新'),
                    subtitle: Text(
                      _loadingAppVersion
                          ? '正在读取当前应用版本…'
                          : _appVersion == null
                          ? '无法读取当前应用版本，请前往 GitHub Releases 查看'
                          : _checkingAppUpdate
                          ? '正在查询 GitHub 最新 Release…'
                          : _appUpdateError != null
                          ? _appUpdateError!
                          : _appUpdateResult == null
                          ? '手动检查 GitHub 最新版本并下载更新'
                          : _appUpdateResult!.hasUpdate &&
                                _appUpdateResult!.release != null
                          ? '发现新版本 ${_appUpdateResult!.release!.tagName}，点击重新检查'
                          : '已是最新版本（v$_appVersion）',
                    ),
                    trailing: _checkingAppUpdate
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : _appUpdateResult?.hasUpdate == true &&
                              _appUpdateResult?.release != null
                        ? PeachMetaChip(
                            _appUpdateResult!.release!.tagName,
                            highlighted: true,
                          )
                        : const Icon(Icons.chevron_right_rounded, size: 20),
                    onTap:
                        (_checkingAppUpdate ||
                            _loadingAppVersion ||
                            _appVersion == null)
                        ? null
                        : _checkAppUpdate,
                  ),
                  const Divider(indent: 52),
                  ListTile(
                    leading: const Icon(Icons.code_rounded),
                    title: const Text('GitHub 项目主页'),
                    trailing: const Icon(Icons.open_in_new_rounded, size: 19),
                    onTap: () => _openExternalUrl(_repoUrl),
                  ),
                  const Divider(indent: 52),
                  ListTile(
                    leading: const Icon(Icons.help_outline_rounded),
                    title: const Text('帮助与反馈'),
                    subtitle: const Text('查看使用说明、提交问题或功能建议'),
                    trailing: const Icon(Icons.open_in_new_rounded, size: 19),
                    onTap: () => _openExternalUrl(_issuesUrl),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: body,
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            title,
            style: Theme.of(
              context,
            ).textTheme.labelLarge?.copyWith(color: t.inkSecondary),
          ),
        ),
        Material(
          color: t.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
            side: BorderSide(color: t.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(children: children),
        ),
      ],
    );
  }
}

class _AppUpdateSheet extends StatefulWidget {
  const _AppUpdateSheet({
    required this.currentVersion,
    required this.release,
    required this.updater,
    required this.onOpenBrowser,
  });

  final String currentVersion;
  final AppReleaseInfo release;
  final AppUpdater updater;
  final VoidCallback onOpenBrowser;

  @override
  State<_AppUpdateSheet> createState() => _AppUpdateSheetState();
}

class _AppUpdateSheetState extends State<_AppUpdateSheet> {
  CancelToken? _cancelToken;
  bool _closing = false;
  bool _downloading = false;
  bool _installing = false;
  int _received = 0;
  int _total = 0;
  File? _downloadedFile;
  String? _statusMessage;
  bool _isError = false;

  void _cancelActiveDownload(String reason) {
    final token = _cancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel(reason);
    }
  }

  @override
  void dispose() {
    _closing = true;
    _cancelActiveDownload('sheet_disposed');
    super.dispose();
  }

  Future<void> _downloadAndInstall() async {
    if (_closing || _downloading || _installing) return;
    final existing = _downloadedFile;
    if (existing != null) {
      final valid = await widget.updater.verifyDownloadedApk(
        existing,
        widget.release,
      );
      if (!mounted || _closing) return;
      if (valid) {
        await _triggerInstall(existing);
        return;
      }
      setState(() => _downloadedFile = null);
    }
    final token = CancelToken();
    setState(() {
      _cancelToken = token;
      _downloading = true;
      _received = 0;
      _total = widget.release.apkSizeBytes;
      _statusMessage = null;
      _isError = false;
    });
    try {
      final file = await widget.updater.downloadApk(
        widget.release,
        cancelToken: token,
        onProgress: (received, total) {
          if (!mounted || _closing || token.isCancelled) return;
          setState(() {
            _received = received;
            if (total > 0) _total = total;
          });
        },
      );
      if (!mounted || _closing) return;
      if (token.isCancelled) {
        setState(() {
          _downloading = false;
          _cancelToken = null;
          _isError = false;
          _statusMessage = '已取消下载';
        });
        return;
      }
      setState(() {
        _downloading = false;
        _cancelToken = null;
        _downloadedFile = file;
      });
      await _triggerInstall(file);
    } catch (error) {
      if (!mounted || _closing) return;
      setState(() {
        _downloading = false;
        _cancelToken = null;
        _isError = true;
        _statusMessage = error is AppUpdateException
            ? error.message
            : '下载安装包失败，请重试或改用浏览器下载';
      });
    }
  }

  Future<void> _triggerInstall(File file) async {
    if (_closing || _installing) return;
    setState(() {
      _installing = true;
      _statusMessage = null;
      _isError = false;
    });
    try {
      final outcome = await systemChannel.invokeMethod<String>(
        'installApk',
        file.path,
      );
      if (!mounted || _closing) return;
      setState(() {
        _installing = false;
        switch (outcome) {
          case 'started':
            _isError = false;
            _statusMessage = '已调起系统安装器，请按系统提示完成覆盖更新';
          case 'permission_required':
            _isError = false;
            _statusMessage = '请在系统设置中允许 PeachCine 安装未知应用，授权后返回再点「立即安装」';
          case 'permission_settings_failed':
            _isError = true;
            _statusMessage = '无法打开系统安装权限设置，请手动前往系统设置开启或改用浏览器下载';
          case 'invalid_path':
            _downloadedFile = null;
            _isError = true;
            _statusMessage = '安装包缓存已失效，请重新点击下载';
          case 'no_installer':
            _isError = true;
            _statusMessage = '未找到受信任的系统安装程序，请改用浏览器下载安装';
          default:
            _isError = true;
            _statusMessage = '无法调起系统安装器，可改用浏览器下载安装';
        }
      });
    } catch (_) {
      if (!mounted || _closing) return;
      setState(() {
        _installing = false;
        _isError = true;
        _statusMessage = '当前设备不支持应用内安装，请改用浏览器下载';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final release = widget.release;
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;
    final hasFile = _downloadedFile != null;
    return PopScope(
      onPopInvokedWithResult: (_, _) {
        _closing = true;
        _cancelActiveDownload('sheet_popped');
      },
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.78,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '发现新版本 ${release.tagName}',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    PeachMetaChip(
                      'v${widget.currentVersion} → ${release.tagName}',
                      highlighted: true,
                    ),
                    if (release.apkSizeBytes > 0)
                      PeachMetaChip(formatByteSize(release.apkSizeBytes)),
                    if (release.expectedSha256 != null)
                      const PeachMetaChip(
                        'SHA-256 校验',
                        icon: Icons.verified_user_outlined,
                      ),
                  ],
                ),
                if (release.notes.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: t.surfaceTonal,
                          borderRadius: BorderRadius.circular(
                            PeachTheme.radiusMd,
                          ),
                          border: Border.all(color: t.border),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            release.notes,
                            style: Theme.of(
                              context,
                            ).textTheme.bodySmall?.copyWith(height: 1.5),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                if (_downloading) ...[
                  const SizedBox(height: 14),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _total > 0
                              ? '正在下载 ${formatByteSize(_received)} / ${formatByteSize(_total)}（${(progress! * 100).round()}%）'
                              : '正在下载 ${formatByteSize(_received)}…',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      TextButton(
                        onPressed: () => _cancelToken?.cancel('user_cancelled'),
                        child: const Text('取消'),
                      ),
                    ],
                  ),
                ],
                if (_statusMessage != null) ...[
                  const SizedBox(height: 12),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: _isError ? t.surfaceTonal : t.accentSoft,
                      borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
                      border: Border.all(
                        color: _isError
                            ? t.border
                            : t.accent.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text(
                        _statusMessage!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: _isError ? t.inkPrimary : t.accentText,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    if (release.hasApk)
                      FilledButton.icon(
                        onPressed: (_downloading || _installing)
                            ? null
                            : _downloadAndInstall,
                        icon: Icon(
                          hasFile
                              ? Icons.install_mobile_rounded
                              : Icons.download_rounded,
                          size: 20,
                        ),
                        label: Text(
                          _downloading
                              ? '正在下载…'
                              : _installing
                              ? '正在调起安装…'
                              : hasFile
                              ? '立即安装'
                              : '下载并安装',
                        ),
                      ),
                    OutlinedButton.icon(
                      onPressed: widget.onOpenBrowser,
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: const Text('浏览器打开'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
