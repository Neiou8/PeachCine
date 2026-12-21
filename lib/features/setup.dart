import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:local_auth/local_auth.dart';

import '../core/server.dart';
import '../data/repository.dart';
import '../theme/peach_theme.dart';
import 'common.dart';

const systemChannel = MethodChannel('app.peachcine.android/system');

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
                      widget.first ? '欢迎使用桃匣' : 'Peach 服务器配置',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '填写家庭局域网或 VPN 内的私有 IPv4 地址，直连你的 Peach 媒体库',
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
                            hintText: '192.168.0.2:8900',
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
  bool syncing = false;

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
    final t = context.peach;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: LoadPane(
        load: () async {
          final repo = ref.read(repoProvider);
          final values = <String, String?>{
            for (final key in [
              'decoder',
              'codec',
              'background',
              'lock',
              'secure',
              'theme',
              'peach_sync',
              'last_sync_at',
            ])
              key: await db.setting(key),
          };
          final cacheBytes = await repo.totalCacheBytes(
            decodedImageBytes:
                PaintingBinding.instance.imageCache.currentSizeBytes,
          );
          return (settings: values, cacheBytes: cacheBytes);
        },
        builder: (loaded, reload) {
          final settings = loaded.settings;
          final cacheBytes = loaded.cacheBytes;
          Future<void> set(String name, String value) async {
            await db.setSetting(name, value);
            if (context.mounted) await reload();
          }

          final decoder = settings['decoder'] ?? 'auto';

          return Center(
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
                                    label: Text(
                                      '系统',
                                      maxLines: 1,
                                      softWrap: false,
                                    ),
                                  ),
                                  ButtonSegment(
                                    value: ThemeMode.light,
                                    icon: Icon(
                                      Icons.light_mode_rounded,
                                      size: 17,
                                    ),
                                    label: Text(
                                      '浅色',
                                      maxLines: 1,
                                      softWrap: false,
                                    ),
                                  ),
                                  ButtonSegment(
                                    value: ThemeMode.dark,
                                    icon: Icon(
                                      Icons.dark_mode_rounded,
                                      size: 17,
                                    ),
                                    label: Text(
                                      '深色',
                                      maxLines: 1,
                                      softWrap: false,
                                    ),
                                  ),
                                ],
                                selected: {themeMode},
                                onSelectionChanged: (selection) async {
                                  final next = selection.single;
                                  ref.read(themeModeProvider.notifier).state =
                                      next;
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
                      ListTile(
                        leading: const Icon(Icons.dns_outlined),
                        title: const Text('服务器与 Token'),
                        subtitle: Text(
                          ref.watch(repoProvider).api.server.display,
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => context.push('/server'),
                      ),
                      const Divider(indent: 52),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '视频解码方式',
                              style: Theme.of(context).textTheme.bodyLarge
                                  ?.copyWith(fontWeight: FontWeight.w500),
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              child: SegmentedButton<String>(
                                showSelectedIcon: false,
                                segments: const [
                                  ButtonSegment(
                                    value: 'auto',
                                    label: Text('自动'),
                                  ),
                                  ButtonSegment(
                                    value: 'hardware',
                                    label: Text('硬解优先'),
                                  ),
                                  ButtonSegment(
                                    value: 'software',
                                    label: Text('软解'),
                                  ),
                                ],
                                selected: {decoder},
                                onSelectionChanged: (selection) =>
                                    set('decoder', selection.single),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(switch (decoder) {
                              'software' => '仅使用设备提供的视频软件解码器',
                              'hardware' => '硬解优先，初始化失败时尝试其他解码器',
                              _ => '硬解优先，播放中解码失败时自动尝试一次软解',
                            }, style: Theme.of(context).textTheme.bodySmall),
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
                        secondary: const Icon(Icons.fingerprint_rounded),
                        title: const Text('应用锁'),
                        subtitle: const Text('启动及从后台返回时验证指纹或系统密码'),
                        value: settings['lock'] == 'true',
                        onChanged: (value) async {
                          try {
                            final ok = await LocalAuthentication().authenticate(
                              localizedReason: '验证身份以更改应用锁设置',
                            );
                            if (ok && context.mounted) {
                              await db.setSetting('lock', '$value');
                              if (!context.mounted) return;
                              ref.read(appLockEnabledProvider.notifier).state =
                                  value;
                              await reload();
                            }
                          } catch (_) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('请先配置系统锁屏密码或指纹')),
                              );
                            }
                          }
                        },
                      ),
                      const Divider(indent: 52),
                      SwitchListTile(
                        secondary: const Icon(
                          Icons.screenshot_monitor_outlined,
                        ),
                        title: const Text('禁止截屏'),
                        subtitle: const Text('防止系统截屏与多任务预览泄露画面'),
                        value: settings['secure'] == 'true',
                        onChanged: (value) async {
                          await systemChannel.invokeMethod<void>(
                            'secure',
                            value,
                          );
                          await set('secure', '$value');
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
                          '双向同步续播进度、历史、已看、稍后再看与想要；只读或离线时自动保留在本机',
                        ),
                        value: settings['peach_sync'] == 'true',
                        onChanged: (value) async {
                          await ref.read(repoProvider).setSyncEnabled(value);
                          if (context.mounted) await reload();
                        },
                      ),
                      const Divider(indent: 52),
                      ListTile(
                        leading: syncing
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                ),
                              )
                            : const Icon(Icons.cloud_sync_outlined),
                        title: const Text('立即双向同步'),
                        subtitle: Text(
                          _formatSyncTime(settings['last_sync_at']),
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
                          setState(() => syncing = true);
                          try {
                            final report = await repo.syncWithPeach();
                            watchedVersion.state++;
                            savedVersion.state++;
                            if (mounted) await reload();
                            if (context.mounted) {
                              final message = report.readOnly
                                  ? 'Peach 当前为只读模式：已拉取 ${report.pulledTotal} 项，本机修改保留在本机'
                                  : report.failedWrites > 0
                                  ? '同步部分完成：拉取 ${report.pulledTotal} 项，上传 ${report.pushedTotal} 项，${report.failedWrites} 项待重试'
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
                          if (context.mounted) {
                            await reload();
                          }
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
                  const SizedBox(height: 20),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: t.surfaceElevated,
                      borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
                      border: Border.all(color: t.border),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          const PeachBrandMark(size: 46, elevated: false),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '桃匣 0.6.0',
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleMedium,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'PeachCine · app.peachcine.android',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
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
        DecoratedBox(
          decoration: BoxDecoration(
            color: t.surfaceElevated,
            borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
            border: Border.all(color: t.border),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
            child: Column(children: children),
          ),
        ),
      ],
    );
  }
}
