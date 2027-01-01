// 移植自 peach-mitao/peach（AGPL-3.0-or-later）：
// frontend/src/player/timeline.ts 的 timelineFrame 与 seek-preview.ts 的 sheetTile / poster 回退。
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../data/models.dart';
import '../data/repository.dart';

const _allowedTimelineSources = {
  'peach',
  'bif',
  'webvtt',
  'hls',
  'dash',
  'jellyfin',
};

typedef Tile = ({
  String path,
  int x,
  int y,
  int cols,
  int rows,
  bool singleFrame,
  bool coarsePoster,
});

Tile? timelineTile(Json meta, int id, int ms) {
  final count = integer(meta['frames']) ?? 0;
  final cols = integer(meta['columns']) ?? 10,
      rows = integer(meta['rows']) ?? 10;
  if (id <= 0 ||
      ms < 0 ||
      count <= 0 ||
      cols < 1 ||
      rows < 1 ||
      cols > 50 ||
      rows > 50) {
    return null;
  }
  final time = ms / 1000, cues = meta['cues'];
  int i;
  var singleFrame = false;
  if (cues is List && cues.isNotEmpty) {
    singleFrame = true;
    int lo = 0, hi = cues.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      final pair = cues[mid];
      if (pair is! List ||
          pair.length != 2 ||
          pair.first is! num ||
          pair.last is! num) {
        return null;
      }
      if (pair.first <= time) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    i = lo - 1;
    if (i < 0 ||
        i >= count ||
        time > cues[i][1] ||
        (time == cues[i][1] && i != cues.length - 1)) {
      return null;
    }
  } else {
    final interval = meta['interval'];
    if (interval is! num || interval <= 0) return null;
    i = min(count - 1, (time / interval).floor());
  }
  final rawSource = string(meta['source']).trim().toLowerCase();
  final source = _allowedTimelineSources.contains(rawSource)
      ? rawSource
      : 'peach';
  if (singleFrame) {
    return (
      path: Uri(
        path: '/timeline',
        queryParameters: {'id': '$id', 's': '$i', 'source': source},
      ).toString(),
      x: 0,
      y: 0,
      cols: 1,
      rows: 1,
      singleFrame: true,
      coarsePoster: false,
    );
  }
  final per = cols * rows, page = i ~/ per, slot = i % per;
  return (
    path: Uri(
      path: '/timeline',
      queryParameters: {'id': '$id', 's': '$page', 'source': source},
    ).toString(),
    x: slot % cols,
    y: slot ~/ cols,
    cols: cols,
    rows: (min(per, count - page * per) + cols - 1) ~/ cols,
    singleFrame: false,
    coarsePoster: false,
  );
}

/// 当服务端尚未生成 `/timeline` 接触印相时，回退至九宫格快照 `/poster?id=<id>&c=<0..8>`。
Tile? posterFallbackTile(int id, int positionMs, int durationMs) {
  if (id <= 0 || durationMs <= 0) return null;
  final ratio = (positionMs / durationMs).clamp(0.0, 1.0);
  final cell = min(8, (ratio * 9).floor());
  return (
    path: Uri(
      path: '/poster',
      queryParameters: {'id': '$id', 'c': '$cell'},
    ).toString(),
    x: 0,
    y: 0,
    cols: 1,
    rows: 1,
    singleFrame: true,
    coarsePoster: true,
  );
}

/// 计算预览卡片左边界 X 坐标，基于实际滑轨区域 `[trackStart, trackStart + trackWidth]` 跟随指针并夹边。
double previewTrackLeft(
  double ratio,
  double containerWidth,
  double cardWidth, {
  double inset = 8,
  double? leftInset,
  double? rightInset,
  double trackStart = 0,
  double? trackWidth,
}) {
  final minLeft = leftInset ?? inset;
  final maxLeft = containerWidth - (rightInset ?? inset) - cardWidth;
  if (maxLeft <= minLeft) {
    return minLeft.clamp(0.0, max(0.0, containerWidth - cardWidth));
  }
  final effectiveTrack = trackWidth ?? containerWidth;
  final center = trackStart + ratio.clamp(0.0, 1.0) * effectiveTrack;
  final targetLeft = center - cardWidth / 2;
  return targetLeft.clamp(minLeft, maxLeft);
}

class TimelinePreview extends StatefulWidget {
  const TimelinePreview({
    super.key,
    required this.index,
    required this.repo,
    required this.id,
    required this.position,
    this.duration = 0,
    this.timeLabel,
    this.width = 152,
    this.height = 86,
  });

  final Future<Json> index;
  final Repository repo;
  final int id, position, duration;
  final String? timeLabel;
  final double width, height;

  @override
  State<TimelinePreview> createState() => _TimelinePreviewState();
}

class _TimelinePreviewState extends State<TimelinePreview> {
  String? _requestedPath;
  Future<Uint8List?>? _sheetFuture;
  Uint8List? _lastBytes;
  Tile? _lastTile;
  final Set<String> _failedPaths = {};
  int _loadGen = 0;

  @override
  void didUpdateWidget(covariant TimelinePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id ||
        oldWidget.repo != widget.repo ||
        oldWidget.index != widget.index) {
      _loadGen++;
      _requestedPath = null;
      _sheetFuture = null;
      _lastBytes = null;
      _lastTile = null;
      _failedPaths.clear();
    }
  }

  @override
  void dispose() {
    _loadGen++;
    super.dispose();
  }

  Tile? _selectCandidate(Json meta) {
    final primary = timelineTile(meta, widget.id, widget.position);
    if (primary != null && !_failedPaths.contains(primary.path)) {
      return primary;
    }
    final fallback = timelineTile(
      object(meta['fallback']),
      widget.id,
      widget.position,
    );
    if (fallback != null && !_failedPaths.contains(fallback.path)) {
      return fallback;
    }
    if (widget.duration > 0) {
      final poster = posterFallbackTile(
        widget.id,
        widget.position,
        widget.duration,
      );
      if (poster != null && !_failedPaths.contains(poster.path)) {
        return poster;
      }
    }
    return null;
  }

  void _markFailed(String path) {
    if (_failedPaths.contains(path)) return;
    if (!mounted) return;
    setState(() {
      _failedPaths.add(path);
      if (_requestedPath == path) {
        _requestedPath = null;
        _sheetFuture = null;
      }
      if (_lastTile?.path == path) {
        _lastBytes = null;
        _lastTile = null;
      }
    });
  }

  void _loadPath(String path) {
    if (_requestedPath == path) return;
    _requestedPath = path;
    final gen = ++_loadGen;
    final boundId = widget.id;
    final boundRepo = widget.repo;
    final cached = boundRepo.cachedImage(path);
    if (cached != null) {
      _sheetFuture = Future.value(cached);
      return;
    }
    _sheetFuture = Future.delayed(const Duration(milliseconds: 50), () async {
      if (!mounted ||
          gen != _loadGen ||
          _requestedPath != path ||
          widget.id != boundId ||
          widget.repo != boundRepo) {
        return null;
      }
      Uint8List? bytes;
      try {
        bytes = await boundRepo.image(path);
      } catch (_) {
        bytes = null;
      }
      if (!mounted ||
          gen != _loadGen ||
          _requestedPath != path ||
          widget.id != boundId ||
          widget.repo != boundRepo) {
        return null;
      }
      if (bytes == null) {
        _markFailed(path);
      }
      return bytes;
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Json>(
      future: widget.index,
      builder: (_, snap) {
        if (snap.connectionState == ConnectionState.waiting &&
            snap.data == null) {
          return _buildTimeOnlyPill();
        }
        final meta = snap.data ?? const <String, dynamic>{};
        final tile = _selectCandidate(meta);
        if (tile == null) {
          return _buildTimeOnlyPill();
        }

        final cached = widget.repo.cachedImage(tile.path);
        _loadPath(tile.path);

        return FutureBuilder<Uint8List?>(
          key: ValueKey('$_loadGen:${tile.path}'),
          future: _sheetFuture,
          builder: (_, snapshot) {
            final resolvedBytes = cached ?? snapshot.data;
            final activeTile = resolvedBytes != null ? tile : _lastTile;
            final activeBytes = resolvedBytes ?? _lastBytes;
            if (resolvedBytes != null) {
              _lastBytes = resolvedBytes;
              _lastTile = tile;
            }
            if (activeBytes == null || activeTile == null) {
              return _buildTimeOnlyPill();
            }
            final w = widget.width;
            final h = widget.height;
            return DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xE6141418),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.22),
                  width: 1,
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x99000000),
                    blurRadius: 12,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(7),
                      child: SizedBox(
                        width: w,
                        height: h,
                        child: activeTile.singleFrame
                            ? Image.memory(
                                activeBytes,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                                cacheWidth: (w * 2).round(),
                                errorBuilder: (_, _, _) {
                                  WidgetsBinding.instance.addPostFrameCallback(
                                    (_) => _markFailed(activeTile.path),
                                  );
                                  return const SizedBox.shrink();
                                },
                              )
                            : Stack(
                                children: [
                                  Positioned(
                                    left: -w * activeTile.x,
                                    top: -h * activeTile.y,
                                    width: w * activeTile.cols,
                                    height: h * activeTile.rows,
                                    child: Image.memory(
                                      activeBytes,
                                      fit: BoxFit.fill,
                                      gaplessPlayback: true,
                                      cacheWidth: min(
                                        1920,
                                        192 * activeTile.cols,
                                      ),
                                      errorBuilder: (_, _, _) {
                                        WidgetsBinding.instance
                                            .addPostFrameCallback(
                                              (_) =>
                                                  _markFailed(activeTile.path),
                                            );
                                        return const SizedBox.shrink();
                                      },
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
                    if ((widget.timeLabel != null &&
                            widget.timeLabel!.isNotEmpty) ||
                        activeTile.coarsePoster)
                      Padding(
                        padding: const EdgeInsets.only(top: 3, bottom: 1),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: w),
                          child: Text(
                            widget.timeLabel != null &&
                                    widget.timeLabel!.isNotEmpty
                                ? (activeTile.coarsePoster
                                      ? '${widget.timeLabel!} · 粗略预览'
                                      : widget.timeLabel!)
                                : '粗略预览',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildTimeOnlyPill() {
    final label = widget.timeLabel;
    if (label == null || label.isEmpty) return const SizedBox.shrink();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xD9141418),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.w600,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
