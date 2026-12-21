import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/models.dart';
import '../data/repository.dart';
import '../features/common.dart';
import '../theme/peach_theme.dart';
import 'seek_gesture.dart';
import 'timeline.dart';

const _channel = MethodChannel('app.peachcine.android/player');
const _events = EventChannel('app.peachcine.android/events');

class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({
    required this.id,
    required this.title,
    required this.follow,
    this.assetId,
    this.media,
    required this.initial,
    this.initialFullscreen = false,
    super.key,
  });
  final int id, initial;
  final int? assetId, media;
  final String title;
  final bool follow;
  final bool initialFullscreen;
  @override
  ConsumerState<PlayerPage> createState() => _PlayerState();
}

class _PlayerState extends ConsumerState<PlayerPage>
    with WidgetsBindingObserver {
  static final _broadcast = _events.receiveBroadcastStream();
  static _PlayerState? _owner;
  final _videoKey = GlobalKey();
  late final Repository repo = ref.read(repoProvider);
  StreamSubscription<dynamic>? subscription;
  Object? failure;
  int position = 0, duration = 0, lastSaved = 0;
  bool ready = false,
      playing = false,
      buffering = false,
      ended = false,
      fullscreen = false,
      landscape = false,
      barsHidden = false,
      pip = false,
      showCodec = false,
      dialing = false,
      exiting = false;
  String decoder = '', codec = '';
  StreamPlan? plan;
  double? slider;
  double speed = 1;
  bool speedLoaded = false;
  bool speedBoosting = false;
  double subtitleScale = 1.0;
  double subtitleBottom = 0.08;
  String resizeMode = 'fit';
  List<SiblingAsset> siblings = const [];
  bool screenLocked = false;
  bool lockButtonVisible = false;
  Timer? hideLockButton;
  Offset? doubleTapPosition;
  IconData? actionFeedbackIcon;
  String? actionFeedbackLabel;
  Timer? actionFeedbackTimer;
  bool watchedMarked = false;
  final _watchClock = Stopwatch();
  DateTime? _lastRemoteSyncAt;
  bool left = false;
  bool verticalActive = false;
  double verticalStartY = 0;
  double verticalBaseLevel = 0.5;
  double? verticalPreviewLevel;
  int verticalGestureId = 0;
  SeekGesture? seekGesture;
  int? seekPreview, pendingSeek;
  int seekRequest = 0;
  final pointers = <int>{};
  bool controlsVisible = true;
  Timer? hideControls;
  String? selectedSubtitle;
  final loadedSubtitles = <String, Map<String, String>>{};
  int subtitleGeneration = 0;
  bool subtitleMenuOpen = false;
  bool get canSeek =>
      ready && duration > 0 && failure == null && !pip && !screenLocked;
  bool get immersive => fullscreen || (!pip && landscape);
  int get displayedPosition =>
      slider?.round() ?? seekPreview ?? pendingSeek ?? position;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    fullscreen = widget.initialFullscreen;
    barsHidden = widget.initialFullscreen;
    _owner?._closePlayer(resetWindow: !widget.initialFullscreen);
    _owner = this;
    subscription = _broadcast.listen(
      _onEvent,
      onError: (Object error) {
        if (mounted) setState(() => failure = const PeachFailure('原生播放器连接已中断'));
      },
    );
    _start();
  }

  bool autoDecoder = false;
  bool softwareRetry = false;
  Future<Json>? timeline;
  String? overridePath;
  bool recorded = false;
  int startupPosition = 0;
  Future<Json> _index() => repo.api
      .json('/api/timeline', {'id': '${widget.id}'})
      .catchError((Object _) {
        timeline = null;
        return <String, dynamic>{};
      });

  final startupClock = Stopwatch();
  int? planMs, prepareMs, responseMs, firstFrameMs;
  int aheadMs = 0;
  String protocol = '';
  Future<StreamPlan?> _resolvePlan(bool reuse) async {
    if (widget.follow) return null;
    if (reuse && plan != null) return plan;
    final random = Random.secure();
    final session = List.generate(
      18,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final result = StreamPlan(
      await repo.api.json('/api/stream-plan', {
        'id': '${widget.id}',
        'session': session,
      }),
    );
    planMs = startupClock.elapsedMilliseconds;
    return result;
  }

  Future<int> _resumeAt(int? retryAt) async {
    if (retryAt != null) return retryAt;
    if (widget.follow) return 0;
    final local = await repo.localProgress(widget.id);
    final remote = await repo.remoteMemoryPosition(widget.id);
    if (local != null) {
      if (remote != null &&
          !local.finished &&
          remote.positionMs > 0 &&
          remote.updatedAt > local.updatedAt) {
        return remote.positionMs;
      }
      return local.finished ? 0 : local.positionMs;
    }
    if (remote != null && remote.positionMs > 0) return remote.positionMs;
    if (widget.initial > 0) return widget.initial;
    return _remotePosition();
  }

  static String _seconds(int? ms) =>
      ms == null ? '—' : '${(ms / 1000).toStringAsFixed(1)} 秒';
  void _showTiming() {
    _cancelGestures();
    showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              '播放信息 · $protocol',
              style: Theme.of(sheet).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text('播放方案  ${_seconds(planMs)}'),
            Text('开始取流  ${_seconds(prepareMs)}'),
            Text('收到首个响应头  ${_seconds(responseMs)}'),
            Text('首帧显示  ${_seconds(firstFrameMs)}'),
            Text('已缓冲  ${_seconds(aheadMs)}'),
            const SizedBox(height: 12),
            const Text('各阶段时间从本次启动播放开始累计。仅在本机显示。'),
          ],
        ),
      ),
    );
  }

  Future<void> _start({int? retryAt, String? alternate}) async {
    if (dialing || exiting) return;
    startupClock
      ..reset()
      ..start();
    planMs = prepareMs = responseMs = firstFrameMs = null;
    aheadMs = 0;
    decoder = codec = protocol = '';
    setState(() {
      dialing = true;
      ready = false;
      failure = null;
      pendingSeek = null;
      seekRequest = 0;
      if (alternate != null) overridePath = alternate;
      if (retryAt == null && alternate == null) overridePath = null;
      if (retryAt == null) softwareRetry = false;
    });
    try {
      final db = repo.db;
      final restoreGeneration = ++subtitleGeneration;
      late final StreamPlan? resolved;
      late final int initial;
      String? mode,
          show,
          background,
          savedSpeed,
          savedSubScale,
          savedSubBottom,
          savedResize;
      // Preserve the original PeachFailure (especially 401) on the error path.
      await Future.wait<void>([
        _resolvePlan(retryAt != null || alternate != null).then((value) {
          resolved = value;
        }),
        _resumeAt(retryAt).then((value) {
          initial = value;
        }),
        db.setting('decoder').then((value) {
          mode = value;
        }),
        db.setting('codec').then((value) {
          show = value;
        }),
        db.setting('background').then((value) {
          background = value;
        }),
        db.setting('playback_speed').then((value) {
          savedSpeed = value;
        }),
        db.setting('subtitle_scale').then((value) {
          savedSubScale = value;
        }),
        db.setting('subtitle_bottom').then((value) {
          savedSubBottom = value;
        }),
        db.setting('video_resize').then((value) {
          savedResize = value;
        }),
      ], eagerError: true);
      if (!mounted || exiting) return;
      plan = resolved;
      final decoderMode = mode ?? 'auto';
      autoDecoder = decoderMode == 'auto';
      showCodec = show == 'true';
      final allowBackground = background == 'true';
      if (!speedLoaded) {
        speedLoaded = true;
        final parsedSpeed = double.tryParse(savedSpeed ?? '');
        if (parsedSpeed != null &&
            const [0.75, 1.0, 1.25, 1.5, 2.0].contains(parsedSpeed)) {
          speed = parsedSpeed;
        }
      }
      final parsedScale = double.tryParse(savedSubScale ?? '');
      if (parsedScale != null && parsedScale >= 0.6 && parsedScale <= 2.0) {
        subtitleScale = parsedScale;
      }
      final parsedBottom = double.tryParse(savedSubBottom ?? '');
      if (parsedBottom != null && parsedBottom >= 0.02 && parsedBottom <= 0.3) {
        subtitleBottom = parsedBottom;
      }
      if (const ['fit', 'zoom', 'fill'].contains(savedResize)) {
        resizeMode = savedResize!;
      }
      startupPosition = initial;
      Map<String, String>? initialSubtitle;
      loadedSubtitles.clear();
      if (!widget.follow) {
        selectedSubtitle = await db.setting(_subtitlePref);
        initialSubtitle = selectedSubtitle == null || selectedSubtitle == 'off'
            ? null
            : await repo.cachedSubtitle(widget.id, selectedSubtitle!);
        if (initialSubtitle != null) {
          loadedSubtitles[initialSubtitle['id']!] = initialSubtitle;
        }
      }
      if (!mounted || exiting || !identical(_owner, this)) return;
      await _channel.invokeMethod<void>('initializePlayer', {
        'origin': repo.api.server.origin.toString(),
        'token': repo.api.playbackHeaders['X-Token'],
        'decoder': softwareRetry ? 'software' : decoderMode,
        'background': allowBackground,
      });
      if (!mounted || exiting || !identical(_owner, this)) return;
      await _applySubtitleStyle();
      await _applyResizeMode();
      if (!mounted || exiting || !identical(_owner, this)) return;
      prepareMs = startupClock.elapsedMilliseconds;
      await _setMedia(
        widget.follow
            ? route('/follow-stream', {
                'id': '${widget.id}',
                if (widget.media != null) 'media': '${widget.media}',
              })
            : overridePath ?? plan!.path,
        initial,
        initialSubtitle: initialSubtitle,
      );
      if (!mounted || exiting || !identical(_owner, this)) return;
      setState(() {
        dialing = false;
        ready = true;
        position = initial;
        lastSaved = initial;
      });
      if (speed != 1.0) unawaited(command('setSpeed', speed));

      if (!widget.follow && !recorded) {
        recorded = true;
        unawaited(
          repo.recordPlay(widget.id, initial, widget.title).catchError((
            Object _,
          ) {
            recorded = false;
          }),
        );
      }
      if (!widget.follow && !exiting && identical(_owner, this)) {
        if (initialSubtitle == null && selectedSubtitle != 'off') {
          unawaited(_restoreSubtitle(restoreGeneration));
        }
        if (siblings.isEmpty) {
          unawaited(
            repo
                .siblings(widget.id)
                .then((list) {
                  if (mounted &&
                      !exiting &&
                      identical(_owner, this) &&
                      list.length > 1) {
                    setState(() => siblings = list);
                  }
                })
                .catchError((Object _) {}),
          );
        }
      }
    } catch (error) {
      if (mounted && !exiting) {
        setState(
          () => failure = error is PlatformException
              ? const PeachFailure('无法启动原生播放器')
              : error,
        );
      }
    } finally {
      if (mounted && !exiting) setState(() => dialing = false);
    }
  }

  Future<int> _remotePosition() async {
    try {
      final items = objects(
        (await repo.api.json('/api/player/recent'))['items'],
      );
      return remotePositionMs(
        items.firstWhere(
          (row) => row['kind'] == 'item' && row['id'] == widget.id,
          orElse: () => {},
        )['position'],
      );
    } on PeachFailure {
      return 0;
    }
  }

  Future<void> _setMedia(
    String path,
    int initial, {
    Map<String, String>? initialSubtitle,
  }) {
    final hls =
        path.contains('.m3u8') || path == plan?.path && plan?.protocol == 'hls';
    protocol = hls
        ? 'HLS'
        : widget.follow
        ? '关注视频'
        : 'Range';
    return _channel.invokeMethod<void>('setMedia', {
      'url': repo.api.server.resolve(path).toString(),
      'title': widget.title,
      'hls': hls,
      'startPositionMs': initial,
      'subtitlesOff': selectedSubtitle == 'off',
      'subtitle': ?initialSubtitle,
    });
  }

  void _onEvent(dynamic message) {
    if (!mounted || exiting || !ready || message is! Map) return;
    final wasEnded = ended;
    final wasPlaying = playing;
    final start = prepareMs ?? 0;
    final response = integer(message['responseMs']);
    final frame = integer(message['firstFrameMs']);
    if (response != null) responseMs = start + response;
    if (frame != null && firstFrameMs == null) {
      firstFrameMs = start + frame;
      if (!widget.follow) timeline ??= _index();
    }
    aheadMs = integer(message['aheadMs']) ?? 0;
    final status = integer(message['status']);
    final error = string(message['error']);
    if (autoDecoder && !softwareRetry && !dialing && error.contains('DECOD')) {
      softwareRetry = true;
      final reported = integer(message['position']) ?? 0;
      unawaited(
        _start(
          retryAt: reported > 0
              ? reported
              : (position > 0 ? position : startupPosition),
        ),
      );
      return;
    }
    setState(() {
      if (error.isEmpty || (integer(message['position']) ?? 0) > 0) {
        position = integer(message['position']) ?? position;
        if (playing || seekRequest > 0) startupPosition = 0;
      }
      if ((integer(message['seekRequest']) ?? -1) >= seekRequest) {
        pendingSeek = null;
      }
      duration = integer(message['duration']) ?? duration;
      playing = flag(message['playing']);
      buffering = flag(message['buffering']);
      ended = flag(message['ended']);
      pip = flag(message['pip']);
      if (pip) {
        seekGesture = null;
        seekPreview = null;
        slider = null;
        verticalActive = false;
        verticalPreviewLevel = null;
        verticalGestureId++;
        screenLocked = false;
        lockButtonVisible = false;
        hideLockButton?.cancel();
        if (speedBoosting) {
          speedBoosting = false;
          unawaited(command('stopSpeedBoost'));
        }
      }
      decoder = string(message['decoder']);
      codec = string(message['codec']);
      if (error.isNotEmpty && failure == null) {
        failure = switch (status) {
          401 => const PeachFailure('Token 无效，请在设置中重新填写', status: 401),
          404 => const PeachFailure('媒体文件不存在', status: 404),
          _ when error.contains('DECOD') => const PeachFailure('此解码方式无法播放该视频'),
          _ when error.contains('NETWORK') => const PeachFailure(
            offlineMessage,
            offline: true,
          ),
          _ => const PeachFailure('视频无法播放，请重试'),
        };
      }
    });
    if (playing && !buffering && failure == null && !ended) {
      if (!_watchClock.isRunning) _watchClock.start();
    } else if (_watchClock.isRunning) {
      _watchClock.stop();
    }
    if (playing && hideControls == null && controlsVisible && immersive) {
      _scheduleControls();
    }
    final reachedWatched = isPlaybackFinished(position, duration, ended);
    final pausedNow = wasPlaying && !playing;
    if ((position - lastSaved).abs() >= 5000 ||
        pausedNow ||
        (ended && !wasEnded) ||
        (reachedWatched && !watchedMarked)) {
      lastSaved = position;
      unawaited(
        _save(
          forceSync:
              pausedNow ||
              (ended && !wasEnded) ||
              (reachedWatched && !watchedMarked),
        ),
      );
    }
  }

  Future<void> _seek(int target) async {
    if (!canSeek) return;
    final request = ++seekRequest;
    final value = target.clamp(0, duration);
    setState(() => pendingSeek = value);
    try {
      await _channel.invokeMethod<void>('seekTo', {
        'position': value,
        'request': request,
      });
    } on PlatformException {
      if (mounted && seekRequest == request) setState(() => pendingSeek = null);
    }
  }

  void _flashAction(IconData icon, String label) {
    actionFeedbackTimer?.cancel();
    setState(() {
      actionFeedbackIcon = icon;
      actionFeedbackLabel = label;
    });
    actionFeedbackTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) {
        setState(() {
          actionFeedbackIcon = null;
          actionFeedbackLabel = null;
        });
      }
    });
  }

  void _startSpeedBoost() {
    if (!ready ||
        !playing ||
        pip ||
        screenLocked ||
        failure != null ||
        seekGesture != null ||
        verticalActive ||
        speed >= 2.0 ||
        pointers.length > 1) {
      return;
    }
    setState(() => speedBoosting = true);
    unawaited(
      _channel.invokeMethod<void>('startSpeedBoost').catchError((Object _) {
        if (mounted && speedBoosting) setState(() => speedBoosting = false);
      }),
    );
  }

  void _stopSpeedBoost() {
    if (!speedBoosting) return;
    setState(() => speedBoosting = false);
    if (!exiting) {
      unawaited(
        _channel
            .invokeMethod<void>('stopSpeedBoost')
            .catchError((Object _) => command('setSpeed', speed)),
      );
    }
  }

  void _scheduleHideLock() {
    hideLockButton?.cancel();
    hideLockButton = Timer(const Duration(seconds: 3), () {
      hideLockButton = null;
      if (mounted && screenLocked) {
        setState(() => lockButtonVisible = false);
      }
    });
  }

  void _toggleScreenLock() {
    _cancelGestures();
    hideLockButton?.cancel();
    if (screenLocked) {
      setState(() {
        screenLocked = false;
        lockButtonVisible = false;
        controlsVisible = true;
      });
      if (immersive) _scheduleControls();
    } else {
      hideControls?.cancel();
      setState(() {
        screenLocked = true;
        controlsVisible = false;
        lockButtonVisible = true;
      });
      _scheduleHideLock();
    }
  }

  void _handleDoubleTap(double width) {
    if (!ready || pip || screenLocked || failure != null || speedBoosting) {
      return;
    }
    final x = doubleTapPosition?.dx ?? width / 2;
    if (x < width / 3) {
      if (!canSeek) return;
      _seek(max(0, displayedPosition - 10000));
      _flashAction(Icons.replay_10_rounded, '后退 10 秒');
    } else if (x > width * 2 / 3) {
      if (!canSeek) return;
      _seek(min(duration, displayedPosition + 10000));
      _flashAction(Icons.forward_10_rounded, '前进 10 秒');
    } else {
      final willPlay = !playing;
      unawaited(() async {
        if (ended) await _seek(0);
        await command(willPlay ? 'play' : 'pause');
      }());
      _flashAction(
        willPlay ? Icons.play_arrow_rounded : Icons.pause_rounded,
        willPlay ? '继续播放' : '已暂停',
      );
    }
  }

  Future<void> _applySubtitleStyle() async {
    try {
      await _channel.invokeMethod<void>('setSubtitleStyle', {
        'sizeScale': subtitleScale,
        'bottomFraction': subtitleBottom,
      });
    } on PlatformException {
      // Ignore on unsupported platforms or test harnesses without native handler.
    }
  }

  Future<void> _applyResizeMode() async {
    try {
      await _channel.invokeMethod<void>('setResizeMode', resizeMode);
    } on PlatformException {
      // Ignore on unsupported platforms or test harnesses without native handler.
    }
  }

  void _cycleResizeMode() {
    final next = nextVideoResizeMode(resizeMode);
    setState(() => resizeMode = next);
    unawaited(_applyResizeMode());
    unawaited(
      repo.db.setSetting('video_resize', next).catchError((Object _) {}),
    );
    _flashAction(
      Icons.aspect_ratio_rounded,
      '画面 · ${videoResizeModeLabel(next)}',
    );
    if (immersive) _scheduleControls();
  }

  Future<void> _pickSibling() async {
    if (siblings.length <= 1) return;
    hideControls?.cancel();
    final chosen = await showModalBottomSheet<SiblingAsset>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                '切换版本 / 分卷',
                style: Theme.of(sheet).textTheme.titleMedium,
              ),
            ),
            for (final item in siblings)
              ListTile(
                title: Text(item.displayLabel),
                subtitle: item.duration != null && item.duration! > 0
                    ? Text(playbackTime(milliseconds(item.duration)))
                    : null,
                selected: item.id == widget.id,
                trailing: item.id == widget.id
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(sheet, item),
              ),
          ],
        ),
      ),
    );
    if (!mounted || exiting) return;
    if (chosen == null || chosen.id == widget.id) {
      if (immersive) _scheduleControls();
      return;
    }
    final keepFullscreen = fullscreen;
    _closePlayer(resetWindow: !keepFullscreen);
    context.pushReplacement(
      route('/play', {
        'id': '${chosen.id}',
        'title': chosen.title,
        if (keepFullscreen) 'fullscreen': '1',
      }),
    );
  }

  void _cancelGestures({bool revertVertical = false}) {
    _stopSpeedBoost();
    final wasVertical = verticalActive;
    final wasLeft = left;
    verticalGestureId++;
    if (seekGesture == null &&
        seekPreview == null &&
        !verticalActive &&
        verticalPreviewLevel == null) {
      return;
    }
    setState(() {
      seekGesture = null;
      seekPreview = null;
      verticalActive = false;
      verticalPreviewLevel = null;
    });
    if (revertVertical && wasVertical) {
      unawaited(
        _channel
            .invokeMethod<void>(
              'restoreControlState',
              wasLeft ? 'brightness' : 'volume',
            )
            .catchError((_) {}),
      );
    }
  }

  Future<void> _startVerticalGesture(bool isLeft, double startY) async {
    final id = ++verticalGestureId;
    left = isLeft;
    verticalStartY = startY;
    verticalActive = true;
    try {
      final state = await _channel.invokeMapMethod<String, dynamic>(
        'getControlState',
      );
      if (!mounted || id != verticalGestureId || !verticalActive) return;
      final level =
          (state?[isLeft ? 'brightness' : 'volume'] as num?)?.toDouble() ?? 0.5;
      setState(() {
        verticalBaseLevel = level.clamp(isLeft ? 0.05 : 0.0, 1.0);
        verticalPreviewLevel = verticalBaseLevel;
      });
    } on PlatformException {
      if (mounted && id == verticalGestureId) {
        setState(() {
          verticalBaseLevel = 0.5;
          verticalPreviewLevel = 0.5;
        });
      }
    }
  }

  void _updateVerticalGesture(double currentY, double height) {
    if (!verticalActive || height <= 0) return;
    final span = max(160.0, height * 0.7);
    final delta = (verticalStartY - currentY) / span;
    final minLevel = left ? 0.05 : 0.0;
    final next = (verticalBaseLevel + delta).clamp(minLevel, 1.0);
    setState(() => verticalPreviewLevel = next);
    unawaited(
      _channel
          .invokeMethod<void>(left ? 'setBrightness' : 'setVolume', next)
          .catchError((_) {}),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      pointers.clear();
      _cancelGestures();
    }
  }

  void _scheduleControls() {
    hideControls?.cancel();
    hideControls = Timer(const Duration(seconds: 3), () {
      hideControls = null;
      if (mounted &&
          playing &&
          !buffering &&
          seekGesture == null &&
          slider == null &&
          !subtitleMenuOpen) {
        setState(() => controlsVisible = false);
      }
    });
  }

  void _fullscreen() {
    _cancelGestures();
    final entering = !immersive;
    hideLockButton?.cancel();
    setState(() {
      fullscreen = entering;
      screenLocked = false;
      lockButtonVisible = false;
      controlsVisible = true;
    });
    if (entering) {
      _scheduleControls();
    } else {
      hideControls?.cancel();
    }
    barsHidden = entering;
    command(entering ? 'enterFullscreen' : 'exitFullscreen');
  }

  Future<void> _save({bool forceSync = false}) async {
    if (ready && failure == null && (duration > 0 || position > 0)) {
      final finished = isPlaybackFinished(position, duration, ended);
      if (!widget.follow) {
        final shouldSync =
            forceSync ||
            finished ||
            _lastRemoteSyncAt == null ||
            DateTime.now().difference(_lastRemoteSyncAt!) >=
                const Duration(seconds: 15);
        var deltaMs = 0;
        if (shouldSync) {
          deltaMs = _watchClock.elapsedMilliseconds;
          _watchClock.reset();
          if (playing && !buffering && !exiting && !ended) {
            _watchClock.start();
          }
          _lastRemoteSyncAt = DateTime.now();
        }
        await repo.savePosition(
          widget.id,
          position,
          duration,
          finished,
          syncRemote: shouldSync,
          deltaMs: deltaMs,
        );
      } else if (widget.assetId != null && finished) {
        await repo.setWatched(widget.assetId!, true, duration: duration);
      }
      if (finished &&
          !watchedMarked &&
          (!widget.follow || widget.assetId != null)) {
        watchedMarked = true;
        if (mounted) {
          ref.read(watchedVersionProvider.notifier).state++;
        }
      }
    }
  }

  Future<void> command(String method, [Object? arg]) async {
    try {
      if (exiting && method != 'release') return;
      await _channel.invokeMethod<void>(method, arg);
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('当前设备无法完成此播放器操作')));
      }
    }
  }

  String get _subtitlePref =>
      'subtitle.${repo.api.server.display}.${widget.id}';

  Future<List<SubtitleTrack>> _tracks() async {
    final data = await repo.api.json('/api/assets/${widget.id}/subtitles');
    return objects(data['subtitles']).map(SubtitleTrack.new).toList();
  }

  Future<void> _restoreSubtitle(int generation) async {
    try {
      final saved = await repo.db.setting(_subtitlePref);
      final selected =
          saved ??
          string(
            (await repo.api.json('/api/subtitles/memory', {
              'video': 'item:${widget.id}',
            }))['selected'],
          );
      if (selected.isEmpty ||
          selected == 'off' ||
          !mounted ||
          generation != subtitleGeneration) {
        return;
      }
      final tracks = await _tracks();
      for (final track in tracks.where(
        (track) => track.id == selected && track.playable,
      )) {
        await _selectSubtitle(track, generation);
        break;
      }
    } on PeachFailure {
      // A subtitle unavailable at startup must not interrupt video playback.
    } on PlatformException {
      // The video can still play if the platform rejects the subtitle.
    }
  }

  Future<void> _selectSubtitle(
    SubtitleTrack track,
    int generation, {
    bool notifyRebuild = false,
  }) async {
    final alreadyLoaded = loadedSubtitles.containsKey(track.id);
    final Map<String, String> data;
    if (alreadyLoaded) {
      data = loadedSubtitles[track.id]!;
    } else {
      if (notifyRebuild && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('正在载入字幕…'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      final text = await repo.subtitle(widget.id, track);
      if (text == null) return;
      data = {'id': track.id, 'text': text, 'name': track.name};
    }
    if (!mounted || generation != subtitleGeneration) return;
    await _channel.invokeMethod<bool>('setSubtitle', data);
    if (!mounted || generation != subtitleGeneration) return;
    setState(() {
      selectedSubtitle = track.id;
      loadedSubtitles[track.id] = data;
    });
  }

  Future<void> _subtitles() async {
    if (subtitleMenuOpen) return;
    subtitleMenuOpen = true;
    try {
      final tracks = await _tracks();
      if (!mounted || exiting) return;
      final choice = await showModalBottomSheet<Object>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (sheetContext, setSheetState) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Text(
                    '字幕',
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                ),
                ListTile(
                  title: const Text('关闭字幕'),
                  selected: selectedSubtitle == 'off',
                  trailing: selectedSubtitle == 'off'
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.pop(sheetContext, 'off'),
                ),
                if (tracks.isEmpty) const ListTile(title: Text('没有可用的外挂字幕')),
                for (final track in tracks)
                  Builder(
                    builder: (context) {
                      final active = isSubtitleTrackSelected(
                        track,
                        selectedSubtitle,
                      );
                      final details = subtitleTrackDetails(track, tracks);
                      return ListTile(
                        title: Text(track.name),
                        subtitle: details.isEmpty
                            ? null
                            : Text(
                                details,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                        selected: active,
                        trailing: active ? const Icon(Icons.check) : null,
                        enabled: track.playable,
                        onTap: track.playable
                            ? () => Navigator.pop(sheetContext, track)
                            : null,
                      );
                    },
                  ),
                const Divider(height: 16),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '字幕字号',
                        style: Theme.of(sheetContext).textTheme.labelLarge,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final (label, scale) in const [
                            ('偏小', 0.85),
                            ('标准', 1.0),
                            ('偏大', 1.25),
                            ('特大', 1.5),
                          ])
                            ChoiceChip(
                              label: Text(label),
                              selected: (subtitleScale - scale).abs() < 0.01,
                              onSelected: (_) {
                                subtitleScale = scale;
                                setSheetState(() {});
                                unawaited(_applySubtitleStyle());
                                unawaited(
                                  repo.db
                                      .setSetting('subtitle_scale', '$scale')
                                      .catchError((Object _) {}),
                                );
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '字幕位置',
                        style: Theme.of(sheetContext).textTheme.labelLarge,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final (label, bottom) in const [
                            ('常规', 0.08),
                            ('抬高', 0.16),
                          ])
                            ChoiceChip(
                              label: Text(label),
                              selected: (subtitleBottom - bottom).abs() < 0.01,
                              onSelected: (_) {
                                subtitleBottom = bottom;
                                setSheetState(() {});
                                unawaited(_applySubtitleStyle());
                                unawaited(
                                  repo.db
                                      .setSetting('subtitle_bottom', '$bottom')
                                      .catchError((Object _) {}),
                                );
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      if (choice == null || !mounted) return;
      final generation = ++subtitleGeneration;
      if (choice == 'off') {
        await _channel.invokeMethod<void>('clearSubtitle');
        if (!mounted || exiting) return;
        setState(() => selectedSubtitle = 'off');
        await repo.db.setSetting(_subtitlePref, 'off');
      } else if (choice is SubtitleTrack) {
        await _selectSubtitle(choice, generation, notifyRebuild: true);
        if (mounted && selectedSubtitle == choice.id) {
          await repo.db.setSetting(_subtitlePref, choice.id);
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(errorText(error))));
      }
    } finally {
      subtitleMenuOpen = false;
    }
  }

  void _closePlayer({bool resetWindow = true}) {
    if (exiting) return;
    exiting = true;
    speedBoosting = false;
    subtitleGeneration++;
    verticalGestureId++;
    hideControls?.cancel();
    hideLockButton?.cancel();
    actionFeedbackTimer?.cancel();
    _watchClock.stop();
    unawaited(_save(forceSync: true));
    unawaited(subscription?.cancel());
    if (identical(_owner, this)) {
      _owner = null;
      unawaited(command('release', resetWindow));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _closePlayer();
    super.dispose();
  }

  Text _time(int value) => Text(
    playbackTime(value),
    style: TextStyle(
      color: immersive ? Colors.white : null,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    if (landscape != isLandscape) {
      landscape = isLandscape;
      if (isLandscape && !pip) {
        controlsVisible = true;
        if (playing) _scheduleControls();
      } else if (!fullscreen) {
        hideControls?.cancel();
        hideLockButton?.cancel();
        screenLocked = false;
        lockButtonVisible = false;
        controlsVisible = true;
      }
    }
    final isImmersive = immersive;
    if (!exiting && !pip && barsHidden != isImmersive) {
      barsHidden = isImmersive;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !exiting) {
          unawaited(command(isImmersive ? 'hideSystemBars' : 'showSystemBars'));
        }
      });
    }
    final video = ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!exiting)
            PlatformViewLink(
              key: _videoKey,
              viewType: 'app.peachcine.android/video',
              surfaceFactory: (_, controller) => AndroidViewSurface(
                controller: controller as AndroidViewController,
                gestureRecognizers:
                    const <Factory<OneSequenceGestureRecognizer>>{},
                hitTestBehavior: PlatformViewHitTestBehavior.transparent,
              ),
              onCreatePlatformView: (params) =>
                  PlatformViewsService.initExpensiveAndroidView(
                      id: params.id,
                      viewType: 'app.peachcine.android/video',
                      layoutDirection: TextDirection.ltr,
                      onFocus: () => params.onFocusChanged(true),
                    )
                    ..addOnPlatformViewCreatedListener(
                      params.onPlatformViewCreated,
                    )
                    ..create(),
            ),
          if (!pip)
            LayoutBuilder(
              builder: (context, bounds) {
                bool inGestureArea(double x) =>
                    x >= 24 && x <= bounds.maxWidth - 24;
                return Listener(
                  onPointerDown: (event) {
                    pointers.add(event.pointer);
                    if (pointers.length > 1) _cancelGestures();
                  },
                  onPointerUp: (event) => pointers.remove(event.pointer),
                  onPointerCancel: (event) {
                    pointers.remove(event.pointer);
                    _cancelGestures();
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    dragStartBehavior: DragStartBehavior.down,
                    onTap: isImmersive
                        ? () {
                            if (screenLocked) {
                              setState(
                                () => lockButtonVisible = !lockButtonVisible,
                              );
                              if (lockButtonVisible) _scheduleHideLock();
                            } else {
                              setState(
                                () => controlsVisible = !controlsVisible,
                              );
                              if (controlsVisible) _scheduleControls();
                            }
                          }
                        : null,
                    onDoubleTapDown: (details) {
                      doubleTapPosition = details.localPosition;
                    },
                    onDoubleTap: () => _handleDoubleTap(bounds.maxWidth),
                    onLongPressStart: (_) => _startSpeedBoost(),
                    onLongPressEnd: (_) => _stopSpeedBoost(),
                    onLongPressCancel: _stopSpeedBoost,
                    onHorizontalDragStart: (event) {
                      final x = event.localPosition.dx;
                      if (canSeek &&
                          !speedBoosting &&
                          slider == null &&
                          pointers.length == 1 &&
                          inGestureArea(x)) {
                        seekGesture = SeekGesture(
                          pendingSeek ?? position,
                          x,
                          duration,
                        );
                      }
                    },
                    onHorizontalDragUpdate: (event) {
                      if (seekGesture == null) return;
                      setState(
                        () => seekPreview = seekGesture!.target(
                          event.localPosition.dx,
                        ),
                      );
                    },
                    onHorizontalDragEnd: (_) {
                      final target = seekPreview;
                      _cancelGestures();
                      if (target != null) _seek(target);
                    },
                    onHorizontalDragCancel: _cancelGestures,
                    onVerticalDragStart: (event) {
                      final x = event.localPosition.dx;
                      if (ready &&
                          !screenLocked &&
                          !speedBoosting &&
                          pointers.length == 1 &&
                          slider == null &&
                          seekGesture == null &&
                          inGestureArea(x)) {
                        unawaited(
                          _startVerticalGesture(
                            x < bounds.maxWidth / 2,
                            event.localPosition.dy,
                          ),
                        );
                      }
                    },
                    onVerticalDragUpdate: (event) {
                      if (verticalActive &&
                          pointers.length <= 1 &&
                          slider == null) {
                        _updateVerticalGesture(
                          event.localPosition.dy,
                          bounds.maxHeight,
                        );
                      }
                    },
                    onVerticalDragEnd: (_) => _cancelGestures(),
                    onVerticalDragCancel: () =>
                        _cancelGestures(revertVertical: true),
                  ),
                );
              },
            ),
          if (!pip &&
              (dialing || buffering) &&
              failure == null &&
              seekPreview == null &&
              slider == null)
            const IgnorePointer(
              child: Center(child: CircularProgressIndicator()),
            ),
          if (!pip && !widget.follow && (seekPreview != null || slider != null))
            IgnorePointer(
              child: Align(
                alignment: isImmersive
                    ? const Alignment(0, -0.38)
                    : Alignment.topCenter,
                child: TimelinePreview(
                  index: timeline ??= _index(),
                  repo: repo,
                  id: widget.id,
                  position: displayedPosition,
                ),
              ),
            ),
          if (!pip && seekPreview != null && seekGesture != null)
            IgnorePointer(
              child: Center(
                child: Semantics(
                  liveRegion: true,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      child: Text(
                        '${seekPreview! > seekGesture!.startMs ? '+' : '−'}${playbackTime((seekPreview! - seekGesture!.startMs).abs())}  ·  ${playbackTime(seekPreview!)}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (!pip && seekPreview == null && verticalPreviewLevel != null)
            IgnorePointer(
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          left
                              ? Icons.brightness_6_outlined
                              : verticalPreviewLevel! <= 0.001
                              ? Icons.volume_off
                              : Icons.volume_up,
                          color: Colors.white,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${left ? '亮度' : '音量'} ${(verticalPreviewLevel! * 100).round()}%',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (!pip && speedBoosting)
            IgnorePointer(
              child: Align(
                alignment: const Alignment(0, -0.72),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.fast_forward_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                        const SizedBox(width: 6),
                        const Text(
                          '2× 倍速播放中',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (!pip &&
              seekPreview == null &&
              verticalPreviewLevel == null &&
              actionFeedbackLabel != null)
            IgnorePointer(
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (actionFeedbackIcon != null) ...[
                          Icon(
                            actionFeedbackIcon,
                            color: Colors.white,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                        ],
                        Text(
                          actionFeedbackLabel!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (!pip && failure != null)
            ColoredBox(
              color: Colors.black87,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    errorText(failure!),
                    style: const TextStyle(color: Colors.white),
                  ),
                  if (screenLocked)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        '屏幕已锁定，解锁后可重试',
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    )
                  else ...[
                    if (failure is PeachFailure &&
                        (failure as PeachFailure).status == 401)
                      TextButton(
                        onPressed: () {
                          context.pop();
                          context.push('/server');
                        },
                        child: const Text('重新填写 Token'),
                      )
                    else
                      TextButton(onPressed: _start, child: const Text('重新播放')),
                    if (plan?.fallback != null && overridePath == null)
                      TextButton(
                        onPressed: () => _start(
                          retryAt: position > 0 ? position : null,
                          alternate: plan!.fallback!,
                        ),
                        child: const Text('切换备用播放源'),
                      ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showCodec && decoder.isNotEmpty)
          InkWell(
            onTap: _showTiming,
            child: Text(
              [protocol, decoder, codec].where((s) => s.isNotEmpty).join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        Row(
          children: [
            _time(displayedPosition),
            Expanded(
              child: Slider(
                value: displayedPosition.toDouble().clamp(
                  0.0,
                  max(1, duration).toDouble(),
                ),
                max: max(1, duration).toDouble(),
                semanticFormatterCallback: (value) =>
                    spokenPlaybackTime(value.round()),
                onChanged: canSeek && seekGesture == null
                    ? (value) => setState(() => slider = value)
                    : null,
                onChangeEnd: (value) {
                  setState(() => slider = null);
                  _seek(value.round());
                  if (isImmersive) _scheduleControls();
                },
              ),
            ),
            _time(duration),
          ],
        ),
        PlayerControlBar(
          ready: ready,
          playing: playing,
          canSeek: canSeek,
          fullscreen: isImmersive,
          showSubtitle: !widget.follow,
          subtitleActive: selectedSubtitle != null && selectedSubtitle != 'off',
          speed: speed,
          onPlayPause: () async {
            if (ended) await _seek(0);
            await command(playing ? 'pause' : 'play');
          },
          onReplay10: () => _seek(max(0, displayedPosition - 10000)),
          onForward10: () => _seek(min(duration, displayedPosition + 10000)),
          onSpeedOpened: () => hideControls?.cancel(),
          onSpeedCanceled: _scheduleControls,
          onSpeedSelected: (value) {
            setState(() => speed = value);
            command('setSpeed', value);
            unawaited(
              repo.db
                  .setSetting('playback_speed', '$value')
                  .catchError((Object _) {}),
            );
            _scheduleControls();
          },
          onSubtitle: _subtitles,
          onFullscreen: _fullscreen,
          onPip: () => command('enterPip'),
        ),
      ],
    );
    return PopScope(
      canPop: !isImmersive || pip,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          if (!exiting) {
            setState(_closePlayer);
          }
          return;
        }
        if (isImmersive) {
          if (screenLocked) {
            setState(() => lockButtonVisible = true);
            _scheduleHideLock();
            _flashAction(Icons.lock_rounded, '屏幕已锁定，请点左侧解锁');
          } else {
            _fullscreen();
          }
        }
      },
      child: Scaffold(
        backgroundColor: pip || isImmersive ? Colors.black : null,
        appBar: pip || isImmersive
            ? null
            : AppBar(
                title: Text(widget.title.isEmpty ? '播放器' : widget.title),
                actions: [
                  if (siblings.length > 1)
                    IconButton(
                      tooltip: '版本 / 分卷',
                      onPressed: ready ? _pickSibling : null,
                      icon: const Icon(Icons.layers_outlined),
                    ),
                  IconButton(
                    tooltip: '画面比例 · ${videoResizeModeLabel(resizeMode)}',
                    onPressed: ready ? _cycleResizeMode : null,
                    icon: Icon(
                      resizeMode == 'zoom'
                          ? Icons.fit_screen_rounded
                          : resizeMode == 'fill'
                          ? Icons.open_in_full_rounded
                          : Icons.aspect_ratio_rounded,
                    ),
                  ),
                ],
              ),
        body: pip
            ? video
            : isImmersive
            ? Stack(
                fit: StackFit.expand,
                children: [
                  video,
                  if (!screenLocked &&
                      (controlsVisible ||
                          !playing ||
                          buffering ||
                          slider != null)) ...[
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      child: Theme(
                        data: PeachTheme.dark,
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.black87, Colors.transparent],
                            ),
                          ),
                          child: SafeArea(
                            bottom: false,
                            minimum: const EdgeInsets.symmetric(horizontal: 8),
                            child: Row(
                              children: [
                                IconButton(
                                  tooltip: '退出全屏',
                                  color: Colors.white,
                                  onPressed: _fullscreen,
                                  icon: const Icon(Icons.arrow_back),
                                ),
                                Expanded(
                                  child: Text(
                                    widget.title.isEmpty ? '播放器' : widget.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (siblings.length > 1)
                                  IconButton(
                                    tooltip: '版本 / 分卷',
                                    color: Colors.white,
                                    onPressed: ready ? _pickSibling : null,
                                    icon: const Icon(Icons.layers_outlined),
                                  ),
                                IconButton(
                                  tooltip:
                                      '画面比例 · ${videoResizeModeLabel(resizeMode)}',
                                  color: Colors.white,
                                  onPressed: ready ? _cycleResizeMode : null,
                                  icon: Icon(
                                    resizeMode == 'zoom'
                                        ? Icons.fit_screen_rounded
                                        : resizeMode == 'fill'
                                        ? Icons.open_in_full_rounded
                                        : Icons.aspect_ratio_rounded,
                                  ),
                                ),
                                IconButton(
                                  tooltip: '锁定屏幕',
                                  color: Colors.white,
                                  onPressed: _toggleScreenLock,
                                  icon: const Icon(Icons.lock_open_rounded),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: Theme(
                        data: PeachTheme.dark,
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, Colors.black87],
                            ),
                          ),
                          child: SafeArea(
                            top: false,
                            minimum: const EdgeInsets.symmetric(horizontal: 12),
                            child: DefaultTextStyle.merge(
                              style: const TextStyle(color: Colors.white),
                              child: controls,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (screenLocked && lockButtonVisible)
                    Positioned(
                      left: 16,
                      top: 0,
                      bottom: 0,
                      child: SafeArea(
                        child: Center(
                          child: Material(
                            color: Colors.black87,
                            shape: const CircleBorder(),
                            child: IconButton(
                              tooltip: '解锁屏幕',
                              color: Colors.white,
                              onPressed: _toggleScreenLock,
                              icon: const Icon(Icons.lock_rounded),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              )
            : SafeArea(
                child: Column(
                  children: [
                    Flexible(
                      child: LayoutBuilder(
                        builder: (context, bounds) => SizedBox(
                          width: bounds.maxWidth,
                          height: min(
                            bounds.maxHeight,
                            bounds.maxWidth * 9 / 16,
                          ),
                          child: ColoredBox(
                            color: Colors.black,
                            child: Center(
                              child: AspectRatio(
                                aspectRatio: 16 / 9,
                                child: video,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: controls,
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

bool isPlaybackFinished(int positionMs, int durationMs, bool ended) =>
    ended || (durationMs >= 60000 && positionMs >= (durationMs * 0.95).round());

String nextVideoResizeMode(String current) => switch (current) {
  'fit' => 'zoom',
  'zoom' => 'fill',
  _ => 'fit',
};

String videoResizeModeLabel(String mode) => switch (mode) {
  'zoom' => '铺满裁切',
  'fill' => '拉伸',
  _ => '适应',
};

bool isSubtitleTrackSelected(SubtitleTrack track, String? selectedSubtitle) =>
    track.playable && selectedSubtitle != null && selectedSubtitle == track.id;

String subtitleTrackDetails(SubtitleTrack track, List<SubtitleTrack> all) => [
  if (track.format.isNotEmpty) track.format.toUpperCase(),
  if (!track.playable) track.note.isEmpty ? '暂不支持此字幕文件' : track.note,
  if (track.fileName.isNotEmpty &&
      all.where((other) => other.name == track.name).length > 1)
    track.fileName,
].join(' · ');

class PlayerControlBar extends StatelessWidget {
  const PlayerControlBar({
    required this.ready,
    required this.playing,
    required this.canSeek,
    required this.fullscreen,
    required this.showSubtitle,
    required this.subtitleActive,
    required this.speed,
    required this.onPlayPause,
    required this.onReplay10,
    required this.onForward10,
    required this.onSpeedOpened,
    required this.onSpeedCanceled,
    required this.onSpeedSelected,
    required this.onSubtitle,
    required this.onFullscreen,
    required this.onPip,
    super.key,
  });

  final bool ready, playing, canSeek, fullscreen, showSubtitle, subtitleActive;
  final double speed;
  final VoidCallback onPlayPause,
      onReplay10,
      onForward10,
      onSpeedOpened,
      onSpeedCanceled,
      onSubtitle,
      onFullscreen,
      onPip;
  final ValueChanged<double> onSpeedSelected;

  @override
  Widget build(BuildContext context) {
    final compact = VisualDensity.compact;
    const constraints = BoxConstraints(minWidth: 40, minHeight: 44);
    final accent = Theme.of(context).colorScheme.primary;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        IconButton(
          tooltip: playing ? '暂停' : '播放',
          visualDensity: compact,
          constraints: constraints,
          onPressed: ready ? onPlayPause : null,
          icon: Icon(playing ? Icons.pause : Icons.play_arrow),
        ),
        IconButton(
          tooltip: '后退 10 秒',
          visualDensity: compact,
          constraints: constraints,
          onPressed: canSeek ? onReplay10 : null,
          icon: const Icon(Icons.replay_10),
        ),
        IconButton(
          tooltip: '前进 10 秒',
          visualDensity: compact,
          constraints: constraints,
          onPressed: canSeek ? onForward10 : null,
          icon: const Icon(Icons.forward_10),
        ),
        PopupMenuButton<double>(
          tooltip: '播放倍速',
          enabled: ready,
          initialValue: speed,
          itemBuilder: (_) => [
            for (final value in [0.75, 1.0, 1.25, 1.5, 2.0])
              CheckedPopupMenuItem(
                value: value,
                checked: speed == value,
                child: Text('$value×'),
              ),
          ],
          onOpened: onSpeedOpened,
          onCanceled: onSpeedCanceled,
          onSelected: onSpeedSelected,
          child: ConstrainedBox(
            constraints: constraints,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  '${speed == speed.roundToDouble() ? speed.toInt() : speed}×',
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (showSubtitle)
          IconButton(
            tooltip: '字幕',
            visualDensity: compact,
            constraints: constraints,
            onPressed: ready ? onSubtitle : null,
            color: subtitleActive ? accent : null,
            icon: Icon(
              subtitleActive ? Icons.subtitles : Icons.subtitles_outlined,
            ),
          ),
        IconButton(
          tooltip: fullscreen ? '退出全屏' : '全屏',
          visualDensity: compact,
          constraints: constraints,
          onPressed: onFullscreen,
          icon: Icon(fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
        ),
        IconButton(
          tooltip: '画中画',
          visualDensity: compact,
          constraints: constraints,
          onPressed: ready ? onPip : null,
          icon: const Icon(Icons.picture_in_picture_alt),
        ),
      ],
    );
  }
}
