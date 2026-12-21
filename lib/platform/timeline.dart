// 移植自 peach-mitao/peach（AGPL-3.0-or-later）：
// frontend/src/player/timeline.ts 的 timelineFrame 与 seek-preview.ts 的 sheetTile。
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../data/models.dart';
import '../data/repository.dart';

typedef Tile = ({String path, int x, int y, int cols, int rows});

Tile? timelineTile(Json meta, int id, int ms) {
  final count = integer(meta['frames']) ?? 0;
  final cols = integer(meta['columns']) ?? 10,
      rows = integer(meta['rows']) ?? 10;
  if (ms < 0 || count <= 0 || cols < 1 || rows < 1 || cols > 50 || rows > 50) {
    return null;
  }
  final time = ms / 1000, cues = meta['cues'];
  int i;
  if (cues is List && cues.isNotEmpty) {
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
  final per = cols * rows, page = i ~/ per, slot = i % per;
  final source = string(meta['source']);
  return (
    path: Uri(
      path: '/timeline',
      queryParameters: {
        'id': '$id',
        's': '$page',
        'source': source.isEmpty ? 'peach' : source,
      },
    ).toString(),
    x: slot % cols,
    y: slot ~/ cols,
    cols: cols,
    rows: (min(per, count - page * per) + cols - 1) ~/ cols,
  );
}

class TimelinePreview extends StatefulWidget {
  const TimelinePreview({
    super.key,
    required this.index,
    required this.repo,
    required this.id,
    required this.position,
  });
  final Future<Json> index;
  final Repository repo;
  final int id, position;
  @override
  State<TimelinePreview> createState() => _TimelinePreviewState();
}

class _TimelinePreviewState extends State<TimelinePreview> {
  String? path;
  Future<Uint8List?>? sheet;
  @override
  Widget build(BuildContext context) => FutureBuilder<Json>(
    future: widget.index,
    builder: (_, snap) {
      final meta = snap.data;
      if (meta == null) return const SizedBox.shrink();
      final tile =
          timelineTile(meta, widget.id, widget.position) ??
          timelineTile(object(meta['fallback']), widget.id, widget.position);
      if (tile == null) return const SizedBox.shrink();
      final cached = widget.repo.cachedImage(tile.path);
      if (path != tile.path) {
        path = tile.path;
        sheet = cached != null
            ? Future.value(cached)
            : Future.delayed(const Duration(milliseconds: 90), () async {
                if (!mounted || path != tile.path) return null;
                return widget.repo.image(tile.path);
              });
      }
      return FutureBuilder<Uint8List?>(
        key: ValueKey(path),
        future: sheet,
        builder: (_, snapshot) {
          final bytes = cached ?? snapshot.data;
          if (bytes == null) return const SizedBox.shrink();
          return ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 112,
              height: 63,
              child: Stack(
                children: [
                  Positioned(
                    left: -112.0 * tile.x,
                    top: -63.0 * tile.y,
                    width: 112.0 * tile.cols,
                    height: 63.0 * tile.rows,
                    child: Image.memory(
                      bytes,
                      fit: BoxFit.fill,
                      cacheWidth: min(1920, 192 * tile.cols),
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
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
