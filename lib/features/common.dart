import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/models.dart';
import '../data/repository.dart';
import '../theme/peach_theme.dart';

export '../data/repository.dart'
    show climaxVersionProvider, savedVersionProvider, watchedVersionProvider;

final appLockEnabledProvider = StateProvider<bool>((_) => false);
final activeTabProvider = StateProvider<int>((_) => 0);
final catalogLayoutProvider = StateProvider<CatalogLayout>(
  (_) => CatalogLayout.adaptive,
);
final watchedIdsProvider = FutureProvider<Set<int>>((ref) {
  ref.watch(watchedVersionProvider);
  return ref.watch(repoProvider).watchedIds();
});
final wantedCodesProvider = FutureProvider<Set<String>>((ref) {
  ref.watch(savedVersionProvider);
  return ref.watch(repoProvider).savedKeys('want');
});

enum CatalogLayout {
  adaptive('横版 · 自适应'),
  compact('横版 · 紧凑'),
  poster('竖版 · 海报');

  const CatalogLayout(this.label);
  final String label;

  static CatalogLayout fromSetting(String? value) => switch (value) {
    'compact' => CatalogLayout.compact,
    'poster' => CatalogLayout.poster,
    _ => CatalogLayout.adaptive,
  };
}

String route(String path, Map<String, String> query) =>
    Uri(path: path, queryParameters: query).toString();

String playbackTime(int milliseconds) {
  final seconds = milliseconds.clamp(0, 1 << 53) ~/ 1000;
  final minutes = seconds ~/ 60;
  final tail = (seconds % 60).toString().padLeft(2, '0');
  if (minutes < 60) return '$minutes:$tail';
  return '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}:$tail';
}

String spokenPlaybackTime(int milliseconds) {
  final totalSeconds = milliseconds.clamp(0, 1 << 53) ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) return '$hours 小时 $minutes 分 $seconds 秒';
  if (minutes > 0) return '$minutes 分 $seconds 秒';
  return '$seconds 秒';
}

String formatByteSize(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

class OfflineBanner extends StatelessWidget {
  const OfflineBanner({this.text = '当前显示离线缓存', super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.surfaceTonal,
          borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
          border: Border.all(color: t.border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded, size: 15, color: t.accentText),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  text,
                  style: Theme.of(
                    context,
                  ).textTheme.labelMedium?.copyWith(color: t.inkSecondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String errorText(Object error) => switch (error) {
  PeachFailure() => error.message,
  FormatException() => '服务器响应格式不正确',
  _ => '操作暂时无法完成，请重试',
};

class FailurePanel extends StatelessWidget {
  const FailurePanel(this.error, this.retry, {super.key});
  final Object error;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final unauthorized =
        error is PeachFailure && (error as PeachFailure).status == 401;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: t.surfaceElevated,
              borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
              border: Border.all(color: t.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: t.accentSoft,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      unauthorized
                          ? Icons.key_off_rounded
                          : Icons.cloud_off_rounded,
                      color: t.accent,
                      size: 24,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    errorText(error),
                    textAlign: TextAlign.center,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyMedium?.copyWith(color: t.inkPrimary),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: retry,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('重试'),
                      ),
                      if (unauthorized)
                        OutlinedButton(
                          onPressed: () => context.push('/server'),
                          child: const Text('重新填写 Token'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PeachEmptyState extends StatelessWidget {
  const PeachEmptyState({
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
    super.key,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: t.surfaceTonal,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: t.border),
              ),
              child: Icon(icon, size: 26, color: t.inkSecondary),
            ),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

class PeachSectionHeader extends StatelessWidget {
  const PeachSectionHeader({required this.title, this.trailing, super.key});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Flexible(
        child: Text(
          title,
          style: Theme.of(context).textTheme.titleLarge,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      ?trailing,
    ],
  );
}

class PeachMetaChip extends StatelessWidget {
  const PeachMetaChip(
    this.label, {
    this.highlighted = false,
    this.positive = false,
    this.dense = false,
    this.icon,
    this.onTap,
    super.key,
  });

  final String label;
  final bool highlighted;
  final bool positive;
  final bool dense;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final bgColor = positive
        ? t.leafSoft
        : highlighted
        ? t.accentSoft
        : t.surfaceTonal;
    final borderColor = positive
        ? t.leaf.withValues(alpha: 0.4)
        : highlighted
        ? t.accent.withValues(alpha: 0.35)
        : t.border;
    final fgColor = positive
        ? t.leaf
        : highlighted
        ? t.accentText
        : t.inkSecondary;
    final text = Text(
      label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: fgColor,
        fontSize: dense ? 11.5 : null,
        fontWeight: (highlighted || positive)
            ? FontWeight.w600
            : FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final radius = dense ? 6.0 : 8.0;
    final body = DecoratedBox(
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: borderColor),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: dense ? 7 : 9,
          vertical: dense ? 3 : 4,
        ),
        child: LayoutBuilder(
          builder: (_, constraints) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: dense ? 12 : 13, color: fgColor),
                SizedBox(width: dense ? 3 : 4),
              ],
              if (constraints.hasBoundedWidth) Flexible(child: text) else text,
              if (onTap != null) ...[
                const SizedBox(width: 2),
                Icon(
                  Icons.chevron_right_rounded,
                  size: dense ? 13 : 14,
                  color: fgColor,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (onTap == null) return body;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(radius),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Center(widthFactor: 1, heightFactor: 1, child: body),
        ),
      ),
    );
  }
}

class PeachTagItem {
  const PeachTagItem(this.label, {this.icon, this.onTap});

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
}

class PeachTagChip extends StatelessWidget {
  const PeachTagChip({
    required this.label,
    this.icon,
    this.trailingIcon,
    this.highlighted = false,
    this.expanded,
    this.onTap,
    super.key,
  });

  final String label;
  final IconData? icon;
  final IconData? trailingIcon;
  final bool highlighted;
  final bool? expanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final bg = highlighted ? t.accentSoft : t.surfaceElevated;
    final border = highlighted ? t.accent.withValues(alpha: 0.45) : t.border;
    final fg = highlighted ? t.accentText : t.inkPrimary;
    final child = LayoutBuilder(
      builder: (_, constraints) {
        final bounded = constraints.hasBoundedWidth;
        final text = Text(
          label,
          maxLines: bounded ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: fg,
            fontWeight: highlighted ? FontWeight.w600 : FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
        return ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 40,
            minHeight: 34,
            maxWidth: bounded ? constraints.maxWidth : 220,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
              border: Border.all(color: border),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(
                      icon,
                      size: 14,
                      color: highlighted ? t.accentText : t.accent,
                    ),
                    const SizedBox(width: 4),
                  ],
                  Flexible(child: text),
                  if (trailingIcon != null) ...[
                    const SizedBox(width: 2),
                    Icon(trailingIcon, size: 15, color: fg),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
    if (onTap == null) return child;
    return Semantics(
      button: true,
      expanded: expanded,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
          onTap: onTap,
          child: child,
        ),
      ),
    );
  }
}

class PeachTagWrap extends StatefulWidget {
  const PeachTagWrap({
    required this.items,
    this.collapseAfter = 12,
    this.spacing = 6,
    this.runSpacing = 6,
    super.key,
  });

  final List<PeachTagItem> items;
  final int collapseAfter;
  final double spacing;
  final double runSpacing;

  @override
  State<PeachTagWrap> createState() => _PeachTagWrapState();
}

class _PeachTagWrapState extends State<PeachTagWrap> {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant PeachTagWrap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.items.length <= widget.collapseAfter && _expanded) {
      _expanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final collapsible =
        widget.collapseAfter > 0 && widget.items.length > widget.collapseAfter;
    final visible = collapsible && !_expanded
        ? widget.items.take(widget.collapseAfter)
        : widget.items;
    return Wrap(
      spacing: widget.spacing,
      runSpacing: widget.runSpacing,
      children: [
        for (final item in visible)
          PeachTagChip(label: item.label, icon: item.icon, onTap: item.onTap),
        if (collapsible)
          PeachTagChip(
            key: const ValueKey('peach-tag-wrap-toggle'),
            label: _expanded ? '收起' : '展开全部（${widget.items.length}）',
            trailingIcon: _expanded
                ? Icons.expand_less_rounded
                : Icons.expand_more_rounded,
            highlighted: true,
            expanded: _expanded,
            onTap: () => setState(() => _expanded = !_expanded),
          ),
      ],
    );
  }
}

class PeachFilterPill extends StatelessWidget {
  const PeachFilterPill({
    required this.label,
    required this.active,
    this.onTap,
    super.key,
  });

  final String label;
  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final content = DecoratedBox(
      decoration: BoxDecoration(
        color: active ? t.accentSoft : t.surfaceElevated,
        borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
        border: Border.all(
          color: active ? t.accent.withValues(alpha: 0.45) : t.border,
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: active ? t.accentText : t.inkPrimary,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 17,
                color: active ? t.accentText : t.inkSecondary,
              ),
            ],
          ),
        ),
      ),
    );
    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(PeachTheme.radiusPill),
        onTap: onTap,
        child: content,
      ),
    );
  }
}

final imageEpochProvider = StateProvider<int>((_) => 0);
final _imageProvider = FutureProvider.autoDispose.family<Uint8List?, String>((
  ref,
  path,
) async {
  try {
    ref.watch(imageEpochProvider);
    return await ref.watch(repoProvider).image(path);
  } catch (_) {
    return null;
  }
});

class PeachImage extends ConsumerWidget {
  const PeachImage(
    this.path, {
    this.fallbackPath,
    this.ratio = 1.5,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.borderRadius = PeachTheme.radiusMd,
    this.showBorder = true,
    this.placeholderIcon = Icons.movie_outlined,
    this.backgroundColor,
    this.filterQuality = FilterQuality.low,
    super.key,
  });
  final String? path;
  final String? fallbackPath;
  final double? ratio;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final double borderRadius;
  final bool showBorder;
  final IconData placeholderIcon;
  final Color? backgroundColor;
  final FilterQuality filterQuality;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.peach;
    final bg = backgroundColor ?? t.surfaceTonal;
    final valid =
        path != null && path!.startsWith('/') && !path!.startsWith('//');
    final validFallback =
        fallbackPath != null &&
        fallbackPath != path &&
        fallbackPath!.startsWith('/') &&
        !fallbackPath!.startsWith('//');
    ref.watch(imageEpochProvider);
    final repo = (valid || validFallback) ? ref.read(repoProvider) : null;
    final primaryMissing = valid && (repo?.isKnownMissingImage(path!) ?? false);
    final syncBytes = valid && !primaryMissing
        ? repo?.cachedImage(path!)
        : null;
    final primaryAsync = valid && !primaryMissing && syncBytes == null
        ? ref.watch(_imageProvider(path!))
        : null;
    var bytes = syncBytes ?? primaryAsync?.value;
    var effectiveAlignment = alignment;
    if (bytes == null && validFallback) {
      final fbSync = repo?.cachedImage(fallbackPath!);
      if (fbSync != null) {
        bytes = fbSync;
        effectiveAlignment = Alignment.centerRight;
      } else if (primaryMissing ||
          primaryAsync == null ||
          !primaryAsync.isLoading) {
        bytes = ref.watch(_imageProvider(fallbackPath!)).value;
        if (bytes != null) effectiveAlignment = Alignment.centerRight;
      }
    }
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final placeholder = ColoredBox(
      color: bg,
      child: Center(
        child: Icon(
          placeholderIcon,
          color: t.inkTertiary.withValues(alpha: 0.65),
          size: 24,
        ),
      ),
    );
    final radius = BorderRadius.circular(borderRadius);
    final imageChild = bytes == null
        ? placeholder
        : LayoutBuilder(
            builder: (context, bounds) => ColoredBox(
              color: bg,
              child: Image.memory(
                bytes!,
                fit: fit,
                alignment: effectiveAlignment,
                filterQuality: filterQuality,
                gaplessPlayback: true,
                cacheWidth:
                    filterQuality == FilterQuality.low && bounds.hasBoundedWidth
                    ? (bounds.maxWidth * MediaQuery.devicePixelRatioOf(context))
                          .round()
                          .clamp(1, 1600)
                    : null,
                frameBuilder: (context, child, frame, wasSync) {
                  if (wasSync || syncBytes != null || reducedMotion) {
                    return child;
                  }
                  return AnimatedOpacity(
                    opacity: frame == null ? 0 : 1,
                    duration: const Duration(milliseconds: 140),
                    curve: Curves.easeOut,
                    child: child,
                  );
                },
                errorBuilder: (_, _, _) => placeholder,
              ),
            ),
          );
    final content = ClipRRect(
      borderRadius: radius,
      child: ratio == null
          ? imageChild
          : AspectRatio(aspectRatio: ratio!, child: imageChild),
    );
    if (!showBorder) return content;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: t.border.withValues(alpha: 0.7)),
      ),
      position: DecorationPosition.foreground,
      child: content,
    );
  }
}

class AssetCard extends StatelessWidget {
  const AssetCard(
    this.asset, {
    this.onTap,
    this.poster = false,
    this.watched = false,
    super.key,
  });
  final Asset asset;
  final VoidCallback? onTap;
  final bool poster;
  final bool watched;

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final coverPath = asset.cover(2, front: poster);
    final fallback = poster && asset.hasFrontCover ? asset.cover(2) : null;
    final coverAlign =
        poster && !asset.hasFrontCover && asset.coverLayout != 'still'
        ? Alignment.centerRight
        : Alignment.center;
    return RepaintBoundary(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(PeachTheme.radiusMd),
          onTap: onTap ?? () => context.push('/item/${asset.id}'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  PeachImage(
                    coverPath,
                    fallbackPath: fallback,
                    ratio: poster ? 0.75 : 1.5,
                    alignment: coverAlign,
                    borderRadius: PeachTheme.radiusMd,
                  ),
                  if (watched)
                    Positioned(
                      left: 7,
                      top: 7,
                      right: 7,
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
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
                                horizontal: 6,
                                vertical: 2,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.check_circle_rounded,
                                    size: 11,
                                    color: t.leaf,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    '已看',
                                    maxLines: 1,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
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
                      ),
                    ),
                  if (asset.duration != null && asset.duration! > 0) ...[
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 36,
                      child: IgnorePointer(
                        child: ClipRRect(
                          borderRadius: const BorderRadius.vertical(
                            bottom: Radius.circular(PeachTheme.radiusMd),
                          ),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.transparent,
                                  Colors.black.withValues(alpha: 0.65),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 7,
                      right: 7,
                      bottom: 7,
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
                                playbackTime(milliseconds(asset.duration)),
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
                ],
              ),
              const SizedBox(height: 8),
              Text(
                asset.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                  height: 1.32,
                  color: t.inkPrimary,
                ),
              ),
              if (asset.code?.isNotEmpty == true) ...[
                const SizedBox(height: 2),
                Text(
                  asset.code!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    height: 1.32,
                    color: t.inkSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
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

SliverGridDelegate responsiveGrid(
  BuildContext context,
  double width, {
  bool people = false,
  bool compact = false,
  CatalogLayout? layout,
}) {
  // Width excludes the outer SliverPadding.
  final effectiveLayout =
      layout ?? (compact ? CatalogLayout.compact : CatalogLayout.adaptive);
  final columns = people
      ? (width >= 900
            ? 7
            : width >= 680
            ? 6
            : width >= 496
            ? 5
            : width >= 300
            ? 4
            : 3)
      : effectiveLayout == CatalogLayout.poster
      ? (width >= 900
            ? 6
            : width >= 680
            ? 5
            : width >= 480
            ? 4
            : width >= 310
            ? 3
            : 2)
      : (width >= 900
            ? (effectiveLayout == CatalogLayout.compact ? 6 : 5)
            : width >= 600
            ? (effectiveLayout == CatalogLayout.compact ? 5 : 4)
            : width >= 496
            ? (effectiveLayout == CatalogLayout.compact ? 4 : 3)
            : width >= 310 && effectiveLayout == CatalogLayout.compact
            ? 3
            : 2);
  final tileWidth = (width - 12 * (columns - 1)) / columns;
  final type = Theme.of(context).textTheme;
  final scaler = MediaQuery.textScalerOf(context);
  final title = scaler.scale(type.bodyMedium?.fontSize ?? 14) * 1.35;
  final meta = scaler.scale(type.bodySmall?.fontSize ?? 12) * 1.35;
  final coverRatio = effectiveLayout == CatalogLayout.poster ? 0.75 : 1.5;
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    mainAxisExtent:
        (people
                ? tileWidth + title + 12
                : tileWidth / coverRatio + title * 2 + meta + 18)
            .ceilToDouble(),
    mainAxisSpacing: 14,
    crossAxisSpacing: 12,
  );
}

class LoadPane<T> extends StatefulWidget {
  const LoadPane({
    required this.load,
    required this.builder,
    this.loading,
    super.key,
  });
  final Future<T> Function() load;
  final Widget Function(T, Future<void> Function()) builder;
  final Widget? loading;
  @override
  State<LoadPane<T>> createState() => _LoadPaneState<T>();
}

class _LoadPaneState<T> extends State<LoadPane<T>> {
  late Future<T> _future = widget.load();
  Future<void> refresh() async {
    if (!mounted) return;
    final next = widget.load();
    setState(() {
      _future = next;
    });
    try {
      await next;
    } catch (_) {
      // FutureBuilder displays the error.
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: _future,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return widget.loading ??
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              ),
            );
      }
      if (snapshot.hasError) return FailurePanel(snapshot.error!, refresh);
      return widget.builder(snapshot.data as T, refresh);
    },
  );
}

class SavedButton extends ConsumerWidget {
  const SavedButton({
    required this.kind,
    required this.id,
    required this.title,
    required this.label,
    this.compact = false,
    super.key,
  });
  final String kind, id, title, label;
  final bool compact;

  ButtonStyle? _compactStyle(BuildContext context, {bool saved = false}) {
    final t = context.peach;
    if (!compact && !saved) return null;
    return OutlinedButton.styleFrom(
      backgroundColor: saved ? t.accentSoft : null,
      foregroundColor: saved ? t.accentText : null,
      side: saved ? BorderSide(color: t.accent.withValues(alpha: 0.45)) : null,
      minimumSize: compact ? const Size(48, 36) : null,
      padding: compact
          ? const EdgeInsets.symmetric(horizontal: 11, vertical: 6)
          : null,
      tapTargetSize: MaterialTapTargetSize.padded,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repository = ref.watch(repoProvider);
    final normalizedKey = kind == 'want' ? normalizeWorkCode(id) : id;
    return LoadPane<bool>(
      key: ValueKey('saved-$kind-$normalizedKey'),
      loading: OutlinedButton.icon(
        style: _compactStyle(context),
        onPressed: null,
        icon: SizedBox(
          width: compact ? 14 : 16,
          height: compact ? 14 : 16,
          child: const CircularProgressIndicator(strokeWidth: 2),
        ),
        label: Text('加入$label'),
      ),
      load: () => repository.saved(kind, id),
      builder: (saved, refresh) => OutlinedButton.icon(
        style: _compactStyle(context, saved: saved),
        onPressed: () async {
          final savedVersion = ref.read(savedVersionProvider.notifier);
          try {
            await repository.toggleSaved(kind, id, title);
            savedVersion.state++;
            if (context.mounted) await refresh();
          } catch (error) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(errorText(error))));
            }
          }
        },
        icon: Icon(
          saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
          size: 19,
        ),
        label: Text(saved ? '已加入$label' : '加入$label'),
      ),
    );
  }
}

void showPeachImagePreview(
  BuildContext context,
  List<String> paths,
  int initial,
) {
  if (paths.isEmpty) return;
  final start = initial.clamp(0, paths.length - 1);
  showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.92),
    builder: (context) => _SampleGalleryDialog(paths: paths, initial: start),
  );
}

class _SampleGalleryDialog extends StatefulWidget {
  const _SampleGalleryDialog({required this.paths, required this.initial});
  final List<String> paths;
  final int initial;

  @override
  State<_SampleGalleryDialog> createState() => _SampleGalleryDialogState();
}

class _SampleGalleryDialogState extends State<_SampleGalleryDialog> {
  late final PageController _controller = PageController(
    initialPage: widget.initial,
  );
  late int _current = widget.initial;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
    backgroundColor: Colors.black,
    child: SafeArea(
      child: Stack(
        children: [
          PageView.builder(
            controller: _controller,
            itemCount: widget.paths.length,
            onPageChanged: (index) => setState(() => _current = index),
            itemBuilder: (_, index) => InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: PeachImage(
                    widget.paths[index],
                    ratio: null,
                    fit: BoxFit.contain,
                    borderRadius: 8,
                    showBorder: false,
                    backgroundColor: Colors.transparent,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 8,
            left: 16,
            right: 8,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Text(
                      '${_current + 1} / ${widget.paths.length}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭预览',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black.withValues(alpha: 0.55),
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
