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
    this.previewPath,
    super.key,
  });
  final int id, initial;
  final int? assetId, media;
  final String title;
  final bool follow;
  final bool initialFullscreen;
  final String? previewPath;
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
      playWhenReady = false,
      buffering = false,
      seeking = false,
      seekLoading = false,
      ended = false,
      fullscreen = false,
      landscape = false,
      barsHidden = false,
      pip = false,
      showCodec = false,
      dialing = false,
      exiting = false;
  bool _openingRelated = false;
  bool _resumeWhenReady = false;
  Future<void>? _pendingSetMedia;
  bool _pendingSetMediaAutoPlay = false;
  String decoder = '', codec = '';
  StreamPlan? plan;
  double? slider;
  double speed = 1;
  bool speedLoaded = false;
  bool speedBoosting = false;
  double subtitleScale = 1.0;
  double subtitleBottom = 0.08;
  int subtitleOffsetMs = 0;
  Timer? subtitleOffsetTimer;
  final _subtitleOps = SubtitleOffsetCoordinator();
  VoidCallback? _refreshSubtitleSheet;
  String resizeMode = 'fit';
  int seekStepSeconds = defaultSeekStepSeconds;
  List<SiblingAsset> siblings = const [];
  SiblingAsset? upNextSibling;
  int upNextCountdown = 0;
  bool upNextDismissed = false;
  Timer? upNextTimer;
  bool screenLocked = false;
  bool lockButtonVisible = false;
  Timer? hideLockButton;
  Offset? doubleTapPosition;
  IconData? actionFeedbackIcon;
  String? actionFeedbackLabel;
  Timer? actionFeedbackTimer;
  bool watchedMarked = false;
  int climaxCount = 0;
  bool climaxBusy = false;
  int _companionGen = 0;
  List<Asset> relatedItems = const [];
  final _watchClock = Stopwatch();
  int _pendingSeeks = 0;
  int _mediaGeneration = -1;
  String? _assetCode;
  static String? _cachedDecodeCapabilities;
  bool get _isPreviewRoute => widget.previewPath != null;
  bool get isPreview => isValidPreviewVideoPath(widget.previewPath);
  int? get _targetAssetId =>
      _isPreviewRoute ? null : (widget.follow ? widget.assetId : widget.id);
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
  final appliedSubtitleOffsets = <String, int>{};
  int subtitleGeneration = 0;
  int _localSubtitleEditGen = 0;
  bool subtitleMenuOpen = false;
  bool audioMenuOpen = false;
  bool siblingMenuOpen = false;
  bool timingMenuOpen = false;
  bool speedMenuOpen = false;
  bool _appForeground = true;
  bool get _anyModalMenuOpen =>
      subtitleMenuOpen ||
      audioMenuOpen ||
      siblingMenuOpen ||
      timingMenuOpen ||
      speedMenuOpen;
  bool get _canAutoAdvance =>
      mounted &&
      !exiting &&
      _appForeground &&
      !widget.follow &&
      !isPreview &&
      ended &&
      slider == null &&
      seekGesture == null &&
      pendingSeek == null &&
      !subtitleMenuOpen &&
      !_anyModalMenuOpen &&
      !screenLocked &&
      !pip &&
      failure == null &&
      (ModalRoute.of(context)?.isCurrent ?? true);
  bool get canSeek =>
      ready && duration > 0 && failure == null && !pip && !screenLocked;
  bool get displayPlaying => !ended && (playing || playWhenReady);
  bool get immersive => fullscreen || (!pip && landscape);
  int get displayedPosition =>
      slider?.round() ?? seekPreview ?? pendingSeek ?? position;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appForeground =
        lifecycle == null || lifecycle == AppLifecycleState.resumed;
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
    if (!_isPreviewRoute) {
      unawaited(_loadCompanion());
    }
  }

  Future<void> _loadCompanion() async {
    final aid = _targetAssetId;
    if (aid == null) return;
    await _refreshCompanionLocal();
    if (!mounted || exiting) return;
    try {
      final result = await repo.detail(aid);
      final code = result.detail.asset.code?.trim();
      if (code != null && code.isNotEmpty) {
        _assetCode = code;
      }
      await _refreshCompanionLocal();
    } catch (_) {}
    if (!mounted || exiting) return;
    try {
      final rel = await repo.api.json('/api/related', {
        'id': '$aid',
        'limit': '12',
      });
      final parsed = <Asset>[];
      for (final row in objects(rel['items'])) {
        if (row['id'] is! int || row['id'] == aid) continue;
        try {
          parsed.add(Asset.fromJson(row));
        } catch (_) {}
      }
      if (mounted && !exiting) {
        setState(() => relatedItems = parsed);
      }
    } catch (_) {}
  }

  Future<void> _refreshCompanionLocal() async {
    final aid = _targetAssetId;
    if (aid == null || !mounted || exiting) return;
    final gen = ++_companionGen;
    try {
      final o = await repo.climaxCount(aid);
      if (mounted && !exiting && gen == _companionGen) {
        setState(() => climaxCount = o);
      }
    } catch (_) {}
  }

  Future<void> _recordClimax(int delta) async {
    final aid = _targetAssetId;
    if (aid == null || climaxBusy) return;
    if (delta < 0 && climaxCount <= 0) return;
    setState(() => climaxBusy = true);
    try {
      _companionGen++;
      final next = await repo.recordClimax(aid, delta: delta);
      if (!mounted) return;
      setState(() => climaxCount = next);
      _flashAction(
        delta > 0 ? Icons.local_fire_department_rounded : Icons.undo_rounded,
        delta > 0 ? '已记一次高潮（共 $next 次）' : '已撤销一次（当前 $next 次）',
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(errorText(error))));
      }
    } finally {
      if (mounted) setState(() => climaxBusy = false);
    }
  }

  bool autoDecoder = false;
  bool softwareRetry = false;
  bool usedDecodeCapabilities = false;
  bool decodeFallback = false;
  Future<Json>? timeline;
  int _timelineGen = 0;
  bool _timelineHasTiles = false;
  bool _timelineFailedTransient = false;
  DateTime? _timelineFetchedAt;
  static const _timelineErrorRetryCooldown = Duration(seconds: 5);
  static const _timelineEmptyRetryCooldown = Duration(seconds: 30);
  bool get _supportsTimelinePreview => !widget.follow && !isPreview;
  String? overridePath;
  bool recorded = false;
  int startupPosition = 0;
  Future<Json> _index() {
    final gen = ++_timelineGen;
    _timelineFetchedAt = null;
    return repo.api
        .json('/api/timeline', {'id': '${widget.id}'})
        .then((meta) {
          if (gen != _timelineGen) return meta;
          _timelineFetchedAt = DateTime.now();
          _timelineFailedTransient = false;
          _timelineHasTiles =
              timelineTile(meta, widget.id, 0) != null ||
              timelineTile(object(meta['fallback']), widget.id, 0) != null;
          return meta;
        })
        .catchError((Object error) {
          if (gen != _timelineGen) return <String, dynamic>{};
          _timelineFetchedAt = DateTime.now();
          _timelineHasTiles = false;
          _timelineFailedTransient =
              !(error is PeachFailure && error.status == 404);
          return <String, dynamic>{};
        });
  }

  Future<Json> _ensureTimeline({bool retryIfStale = false}) {
    if (!_supportsTimelinePreview) {
      return Future.value(const <String, dynamic>{});
    }
    if (retryIfStale &&
        timeline != null &&
        !_timelineHasTiles &&
        _timelineFetchedAt != null) {
      final cooldown = _timelineFailedTransient
          ? _timelineErrorRetryCooldown
          : _timelineEmptyRetryCooldown;
      if (DateTime.now().difference(_timelineFetchedAt!) >= cooldown) {
        _timelineFetchedAt = null;
        timeline = null;
      }
    }
    return timeline ??= _index();
  }

  final startupClock = Stopwatch();
  int? planMs, prepareMs, responseMs, firstFrameMs;
  int aheadMs = 0;
  String protocol = '';
  Future<String> _decodeCapabilities() async {
    final cached = _cachedDecodeCapabilities;
    if (cached != null) return cached;
    try {
      final detected =
          await _channel.invokeMethod<String>('getDecodeCapabilities') ?? '';
      return _cachedDecodeCapabilities = detected;
    } catch (_) {
      return '';
    }
  }

  Future<StreamPlan?> _resolvePlan(
    bool reuse, {
    bool allowDecodeCaps = true,
  }) async {
    if (widget.follow || isPreview) return null;
    if (reuse && plan != null) return plan;
    final random = Random.secure();
    final session = List.generate(
      18,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final decodeCaps = allowDecodeCaps ? await _decodeCapabilities() : '';
    usedDecodeCapabilities = decodeCaps.isNotEmpty;
    final result = StreamPlan(
      await repo.api.json('/api/stream-plan', {
        'id': '${widget.id}',
        'session': session,
        if (decodeCaps.isNotEmpty) 'decode': decodeCaps,
      }),
    );
    planMs = startupClock.elapsedMilliseconds;
    return result;
  }

  Future<int> _resumeAt(int? retryAt) async {
    if (retryAt != null) return retryAt;
    if (widget.follow || isPreview) return 0;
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
  Future<void> _showTiming() async {
    if (timingMenuOpen || exiting) return;
    _cancelGestures();
    _cancelUpNext(dismissed: true);
    timingMenuOpen = true;
    hideControls?.cancel();
    try {
      await showModalBottomSheet<void>(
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
    } finally {
      timingMenuOpen = false;
      if (mounted && !exiting && immersive) _scheduleControls();
    }
  }

  Future<void> _start({
    int? retryAt,
    String? alternate,
    bool dropDecodeCaps = false,
  }) async {
    if (dialing || exiting) return;
    _cancelUpNext();
    upNextDismissed = false;
    subtitleOffsetTimer?.cancel();
    subtitleOffsetTimer = null;
    _subtitleOps.bumpEpoch();
    startupClock
      ..reset()
      ..start();
    planMs = prepareMs = responseMs = firstFrameMs = null;
    aheadMs = 0;
    decoder = codec = protocol = '';
    setState(() {
      dialing = true;
      ready = false;
      playing = false;
      playWhenReady = false;
      buffering = false;
      seeking = false;
      seekLoading = false;
      failure = null;
      pendingSeek = null;
      seekRequest = 0;
      subtitleOffsetMs = 0;
      if (alternate != null) overridePath = alternate;
      if (retryAt == null && alternate == null) overridePath = null;
      if (retryAt == null) {
        softwareRetry = false;
        decodeFallback = false;
      }
      if (dropDecodeCaps) {
        plan = null;
        overridePath = null;
      }
    });
    try {
      if (widget.previewPath != null && !isPreview) {
        throw const PeachFailure('预告片地址无效');
      }
      final db = repo.db;
      final restoreGeneration = ++subtitleGeneration;
      late final StreamPlan? resolved;
      late final int initial;
      String? show,
          background,
          savedSpeed,
          savedSubScale,
          savedSubBottom,
          savedResize,
          savedSeekStep;
      // Preserve the original PeachFailure (especially 401) on the error path.
      await Future.wait<void>([
        _resolvePlan(
          (retryAt != null || alternate != null) && !dropDecodeCaps,
          allowDecodeCaps: !decodeFallback && !dropDecodeCaps,
        ).then((value) {
          resolved = value;
        }),
        _resumeAt(retryAt).then((value) {
          initial = value;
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
        db.setting('seek_step').then((value) {
          savedSeekStep = value;
        }),
      ], eagerError: true);
      if (!mounted || exiting) return;
      plan = resolved;
      const decoderMode = 'hardware';
      autoDecoder = true;
      showCodec = show == 'true';
      final allowBackground = background == 'true';
      seekStepSeconds = parseSeekStepSeconds(savedSeekStep);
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
      Map<String, String>? initialSubtitlePayload;
      var restoredOffsetMs = 0;
      loadedSubtitles.clear();
      appliedSubtitleOffsets.clear();
      if (!widget.follow && !isPreview) {
        selectedSubtitle = await db.setting(_subtitlePref);
        initialSubtitle = selectedSubtitle == null || selectedSubtitle == 'off'
            ? null
            : await repo.cachedSubtitle(widget.id, selectedSubtitle!);
        if (initialSubtitle != null) {
          final subId = initialSubtitle['id']!;
          restoredOffsetMs = await _loadSavedSubtitleOffset(subId);
          loadedSubtitles[subId] = initialSubtitle;
          appliedSubtitleOffsets[subId] = restoredOffsetMs;
          initialSubtitlePayload = restoredOffsetMs == 0
              ? initialSubtitle
              : {
                  'id': subId,
                  'name': initialSubtitle['name']!,
                  'text': shiftWebVtt(
                    initialSubtitle['text']!,
                    restoredOffsetMs / 1000.0,
                  ),
                };
        }
      }
      if (!mounted || exiting || !identical(_owner, this)) return;
      if (subtitleOffsetMs != restoredOffsetMs) {
        setState(() => subtitleOffsetMs = restoredOffsetMs);
      }
      await _channel.invokeMethod<void>('initializePlayer', {
        'origin': repo.api.server.origin.toString(),
        'token': repo.api.playbackHeaders['X-Token'],
        'decoder': softwareRetry ? 'software' : decoderMode,
        'background': allowBackground,
        'previewOnly': isPreview,
      });
      if (!mounted || exiting || !identical(_owner, this)) return;
      await _applySubtitleStyle();
      await _applyResizeMode();
      if (!mounted || exiting || !identical(_owner, this)) return;
      prepareMs = startupClock.elapsedMilliseconds;
      final autoPlay = !_openingRelated;
      final setMediaFuture = _setMedia(
        isPreview
            ? widget.previewPath!
            : widget.follow
            ? route('/follow-stream', {
                'id': '${widget.id}',
                if (widget.media != null) 'media': '${widget.media}',
              })
            : overridePath ?? plan!.path,
        initial,
        initialSubtitle: initialSubtitlePayload,
        autoPlay: autoPlay,
      );
      _pendingSetMedia = setMediaFuture;
      _pendingSetMediaAutoPlay = autoPlay;
      try {
        await setMediaFuture;
      } finally {
        if (identical(_pendingSetMedia, setMediaFuture)) {
          _pendingSetMedia = null;
          _pendingSetMediaAutoPlay = false;
        }
      }
      if (!mounted || exiting || !identical(_owner, this)) return;
      final willPlayOnReady = autoPlay && !_openingRelated;
      setState(() {
        dialing = false;
        ready = true;
        playWhenReady = willPlayOnReady;
        position = initial;
        lastSaved = initial;
      });
      if (_openingRelated && autoPlay) {
        unawaited(command('pause'));
      } else if (!autoPlay && _resumeWhenReady) {
        _resumeWhenReady = false;
        if (_appForeground &&
            !pip &&
            !screenLocked &&
            !ended &&
            failure == null &&
            (ModalRoute.of(context)?.isCurrent ?? true)) {
          setState(() => playWhenReady = true);
          unawaited(command('play'));
        }
      }
      if (speed != 1.0) unawaited(command('setSpeed', speed));

      if (!widget.follow && !isPreview && !recorded) {
        recorded = true;
        unawaited(
          repo.recordPlay(widget.id, initial, widget.title).catchError((
            Object _,
          ) {
            recorded = false;
          }),
        );
      }
      if (!widget.follow &&
          !_isPreviewRoute &&
          !exiting &&
          identical(_owner, this)) {
        unawaited(_restoreSubtitle(restoreGeneration));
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
                    _maybeStartUpNextCountdown();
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
    bool autoPlay = true,
  }) async {
    final hls =
        path.contains('.m3u8') ||
        (!widget.follow &&
            !isPreview &&
            path == plan?.path &&
            plan?.protocol == 'hls');
    protocol = hls
        ? 'HLS'
        : isPreview
        ? '预告片'
        : widget.follow
        ? '关注视频'
        : 'Range';
    final generation = await _channel.invokeMethod<int>('setMedia', {
      'url': repo.api.server.resolve(path).toString(),
      'title': widget.title,
      'hls': hls,
      'startPositionMs': initial,
      'autoPlay': autoPlay,
      'subtitlesOff': isPreview || selectedSubtitle == 'off',
      'subtitle': ?initialSubtitle,
    });
    if (generation != null) _mediaGeneration = generation;
  }

  void _onEvent(dynamic message) {
    if (!mounted ||
        exiting ||
        !ready ||
        !identical(_owner, this) ||
        message is! Map) {
      return;
    }
    // 丢弃旧媒体的迟到事件：全局事件流可能混入上一部作品尚未消费完的事件，
    // 仅当已拿到本媒体代次后才严格校验，避免首个事件在代次回填前被误丢。
    final eventGeneration = integer(message['mediaGeneration']);
    if (eventGeneration != null &&
        _mediaGeneration >= 0 &&
        eventGeneration != _mediaGeneration) {
      return;
    }
    final wasEnded = ended;
    final wasDisplayPlaying = displayPlaying;
    final start = prepareMs ?? 0;
    final response = integer(message['responseMs']);
    final frame = integer(message['firstFrameMs']);
    if (response != null) responseMs = start + response;
    if (frame != null && firstFrameMs == null) {
      firstFrameMs = start + frame;
      if (_supportsTimelinePreview) _ensureTimeline();
    }
    aheadMs = integer(message['aheadMs']) ?? 0;
    final status = integer(message['status']);
    final error = string(message['error']);
    if (autoDecoder && !dialing && error.contains('DECOD')) {
      final reported = integer(message['position']) ?? 0;
      final resume = reported > 0
          ? reported
          : (position > 0 ? position : startupPosition);
      if (usedDecodeCapabilities && !decodeFallback) {
        decodeFallback = true;
        unawaited(_start(retryAt: resume, dropDecodeCaps: true));
        return;
      }
      if (!softwareRetry) {
        softwareRetry = true;
        unawaited(_start(retryAt: resume));
        return;
      }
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
      playWhenReady = message.containsKey('playWhenReady')
          ? flag(message['playWhenReady'])
          : playing;
      buffering = flag(message['buffering']);
      seeking = flag(message['seeking']);
      seekLoading = message.containsKey('seekLoading')
          ? flag(message['seekLoading'])
          : seeking;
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
        upNextTimer?.cancel();
        upNextTimer = null;
        upNextSibling = null;
        upNextCountdown = 0;
        if (speedBoosting) {
          speedBoosting = false;
          unawaited(command('stopSpeedBoost'));
        }
      }
      decoder = string(message['decoder']);
      codec = string(message['codec']);
      if (error.isNotEmpty && failure == null) {
        upNextTimer?.cancel();
        upNextTimer = null;
        upNextSibling = null;
        upNextCountdown = 0;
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
    if (!ended) {
      upNextDismissed = false;
      if (upNextSibling != null) _cancelUpNext();
    } else if (!wasEnded) {
      _maybeStartUpNextCountdown();
    }
    if (playing && !buffering && !seeking && failure == null && !ended) {
      if (!_watchClock.isRunning) _watchClock.start();
    } else if (_watchClock.isRunning) {
      _watchClock.stop();
    }
    if (playing &&
        !buffering &&
        !seeking &&
        hideControls == null &&
        controlsVisible &&
        immersive) {
      _scheduleControls();
    }
    final reachedWatched = isPlaybackFinished(position, duration, ended);
    final pausedNow = wasDisplayPlaying && !displayPlaying && !ended;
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
    _cancelUpNext(dismissed: true);
    final request = ++seekRequest;
    final value = target.clamp(0, duration);
    final isMeaningfulSeek = (value - position).abs() >= 1000;
    setState(() => pendingSeek = value);
    try {
      await _channel.invokeMethod<void>('seekTo', {
        'position': value,
        'request': request,
      });
      if (isMeaningfulSeek) {
        _pendingSeeks++;
      }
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
      _cancelUpNext(dismissed: true);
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
    final stepMs = seekStepSeconds * 1000;
    final x = doubleTapPosition?.dx ?? width / 2;
    if (x < width / 3) {
      if (!canSeek) return;
      _seek(max(0, displayedPosition - stepMs));
      _flashAction(
        replaySeekStepIcon(seekStepSeconds),
        '后退 $seekStepSeconds 秒',
      );
    } else if (x > width * 2 / 3) {
      if (!canSeek) return;
      _seek(min(duration, displayedPosition + stepMs));
      _flashAction(
        forwardSeekStepIcon(seekStepSeconds),
        '前进 $seekStepSeconds 秒',
      );
    } else {
      final wasEnded = ended;
      final willPlay = wasEnded || !displayPlaying;
      unawaited(() async {
        if (wasEnded) await _seek(0);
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

  void _maybeStartUpNextCountdown() {
    if (upNextDismissed || upNextSibling != null || !_canAutoAdvance) return;
    final next = nextSiblingAsset(siblings, widget.id);
    if (next == null) return;
    _startUpNextCountdown(next);
  }

  void _startUpNextCountdown(SiblingAsset next) {
    if (!_canAutoAdvance) return;
    upNextTimer?.cancel();
    setState(() {
      upNextSibling = next;
      upNextCountdown = 5;
    });
    upNextTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_canAutoAdvance || upNextSibling == null) {
        _cancelUpNext();
        return;
      }
      if (upNextCountdown <= 1) {
        if (!_canAutoAdvance) {
          _cancelUpNext();
          return;
        }
        final target = upNextSibling!;
        _cancelUpNext();
        _playSibling(target);
      } else {
        setState(() => upNextCountdown -= 1);
      }
    });
  }

  void _cancelUpNext({bool dismissed = false}) {
    if (dismissed) upNextDismissed = true;
    upNextTimer?.cancel();
    upNextTimer = null;
    if (upNextSibling != null || upNextCountdown != 0) {
      if (mounted && !exiting) {
        setState(() {
          upNextSibling = null;
          upNextCountdown = 0;
        });
      } else {
        upNextSibling = null;
        upNextCountdown = 0;
      }
    }
  }

  void _playSibling(SiblingAsset chosen) {
    if (!mounted || exiting) return;
    _cancelUpNext();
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

  Future<void> _pickAudioTrack({bool allowRefresh = true}) async {
    if (audioMenuOpen || !ready || exiting) return;
    _cancelUpNext(dismissed: true);
    audioMenuOpen = true;
    hideControls?.cancel();
    var shouldReopen = false;
    try {
      final raw =
          await _channel.invokeListMethod<dynamic>('getAudioTracks') ??
          const [];
      if (!mounted || exiting) return;
      final tracks = parseAudioTracks(raw);
      final hasOverride = tracks.any((track) => track.override);
      final choice = await showModalBottomSheet<Object>(
        context: context,
        builder: (sheet) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Text('音轨', style: Theme.of(sheet).textTheme.titleMedium),
              ),
              if (tracks.isEmpty)
                const ListTile(
                  leading: Icon(Icons.volume_off_outlined),
                  title: Text('当前视频无可切换的音轨'),
                  subtitle: Text('该媒体未包含独立音频轨或仍在解析中'),
                )
              else if (tracks.length == 1)
                ListTile(
                  leading: const Icon(Icons.audiotrack_rounded),
                  title: Text(tracks.first.displayTitle(1)),
                  subtitle: Text(
                    tracks.first.detailText.isEmpty
                        ? '当前视频仅 1 条音轨，无需切换'
                        : '${tracks.first.detailText} · 仅 1 条音轨，无需切换',
                  ),
                  selected: true,
                  trailing: const Icon(Icons.check_rounded),
                  onTap: () => Navigator.pop(sheet),
                )
              else ...[
                ListTile(
                  title: const Text('自动（默认）'),
                  subtitle: const Text('交由播放器自动选择默认音轨'),
                  selected: !hasOverride,
                  trailing: !hasOverride
                      ? const Icon(Icons.check_rounded)
                      : null,
                  onTap: () => Navigator.pop(sheet, 'auto'),
                ),
                for (var index = 0; index < tracks.length; index++)
                  Builder(
                    builder: (context) {
                      final track = tracks[index];
                      final detail = [
                        if (track.detailText.isNotEmpty) track.detailText,
                        if (!track.supported) '当前设备不支持此音轨',
                      ].join(' · ');
                      return ListTile(
                        title: Text(track.displayTitle(index + 1)),
                        subtitle: detail.isEmpty ? null : Text(detail),
                        enabled: track.supported,
                        selected: track.selected,
                        trailing: track.selected
                            ? const Icon(Icons.check_rounded)
                            : null,
                        onTap: track.supported
                            ? () => Navigator.pop(sheet, (index + 1, track))
                            : null,
                      );
                    },
                  ),
              ],
            ],
          ),
        ),
      );
      if (choice == null || !mounted || exiting) return;
      if (choice == 'auto') {
        final applied = await _channel.invokeMethod<bool>('setAudioTrack', {
          'auto': true,
        });
        if (!mounted || exiting) return;
        if (applied == true) {
          _flashAction(Icons.audiotrack_rounded, '音轨 · 自动');
        } else {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('音轨信息已变更，请重新选择')));
          shouldReopen = allowRefresh;
        }
      } else if (choice is (int, AudioTrackOption)) {
        final (order, selected) = choice;
        final applied = await _channel.invokeMethod<bool>('setAudioTrack', {
          'groupIndex': selected.groupIndex,
          'trackIndex': selected.trackIndex,
          if (selected.mediaGeneration != null)
            'mediaGeneration': selected.mediaGeneration,
          'id': selected.id,
          'label': selected.label,
          'language': selected.language,
          'channels': selected.channels,
        });
        if (!mounted || exiting) return;
        if (applied == true) {
          _flashAction(
            Icons.audiotrack_rounded,
            '音轨 · ${selected.displayTitle(order)}',
          );
        } else {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('音轨信息已变更，已刷新音轨列表')));
          shouldReopen = allowRefresh;
        }
      }
    } on PlatformException {
      if (mounted && !exiting) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('当前设备无法读取或切换音轨')));
      }
    } finally {
      audioMenuOpen = false;
      if (!shouldReopen && mounted && !exiting && immersive) {
        _scheduleControls();
      }
    }
    if (shouldReopen && mounted && !exiting) {
      unawaited(_pickAudioTrack(allowRefresh: false));
    }
  }

  Future<void> _pickSibling() async {
    if (siblingMenuOpen || siblings.length <= 1 || exiting) return;
    _cancelUpNext(dismissed: true);
    siblingMenuOpen = true;
    hideControls?.cancel();
    SiblingAsset? chosen;
    try {
      chosen = await showModalBottomSheet<SiblingAsset>(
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
    } finally {
      siblingMenuOpen = false;
    }
    if (!mounted || exiting) return;
    if (chosen == null || chosen.id == widget.id) {
      if (immersive) _scheduleControls();
      return;
    }
    _playSibling(chosen);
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
    _appForeground = state == AppLifecycleState.resumed;
    if (!_appForeground) {
      pointers.clear();
      _cancelGestures();
      _cancelUpNext();
    }
  }

  void _scheduleControls() {
    hideControls?.cancel();
    hideControls = Timer(const Duration(seconds: 3), () {
      hideControls = null;
      if (mounted &&
          playing &&
          !buffering &&
          !seeking &&
          seekGesture == null &&
          slider == null &&
          !_anyModalMenuOpen) {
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
    if (_isPreviewRoute) return;
    // 仅当前活跃播放器（或正在退出保存自身进度）可写进度，防止多播放器
    // 共享全局事件流时旧实例串写其它作品的进度/观看状态。
    if (!identical(_owner, this) && !exiting) return;
    if (ready && failure == null && (duration > 0 || position > 0)) {
      final finished = isPlaybackFinished(position, duration, ended);
      if (!widget.follow) {
        final shouldSync =
            forceSync ||
            finished ||
            _lastRemoteSyncAt == null ||
            DateTime.now().difference(_lastRemoteSyncAt!) >=
                const Duration(seconds: 15);
        final deltaMs = _watchClock.elapsedMilliseconds;
        _watchClock.reset();
        if (playing && !buffering && !seeking && !exiting && !ended) {
          _watchClock.start();
        }
        final seeks = _pendingSeeks;
        _pendingSeeks = 0;
        if (shouldSync) {
          _lastRemoteSyncAt = DateTime.now();
        }
        await repo.savePosition(
          widget.id,
          position,
          duration,
          finished,
          syncRemote: shouldSync,
          deltaMs: deltaMs,
          seeks: seeks,
          ended: ended,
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

  Future<bool> command(String method, [Object? arg]) async {
    try {
      if (exiting && method != 'release') return false;
      await _channel.invokeMethod<void>(method, arg);
      return true;
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('当前设备无法完成此播放器操作')));
      }
      return false;
    }
  }

  String get _subtitlePref =>
      'subtitle.${repo.api.server.display}.${widget.id}';

  String _subtitleOffsetPref(String trackId) =>
      'subtitle_offset.${repo.api.server.display}.${widget.id}.$trackId';

  Future<int> _loadSavedSubtitleOffset(String trackId) async {
    final raw = await repo.db.setting(_subtitleOffsetPref(trackId));
    final parsed = int.tryParse(raw ?? '');
    if (parsed == null) return 0;
    return clampSubtitleOffsetMs(parsed);
  }

  Future<List<SubtitleTrack>> _tracks({bool allowFallback = false}) async {
    List<SubtitleTrack> remote = const [];
    try {
      final data = await repo.api.json('/api/assets/${widget.id}/subtitles');
      remote = objects(data['subtitles']).map(SubtitleTrack.new).toList();
    } on PeachFailure {
      if (!allowFallback) rethrow;
    }
    final cachedOnline = await repo.cachedOnlineSubtitles(widget.id);
    if (cachedOnline.isEmpty) return remote;
    final seen = {for (final t in remote) t.id};
    return [
      ...remote,
      for (final track in cachedOnline)
        if (seen.add(track.id)) track,
    ];
  }

  Future<void> _applyLoadedSubtitle(
    SubtitleTrack track,
    String text,
    int generation, {
    int? expectedEditGen,
  }) async {
    bool editStale() =>
        expectedEditGen != null && expectedEditGen != _localSubtitleEditGen;
    final data = {'id': track.id, 'text': text, 'name': track.name};
    final savedOffset = await _loadSavedSubtitleOffset(track.id);
    if (!mounted ||
        exiting ||
        generation != subtitleGeneration ||
        editStale()) {
      return;
    }
    final opEpoch = _subtitleOps.bumpEpoch();
    await _subtitleOps.enqueue(() async {
      if (!mounted ||
          exiting ||
          generation != subtitleGeneration ||
          editStale() ||
          opEpoch != _subtitleOps.epoch) {
        return;
      }
      final switchingTrack =
          selectedSubtitle != track.id ||
          !loadedSubtitles.containsKey(track.id);
      final targetOffsetMs = switchingTrack ? savedOffset : subtitleOffsetMs;
      final needsForceReload =
          appliedSubtitleOffsets[track.id] != null &&
          appliedSubtitleOffsets[track.id] != targetOffsetMs;
      final payloadText = targetOffsetMs == 0
          ? data['text']!
          : shiftWebVtt(data['text']!, targetOffsetMs / 1000.0);
      await _channel.invokeMethod<bool>('setSubtitle', {
        'id': data['id']!,
        'name': data['name']!,
        'text': payloadText,
        if (needsForceReload) 'forceReload': true,
      });
      appliedSubtitleOffsets[track.id] = targetOffsetMs;
      if (!mounted ||
          exiting ||
          generation != subtitleGeneration ||
          editStale()) {
        return;
      }
      setState(() {
        selectedSubtitle = track.id;
        if (switchingTrack) subtitleOffsetMs = targetOffsetMs;
        loadedSubtitles[track.id] = data;
      });
    });
  }

  Future<void> _restoreSubtitle(int generation) async {
    final startEditGen = _localSubtitleEditGen;
    bool isStale() =>
        !mounted ||
        exiting ||
        generation != subtitleGeneration ||
        startEditGen != _localSubtitleEditGen;
    try {
      final syncOn = await repo.isSyncEnabled();
      if (isStale()) return;
      final saved = await repo.db.setting(_subtitlePref);
      if (isStale()) return;
      // 同步关闭且本机已有显式偏好时，不额外回拉远端记忆。
      if (!syncOn && saved != null) {
        if (saved == 'off' || loadedSubtitles.containsKey(saved)) return;
        final tracks = await _tracks();
        if (isStale()) return;
        for (final track in tracks.where(
          (track) => track.id == saved && track.playable,
        )) {
          await _selectSubtitle(track, generation);
          break;
        }
        return;
      }
      final remote = await repo.fetchRemoteSubtitleMemory(widget.id);
      if (isStale()) return;
      final pending = syncOn
          ? await repo.pendingSubtitleOutboxFields(widget.id)
          : (hasSelected: false, offsetKeys: const <String>{});
      if (isStale()) return;

      // 1) 回拉远端字幕偏移：写入前再次复核本机修改代次与待发字段，避免覆盖防抖期或并发修改。
      for (final entry in remote.offsets.entries) {
        if (isStale()) return;
        final latestPending = syncOn
            ? await repo.pendingSubtitleOutboxFields(widget.id)
            : pending;
        if (isStale() || latestPending.offsetKeys.contains(entry.key)) continue;
        final clamped = clampSubtitleOffsetMs(entry.value);
        final localRaw = await repo.db.setting(_subtitleOffsetPref(entry.key));
        if (isStale() || (!syncOn && localRaw != null)) continue;
        if (localRaw != '$clamped') {
          await repo.db.setSetting(_subtitleOffsetPref(entry.key), '$clamped');
        }
      }

      // 2) 确定目标选轨：写库前再次复核本机修改代次与待发字段。
      if (isStale()) return;
      final latestPending = syncOn
          ? await repo.pendingSubtitleOutboxFields(widget.id)
          : pending;
      if (isStale()) return;
      final latestSaved = await repo.db.setting(_subtitlePref);
      if (isStale()) return;
      String? targetSelected;
      if (latestPending.hasSelected) {
        targetSelected = latestSaved;
      } else if (remote.explicit) {
        targetSelected = remote.selected ?? 'off';
        if (latestSaved != targetSelected) {
          if (isStale()) return;
          await repo.db.setSetting(_subtitlePref, targetSelected);
        }
      } else {
        targetSelected = latestSaved;
      }
      if (isStale()) return;
      if (targetSelected == null || targetSelected.isEmpty) return;

      if (targetSelected == 'off') {
        if (selectedSubtitle != 'off') {
          final clearEpoch = _subtitleOps.bumpEpoch();
          await _subtitleOps.enqueue(() async {
            if (isStale() || clearEpoch != _subtitleOps.epoch) {
              return;
            }
            await _channel.invokeMethod<void>('clearSubtitle');
          });
          if (isStale()) return;
          setState(() {
            selectedSubtitle = 'off';
            subtitleOffsetMs = 0;
          });
        }
        return;
      }

      // 若目标轨道已加载，检查偏移是否随远端回拉发生变化。
      if (selectedSubtitle == targetSelected &&
          loadedSubtitles.containsKey(targetSelected)) {
        final targetOffset = await _loadSavedSubtitleOffset(targetSelected);
        if (isStale()) return;
        if (appliedSubtitleOffsets[targetSelected] != targetOffset) {
          setState(() => subtitleOffsetMs = targetOffset);
          final epoch = _subtitleOps.bumpEpoch();
          await _enqueueSubtitleOffset(targetSelected, targetOffset, epoch);
        }
        return;
      }

      // 优先从本机/服务端轨道清单加载；若为远端在线 VTT 且本机无缓存，则从 /api/subtitles/memory/track/ 拉取。
      final tracks = await _tracks(allowFallback: true);
      if (isStale()) return;
      for (final track in tracks.where(
        (track) => track.id == targetSelected && track.playable,
      )) {
        await _selectSubtitle(track, generation, expectedEditGen: startEditGen);
        return;
      }
      for (final remoteTrack in remote.tracks.where(
        (track) => track.id == targetSelected,
      )) {
        final text = await repo.fetchRemoteSubtitleTrackText(remoteTrack.src);
        if (isStale()) return;
        if (text != null) {
          await _applyLoadedSubtitle(
            SubtitleTrack({
              'id': remoteTrack.id,
              'name': remoteTrack.name,
              'playable': true,
            }),
            text,
            generation,
            expectedEditGen: startEditGen,
          );
          return;
        }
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
    int? expectedEditGen,
  }) async {
    bool editStale() =>
        expectedEditGen != null && expectedEditGen != _localSubtitleEditGen;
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
      if (text == null || editStale()) return;
      data = {'id': track.id, 'text': text, 'name': track.name};
    }
    final savedOffset = await _loadSavedSubtitleOffset(track.id);
    if (!mounted ||
        exiting ||
        generation != subtitleGeneration ||
        editStale()) {
      return;
    }
    final opEpoch = _subtitleOps.bumpEpoch();
    await _subtitleOps.enqueue(() async {
      if (!mounted ||
          exiting ||
          generation != subtitleGeneration ||
          editStale() ||
          opEpoch != _subtitleOps.epoch) {
        return;
      }
      final switchingTrack =
          selectedSubtitle != track.id ||
          !loadedSubtitles.containsKey(track.id);
      final targetOffsetMs = switchingTrack ? savedOffset : subtitleOffsetMs;
      final needsForceReload =
          appliedSubtitleOffsets[track.id] != null &&
          appliedSubtitleOffsets[track.id] != targetOffsetMs;
      final payloadText = targetOffsetMs == 0
          ? data['text']!
          : shiftWebVtt(data['text']!, targetOffsetMs / 1000.0);
      await _channel.invokeMethod<bool>('setSubtitle', {
        'id': data['id']!,
        'name': data['name']!,
        'text': payloadText,
        if (needsForceReload) 'forceReload': true,
      });
      appliedSubtitleOffsets[track.id] = targetOffsetMs;
      if (!mounted ||
          exiting ||
          generation != subtitleGeneration ||
          editStale()) {
        return;
      }
      setState(() {
        selectedSubtitle = track.id;
        if (switchingTrack) subtitleOffsetMs = targetOffsetMs;
        loadedSubtitles[track.id] = data;
      });
    });
  }

  void _scheduleSubtitleOffsetApply() {
    final id = selectedSubtitle;
    if (id == null || id == 'off' || !loadedSubtitles.containsKey(id)) return;
    _localSubtitleEditGen++;
    final targetOffsetMs = subtitleOffsetMs;
    final epoch = _subtitleOps.bumpEpoch();
    subtitleOffsetTimer?.cancel();
    subtitleOffsetTimer = Timer(const Duration(milliseconds: 220), () {
      subtitleOffsetTimer = null;
      unawaited(_enqueueSubtitleOffset(id, targetOffsetMs, epoch));
    });
  }

  Future<void> _enqueueSubtitleOffset(
    String id,
    int targetOffsetMs,
    int epoch,
  ) {
    return _subtitleOps.enqueue(() async {
      if (!mounted ||
          exiting ||
          selectedSubtitle != id ||
          epoch != _subtitleOps.epoch) {
        return;
      }
      final raw = loadedSubtitles[id];
      if (raw == null) return;
      if (appliedSubtitleOffsets[id] == targetOffsetMs) return;
      final shifted = shiftWebVtt(raw['text']!, targetOffsetMs / 1000.0);
      try {
        await _channel.invokeMethod<bool>('setSubtitle', {
          'id': raw['id']!,
          'name': raw['name']!,
          'text': shifted,
          'forceReload': true,
        });
        if (!mounted ||
            exiting ||
            selectedSubtitle != id ||
            epoch != _subtitleOps.epoch) {
          return;
        }
        appliedSubtitleOffsets[id] = targetOffsetMs;
        unawaited(
          repo.db
              .setSetting(_subtitleOffsetPref(id), '$targetOffsetMs')
              .catchError((Object _) {}),
        );
        unawaited(
          repo
              .syncSubtitleMemory(widget.id, offsets: {id: targetOffsetMs})
              .catchError((Object _) {}),
        );
      } on PlatformException {
        if (!mounted ||
            exiting ||
            selectedSubtitle != id ||
            epoch != _subtitleOps.epoch) {
          return;
        }
        final fallback = appliedSubtitleOffsets[id] ?? 0;
        setState(() => subtitleOffsetMs = fallback);
        _refreshSubtitleSheet?.call();
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('字幕时间轴调整失败，请重试')));
      }
    });
  }

  void _restoreDisplayedSubtitleOffset() {
    if (!mounted || exiting) return;
    final effective = resolvedSubtitleOffsetMs(
      selectedSubtitle,
      appliedSubtitleOffsets,
    );
    if (subtitleOffsetMs != effective) {
      setState(() => subtitleOffsetMs = effective);
      _refreshSubtitleSheet?.call();
    }
  }

  Future<void> _subtitles() async {
    if (subtitleMenuOpen || exiting) return;
    _cancelUpNext(dismissed: true);
    subtitleMenuOpen = true;
    hideControls?.cancel();
    try {
      final tracks = await _tracks(allowFallback: true);
      if (!mounted || exiting) return;
      final choice = await showModalBottomSheet<Object>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            _refreshSubtitleSheet = () {
              if (sheetContext.mounted) setSheetState(() {});
            };
            final hasActiveSubtitle =
                selectedSubtitle != null &&
                selectedSubtitle != 'off' &&
                loadedSubtitles.containsKey(selectedSubtitle);
            void updateOffset(int nextMs) {
              final clamped = clampSubtitleOffsetMs(nextMs);
              if (clamped == subtitleOffsetMs) return;
              setState(() => subtitleOffsetMs = clamped);
              setSheetState(() {});
              _scheduleSubtitleOffsetApply();
            }

            return SafeArea(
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
                    leading: const Icon(Icons.travel_explore_rounded),
                    title: const Text('在线搜索字幕'),
                    subtitle: const Text('通过 Peach 搜索在线中文 / 英文字幕'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.pop(sheetContext, 'search_online'),
                  ),
                  const Divider(height: 8),
                  ListTile(
                    title: const Text('关闭字幕'),
                    selected: selectedSubtitle == 'off',
                    trailing: selectedSubtitle == 'off'
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.pop(sheetContext, 'off'),
                  ),
                  if (tracks.isEmpty)
                    const ListTile(title: Text('没有可用的本地或缓存字幕')),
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
                                selected:
                                    (subtitleBottom - bottom).abs() < 0.01,
                                onSelected: (_) {
                                  subtitleBottom = bottom;
                                  setSheetState(() {});
                                  unawaited(_applySubtitleStyle());
                                  unawaited(
                                    repo.db
                                        .setSetting(
                                          'subtitle_bottom',
                                          '$bottom',
                                        )
                                        .catchError((Object _) {}),
                                  );
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Text(
                              '时间轴偏移',
                              style: Theme.of(
                                sheetContext,
                              ).textTheme.labelLarge,
                            ),
                            const Spacer(),
                            if (!hasActiveSubtitle)
                              Text(
                                '开启外挂字幕后可微调',
                                style: Theme.of(
                                  sheetContext,
                                ).textTheme.bodySmall,
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            OutlinedButton(
                              onPressed:
                                  hasActiveSubtitle &&
                                      subtitleOffsetMs > minSubtitleOffsetMs
                                  ? () => updateOffset(
                                      subtitleOffsetMs - subtitleOffsetStepMs,
                                    )
                                  : null,
                              child: const Text('-0.5s'),
                            ),
                            Chip(
                              label: Text(
                                formatSubtitleOffset(subtitleOffsetMs),
                                style: const TextStyle(
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                            OutlinedButton(
                              onPressed:
                                  hasActiveSubtitle &&
                                      subtitleOffsetMs < maxSubtitleOffsetMs
                                  ? () => updateOffset(
                                      subtitleOffsetMs + subtitleOffsetStepMs,
                                    )
                                  : null,
                              child: const Text('+0.5s'),
                            ),
                            TextButton(
                              onPressed:
                                  hasActiveSubtitle && subtitleOffsetMs != 0
                                  ? () => updateOffset(0)
                                  : null,
                              child: const Text('重置'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      );
      _refreshSubtitleSheet = null;
      if (choice == null || !mounted) return;
      _localSubtitleEditGen++;
      subtitleOffsetTimer?.cancel();
      subtitleOffsetTimer = null;
      final generation = ++subtitleGeneration;
      if (choice == 'search_online') {
        final initialQuery = (_assetCode?.trim().isNotEmpty == true)
            ? _assetCode!.trim()
            : widget.title.trim();
        final picked =
            await showModalBottomSheet<({SubtitleTrack track, String text})>(
              context: context,
              isScrollControlled: true,
              builder: (_) => _OnlineSubtitleSearchSheet(
                repo: repo,
                assetId: widget.id,
                initialQuery: initialQuery,
              ),
            );
        if (picked == null || !mounted || exiting) return;
        final onlineGen = ++subtitleGeneration;
        await _applyLoadedSubtitle(picked.track, picked.text, onlineGen);
        if (mounted && selectedSubtitle == picked.track.id) {
          await repo.db.setSetting(_subtitlePref, picked.track.id);
          unawaited(
            repo
                .syncSubtitleMemory(
                  widget.id,
                  selected: picked.track.id,
                  includeSelected: true,
                  track: {
                    'id': picked.track.id,
                    'name': picked.track.name,
                    'text': picked.text,
                  },
                )
                .catchError((Object _) {}),
          );
          _flashAction(Icons.subtitles_rounded, '已加载在线字幕');
        } else {
          _restoreDisplayedSubtitleOffset();
        }
      } else if (choice == 'off') {
        final clearEpoch = _subtitleOps.bumpEpoch();
        await _subtitleOps.enqueue(() async {
          if (!mounted || exiting || clearEpoch != _subtitleOps.epoch) return;
          await _channel.invokeMethod<void>('clearSubtitle');
        });
        if (!mounted || exiting || generation != subtitleGeneration) return;
        setState(() {
          selectedSubtitle = 'off';
          subtitleOffsetMs = 0;
        });
        await repo.db.setSetting(_subtitlePref, 'off');
        unawaited(
          repo
              .syncSubtitleMemory(
                widget.id,
                selected: 'off',
                includeSelected: true,
              )
              .catchError((Object _) {}),
        );
      } else if (choice is SubtitleTrack) {
        await _selectSubtitle(choice, generation, notifyRebuild: true);
        if (mounted && selectedSubtitle == choice.id) {
          await repo.db.setSetting(_subtitlePref, choice.id);
          unawaited(
            repo
                .syncSubtitleMemory(
                  widget.id,
                  selected: choice.id,
                  includeSelected: true,
                  track: choice.id.startsWith('subtitlecat:')
                      ? loadedSubtitles[choice.id]
                      : null,
                )
                .catchError((Object _) {}),
          );
        } else {
          _restoreDisplayedSubtitleOffset();
        }
      }
    } catch (error) {
      _restoreDisplayedSubtitleOffset();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(errorText(error))));
      }
    } finally {
      _refreshSubtitleSheet = null;
      subtitleMenuOpen = false;
      if (subtitleOffsetTimer != null) {
        subtitleOffsetTimer?.cancel();
        subtitleOffsetTimer = null;
        final id = selectedSubtitle;
        if (id != null && id != 'off' && loadedSubtitles.containsKey(id)) {
          unawaited(
            _enqueueSubtitleOffset(id, subtitleOffsetMs, _subtitleOps.epoch),
          );
        }
      }
      if (mounted && !exiting && immersive) _scheduleControls();
    }
  }

  void _closePlayer({bool resetWindow = true}) {
    if (exiting) return;
    exiting = true;
    speedBoosting = false;
    subtitleGeneration++;
    _subtitleOps.bumpEpoch();
    _refreshSubtitleSheet = null;
    verticalGestureId++;
    hideControls?.cancel();
    hideLockButton?.cancel();
    actionFeedbackTimer?.cancel();
    if (subtitleOffsetTimer != null) {
      subtitleOffsetTimer?.cancel();
      subtitleOffsetTimer = null;
      final subId = selectedSubtitle;
      if (subId != null &&
          subId != 'off' &&
          loadedSubtitles.containsKey(subId)) {
        unawaited(
          repo.db
              .setSetting(_subtitleOffsetPref(subId), '$subtitleOffsetMs')
              .catchError((Object _) {}),
        );
        unawaited(
          repo
              .syncSubtitleMemory(widget.id, offsets: {subId: subtitleOffsetMs})
              .catchError((Object _) {}),
        );
      }
    }
    upNextTimer?.cancel();
    upNextTimer = null;
    upNextSibling = null;
    upNextCountdown = 0;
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
    ref.listen<int>(climaxVersionProvider, (_, _) {
      unawaited(_refreshCompanionLocal());
    });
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
    final showLoadingOverlay =
        !pip &&
        (dialing || (seeking ? seekLoading : buffering)) &&
        failure == null &&
        seekPreview == null &&
        slider == null;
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
                        _cancelUpNext(dismissed: true);
                        if (_supportsTimelinePreview) {
                          _ensureTimeline(retryIfStale: true);
                        }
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
          if (showLoadingOverlay)
            IgnorePointer(
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          dialing ? '正在加载…' : '缓冲中…',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (!pip &&
              _supportsTimelinePreview &&
              duration > 0 &&
              slider != null)
            Positioned.fill(
              child: IgnorePointer(
                child: LayoutBuilder(
                  builder: (ctx, constraints) {
                    final safePad = isImmersive
                        ? MediaQuery.paddingOf(ctx)
                        : EdgeInsets.zero;
                    final gestureLeft = isImmersive
                        ? MediaQuery.systemGestureInsetsOf(ctx).left
                        : 0.0;
                    final leftInset = isImmersive
                        ? max(20.0, gestureLeft + 8.0) +
                              safePad.left +
                              44.0 +
                              8.0
                        : 12.0;
                    final rightInset = isImmersive
                        ? max(12.0, safePad.right + 12.0)
                        : 12.0;
                    final bottomReserve = isImmersive
                        ? 108.0 + safePad.bottom
                        : 8.0;
                    final availH = max(
                      72.0,
                      constraints.maxHeight - bottomReserve - 36,
                    );
                    final targetH = isImmersive ? 104.0 : 83.0;
                    final availableW =
                        constraints.maxWidth - leftInset - rightInset - 8.0;
                    final ratio = (displayedPosition / duration).clamp(
                      0.0,
                      1.0,
                    );
                    if (availableW < 72.0) {
                      return Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Positioned(
                            left: leftInset,
                            right: rightInset,
                            bottom: bottomReserve,
                            child: Align(
                              alignment: Alignment.center,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: const Color(0xD9141418),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.18),
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  child: Text(
                                    playbackTime(displayedPosition),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    }
                    final rawH = min(targetH, max(54.0, availH));
                    final cardW = min(availableW, rawH * 16 / 9);
                    final cardH = min(rawH, cardW * 9 / 16);
                    // 滑轨实际起止点扣除两侧时间标签与安全区/滑块边距
                    final sideChrome = (isImmersive ? 12.0 : 0.0) + 56.0 + 20.0;
                    final trackStart = safePad.left + sideChrome;
                    final trackEnd =
                        constraints.maxWidth - safePad.right - sideChrome;
                    final trackW = max(1.0, trackEnd - trackStart);
                    final left = previewTrackLeft(
                      ratio,
                      constraints.maxWidth,
                      cardW + 8,
                      leftInset: leftInset,
                      rightInset: rightInset,
                      trackStart: trackStart,
                      trackWidth: trackW,
                    );
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          left: left,
                          bottom: bottomReserve,
                          child: TimelinePreview(
                            index: _ensureTimeline(),
                            repo: repo,
                            id: widget.id,
                            position: displayedPosition,
                            duration: duration,
                            timeLabel: playbackTime(displayedPosition),
                            width: cardW,
                            height: cardH,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          if (!pip && seekPreview != null && seekGesture != null)
            Positioned.fill(
              child: IgnorePointer(
                child: LayoutBuilder(
                  builder: (ctx, constraints) {
                    final scaler = MediaQuery.textScalerOf(ctx);
                    final pillH = scaler.scale(18.0) * 1.4 + 28.0;
                    final captionH = scaler.scale(11.0) * 1.4 + 14.0;
                    final maxPreviewH =
                        constraints.maxHeight - pillH - captionH - 22.0;
                    final showPreview =
                        _supportsTimelinePreview &&
                        duration > 0 &&
                        maxPreviewH >= 54.0 &&
                        constraints.maxWidth >= 104.0;
                    final targetH = isImmersive ? 104.0 : 83.0;
                    final rawH = min(targetH, max(54.0, maxPreviewH));
                    final cardW = min(
                      constraints.maxWidth - 24.0,
                      rawH * 16 / 9,
                    );
                    final cardH = min(rawH, cardW * 9 / 16);
                    return Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (showPreview) ...[
                              TimelinePreview(
                                index: _ensureTimeline(),
                                repo: repo,
                                id: widget.id,
                                position: displayedPosition,
                                duration: duration,
                                width: cardW,
                                height: cardH,
                              ),
                              const SizedBox(height: 10),
                            ],
                            Semantics(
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
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 18,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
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
              !showLoadingOverlay &&
              seekPreview == null &&
              verticalPreviewLevel == null &&
              actionFeedbackLabel != null)
            IgnorePointer(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: ActionFeedbackPill(
                    icon: actionFeedbackIcon,
                    label: actionFeedbackLabel!,
                  ),
                ),
              ),
            ),
          if (!pip &&
              !isImmersive &&
              !screenLocked &&
              upNextSibling != null &&
              failure == null)
            Positioned(
              left: 10,
              right: 10,
              bottom: 10,
              child: Align(
                alignment: Alignment.bottomRight,
                child: UpNextOverlay(
                  countdownSeconds: upNextCountdown,
                  label: upNextSibling!.displayLabel,
                  onPlayNow: () => _playSibling(upNextSibling!),
                  onCancel: () => _cancelUpNext(dismissed: true),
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
                value: duration > 0
                    ? displayedPosition.toDouble().clamp(
                        0.0,
                        duration.toDouble(),
                      )
                    : 0.0,
                max: max(1, duration).toDouble(),
                semanticFormatterCallback: (value) =>
                    spokenPlaybackTime(value.round()),
                onChangeStart: canSeek && seekGesture == null
                    ? (value) {
                        _cancelUpNext(dismissed: true);
                        if (_supportsTimelinePreview) {
                          _ensureTimeline(retryIfStale: true);
                        }
                        hideControls?.cancel();
                        setState(() => slider = value);
                      }
                    : null,
                onChanged: canSeek && seekGesture == null
                    ? (value) {
                        _cancelUpNext(dismissed: true);
                        setState(() => slider = value);
                      }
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
          playing: displayPlaying,
          canSeek: canSeek,
          fullscreen: isImmersive,
          showSubtitle: !widget.follow && !isPreview,
          subtitleActive: selectedSubtitle != null && selectedSubtitle != 'off',
          speed: speed,
          seekStepSeconds: seekStepSeconds,
          onPlayPause: () async {
            if (ended) {
              await _seek(0);
              if (!mounted || exiting) return;
              await command('play');
              return;
            }
            final willPlay = !displayPlaying;
            await command(willPlay ? 'play' : 'pause');
          },
          onReplay10: () {
            _seek(max(0, displayedPosition - seekStepSeconds * 1000));
            _flashAction(
              replaySeekStepIcon(seekStepSeconds),
              '后退 $seekStepSeconds 秒',
            );
          },
          onForward10: () {
            _seek(min(duration, displayedPosition + seekStepSeconds * 1000));
            _flashAction(
              forwardSeekStepIcon(seekStepSeconds),
              '前进 $seekStepSeconds 秒',
            );
          },
          onSpeedOpened: () {
            _cancelUpNext(dismissed: true);
            speedMenuOpen = true;
            hideControls?.cancel();
          },
          onSpeedCanceled: () {
            speedMenuOpen = false;
            _scheduleControls();
          },
          onSpeedSelected: (value) {
            speedMenuOpen = false;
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
          onAudio: _pickAudioTrack,
          onFullscreen: _fullscreen,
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
                  IconButton(
                    tooltip: '画中画',
                    onPressed: ready ? () => command('enterPip') : null,
                    icon: const Icon(Icons.picture_in_picture_alt),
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
                          seeking ||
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
                                  tooltip: '画中画',
                                  color: Colors.white,
                                  onPressed: ready
                                      ? () => command('enterPip')
                                      : null,
                                  icon: const Icon(
                                    Icons.picture_in_picture_alt,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: max(
                        20.0,
                        MediaQuery.systemGestureInsetsOf(context).left + 8,
                      ),
                      top: 0,
                      bottom: 0,
                      child: SafeArea(
                        child: Center(
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: Material(
                              color: Colors.black54,
                              shape: const CircleBorder(),
                              child: IconButton(
                                tooltip: '锁定屏幕',
                                color: Colors.white,
                                onPressed: _toggleScreenLock,
                                icon: const Icon(Icons.lock_open_rounded),
                              ),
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
                  if (!screenLocked && upNextSibling != null && failure == null)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: showCodec && decoder.isNotEmpty ? 124 : 104,
                      child: SafeArea(
                        top: false,
                        child: Align(
                          alignment: Alignment.bottomRight,
                          child: UpNextOverlay(
                            countdownSeconds: upNextCountdown,
                            label: upNextSibling!.displayLabel,
                            onPlayNow: () => _playSibling(upNextSibling!),
                            onCancel: () => _cancelUpNext(dismissed: true),
                          ),
                        ),
                      ),
                    ),
                  if (screenLocked && lockButtonVisible)
                    Positioned(
                      left: max(
                        20.0,
                        MediaQuery.systemGestureInsetsOf(context).left + 8,
                      ),
                      top: 0,
                      bottom: 0,
                      child: SafeArea(
                        child: Center(
                          child: SizedBox(
                            width: 44,
                            height: 44,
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
                    ),
                ],
              )
            : SafeArea(
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final videoBox = SizedBox(
                      width: bounds.maxWidth,
                      height: min(
                        bounds.maxHeight * 0.42,
                        bounds.maxWidth * 9 / 16,
                      ),
                      child: ColoredBox(
                        color: Colors.black,
                        child: Center(
                          child: AspectRatio(aspectRatio: 16 / 9, child: video),
                        ),
                      ),
                    );
                    if (bounds.maxHeight < 420) {
                      return ListView(
                        padding: EdgeInsets.zero,
                        children: [
                          videoBox,
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: controls,
                          ),
                          const Divider(height: 1),
                          _buildPortraitCompanion(context, shrinkWrap: true),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        videoBox,
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: controls,
                        ),
                        const Divider(height: 1),
                        Expanded(child: _buildPortraitCompanion(context)),
                      ],
                    );
                  },
                ),
              ),
      ),
    );
  }

  Widget _buildPortraitCompanion(
    BuildContext context, {
    bool shrinkWrap = false,
  }) {
    final t = context.peach;
    if (isPreview) {
      return ListView(
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
        children: [
          Material(
            color: t.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
              side: BorderSide(color: t.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: t.accentSoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.play_circle_outline_rounded,
                      color: t.accent,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '预告片预览',
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '仅播放官方预告片段，不会写入续播进度、观看历史、已看状态或真实观看统计。',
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
      );
    }
    final aid = _targetAssetId;

    return ListView(
      shrinkWrap: shrinkWrap,
      physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      children: [
        if (aid != null)
          Material(
            color: t.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(PeachTheme.radiusLg),
              side: BorderSide(
                color: climaxCount > 0
                    ? t.accent.withValues(alpha: 0.45)
                    : t.border,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: t.accentSoft,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.local_fire_department_rounded,
                          color: t.accent,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '记一次高潮',
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              climaxCount > 0
                                  ? '当前已记 $climaxCount 次 · 开启同步后自动同步到 Peach'
                                  : '记录精彩时刻，与 Peach 双向同步',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilledButton.icon(
                        onPressed: climaxBusy ? null : () => _recordClimax(1),
                        icon: const Icon(
                          Icons.local_fire_department_rounded,
                          size: 18,
                        ),
                        label: Text(
                          climaxCount > 0 ? '记一次（$climaxCount）' : '记一次高潮',
                        ),
                      ),
                      if (climaxCount > 0)
                        OutlinedButton.icon(
                          onPressed: climaxBusy
                              ? null
                              : () => _recordClimax(-1),
                          icon: const Icon(Icons.undo_rounded, size: 17),
                          label: const Text('撤销 -1'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        if (siblings.length > 1) ...[
          const SizedBox(height: 16),
          const PeachSectionHeader(title: '版本 / 分卷'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final sibling in siblings)
                ChoiceChip(
                  label: Text(sibling.displayLabel),
                  selected: sibling.id == widget.id,
                  onSelected: sibling.id == widget.id
                      ? null
                      : (_) => _playSibling(sibling),
                ),
            ],
          ),
        ],
        if (relatedItems.isNotEmpty) ...[
          const SizedBox(height: 18),
          const PeachSectionHeader(title: '相关推荐'),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final related in relatedItems) ...[
                  SizedBox(
                    width: 156,
                    child: AssetCard(
                      related,
                      onTap: () => _openRelatedItem(related),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _openRelatedItem(Asset related) async {
    if (_openingRelated || exiting) return;
    _openingRelated = true;
    _resumeWhenReady = false;
    final inFlightMedia = _pendingSetMedia;
    final inFlightAutoPlay = _pendingSetMediaAutoPlay;
    final shouldResume = displayPlaying || dialing || inFlightAutoPlay;
    try {
      if (inFlightMedia != null && inFlightAutoPlay) {
        try {
          await inFlightMedia;
        } catch (_) {}
        if (!mounted || exiting || !identical(_owner, this)) return;
        if (failure == null) {
          final paused = await command('pause');
          if (!paused || !mounted || exiting || !identical(_owner, this)) {
            return;
          }
          playWhenReady = false;
        }
      } else if (ready && displayPlaying) {
        final paused = await command('pause');
        if (!paused || !mounted || exiting || !identical(_owner, this)) {
          return;
        }
        playWhenReady = false;
      }
      await context.push('/item/${related.id}');
    } finally {
      _openingRelated = false;
    }
    if (shouldResume &&
        mounted &&
        !exiting &&
        identical(_owner, this) &&
        _appForeground &&
        !pip &&
        !screenLocked &&
        !ended &&
        failure == null &&
        (ModalRoute.of(context)?.isCurrent ?? true)) {
      if (ready) {
        unawaited(
          command('play').then((ok) {
            if (ok && mounted && !exiting) playWhenReady = true;
          }),
        );
      } else {
        _resumeWhenReady = true;
      }
    }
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
  if (track.isCachedOnline) '在线缓存',
  if (track.format.isNotEmpty) track.format.toUpperCase(),
  if (!track.playable) track.note.isEmpty ? '暂不支持此字幕文件' : track.note,
  if (track.fileName.isNotEmpty &&
      all.where((other) => other.name == track.name).length > 1)
    track.fileName,
].join(' · ');

const List<int> seekStepOptions = [5, 10, 15, 30];
const int defaultSeekStepSeconds = 10;

int parseSeekStepSeconds(String? raw) {
  final parsed = int.tryParse((raw ?? '').trim());
  if (parsed != null && seekStepOptions.contains(parsed)) {
    return parsed;
  }
  return defaultSeekStepSeconds;
}

IconData replaySeekStepIcon(int seconds) => switch (seconds) {
  5 => Icons.replay_5_rounded,
  10 => Icons.replay_10_rounded,
  30 => Icons.replay_30_rounded,
  _ => Icons.replay_rounded,
};

IconData forwardSeekStepIcon(int seconds) => switch (seconds) {
  5 => Icons.forward_5_rounded,
  10 => Icons.forward_10_rounded,
  30 => Icons.forward_30_rounded,
  _ => Icons.forward_rounded,
};

SiblingAsset? nextSiblingAsset(List<SiblingAsset> siblings, int currentId) {
  if (siblings.length <= 1) return null;
  final index = siblings.indexWhere((item) => item.id == currentId);
  if (index < 0 || index + 1 >= siblings.length) return null;
  final current = siblings[index];
  final next = siblings[index + 1];
  if (current.partLabel.trim().isEmpty || next.partLabel.trim().isEmpty) {
    return null;
  }
  if (current.editionLabel.trim() != next.editionLabel.trim()) {
    return null;
  }
  return next;
}

int resolvedSubtitleOffsetMs(
  String? activeSubtitleId,
  Map<String, int> appliedOffsets,
) {
  if (activeSubtitleId == null || activeSubtitleId == 'off') return 0;
  return appliedOffsets[activeSubtitleId] ?? 0;
}

class SubtitleOffsetCoordinator {
  Future<void> _queue = Future<void>.value();
  int _epoch = 0;

  int get epoch => _epoch;

  int bumpEpoch() => ++_epoch;

  Future<T> enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}

const int minSubtitleOffsetMs = -10000;
const int maxSubtitleOffsetMs = 10000;
const int subtitleOffsetStepMs = 500;

int clampSubtitleOffsetMs(int offsetMs) {
  final snapped =
      (offsetMs / subtitleOffsetStepMs).round() * subtitleOffsetStepMs;
  return snapped.clamp(minSubtitleOffsetMs, maxSubtitleOffsetMs);
}

String formatSubtitleOffset(int offsetMs) {
  final clamped = clampSubtitleOffsetMs(offsetMs);
  if (clamped == 0) return '0.0s';
  final sign = clamped > 0 ? '+' : '-';
  final seconds = (clamped.abs() / 1000).toStringAsFixed(1);
  return '$sign${seconds}s';
}

final _vttCueTimingLinePattern = RegExp(
  r'^(\s*)((?:\d{2,}:)?\d{2}:\d{2}[.,]\d{3})(\s*-->\s*)((?:\d{2,}:)?\d{2}:\d{2}[.,]\d{3})(.*)$',
);

bool _isVttNonCueBlockHeader(String firstTrimmed) {
  bool matchesKeyword(String keyword) =>
      firstTrimmed == keyword ||
      firstTrimmed.startsWith('$keyword ') ||
      firstTrimmed.startsWith('$keyword\t');
  return matchesKeyword('WEBVTT') ||
      matchesKeyword('NOTE') ||
      matchesKeyword('STYLE') ||
      matchesKeyword('REGION');
}

int? parseVttTimestampMs(String timestamp) {
  final normalized = timestamp.trim().replaceAll(',', '.');
  final dotIndex = normalized.lastIndexOf('.');
  if (dotIndex < 0) return null;
  final msPart = normalized.substring(dotIndex + 1);
  if (msPart.length != 3) return null;
  final millis = int.tryParse(msPart);
  if (millis == null || millis < 0) return null;
  final parts = normalized.substring(0, dotIndex).split(':');
  if (parts.length == 2) {
    final minutes = int.tryParse(parts[0]);
    final seconds = int.tryParse(parts[1]);
    if (minutes == null || seconds == null || minutes < 0 || seconds < 0) {
      return null;
    }
    return ((minutes * 60) + seconds) * 1000 + millis;
  }
  if (parts.length == 3) {
    final hours = int.tryParse(parts[0]);
    final minutes = int.tryParse(parts[1]);
    final seconds = int.tryParse(parts[2]);
    if (hours == null ||
        minutes == null ||
        seconds == null ||
        hours < 0 ||
        minutes < 0 ||
        seconds < 0) {
      return null;
    }
    return (((hours * 60) + minutes) * 60 + seconds) * 1000 + millis;
  }
  return null;
}

String formatVttTimestampMs(int totalMs) {
  final safe = max(0, totalMs);
  final hours = safe ~/ 3600000;
  final minutes = (safe % 3600000) ~/ 60000;
  final seconds = (safe % 60000) ~/ 1000;
  final millis = safe % 1000;
  return '${hours.toString().padLeft(2, '0')}:'
      '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}.'
      '${millis.toString().padLeft(3, '0')}';
}

String shiftWebVtt(String vtt, double offsetSeconds) {
  final offsetMs = clampSubtitleOffsetMs((offsetSeconds * 1000).round());
  if (offsetMs == 0) return vtt;
  final bom = vtt.startsWith('\uFEFF') ? '\uFEFF' : '';
  final body = bom.isEmpty ? vtt : vtt.substring(1);
  if (body.isEmpty) return vtt;
  final eol = body.contains('\r\n') ? '\r\n' : '\n';
  final hasTrailingNewline = body.endsWith('\n') || body.endsWith('\r');
  final rawLines = body
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');
  final blocks = <List<String>>[];
  var current = <String>[];
  for (final line in rawLines) {
    if (line.trim().isEmpty) {
      if (current.isNotEmpty) {
        blocks.add(current);
        current = <String>[];
      }
    } else {
      current.add(line);
    }
  }
  if (current.isNotEmpty) blocks.add(current);

  final outputBlocks = <String>[];
  for (final block in blocks) {
    final firstTrimmed = block.first.trim();
    if (_isVttNonCueBlockHeader(firstTrimmed)) {
      outputBlocks.add(block.join(eol));
      continue;
    }
    var timingIndex = -1;
    RegExpMatch? timingMatch = _vttCueTimingLinePattern.firstMatch(block[0]);
    if (timingMatch != null) {
      timingIndex = 0;
    } else if (block.length >= 2 && !block[0].contains('-->')) {
      timingMatch = _vttCueTimingLinePattern.firstMatch(block[1]);
      if (timingMatch != null) timingIndex = 1;
    }
    if (timingIndex < 0 || timingMatch == null) {
      outputBlocks.add(block.join(eol));
      continue;
    }
    final startMs = parseVttTimestampMs(timingMatch.group(2)!);
    final endMs = parseVttTimestampMs(timingMatch.group(4)!);
    if (startMs == null || endMs == null) {
      outputBlocks.add(block.join(eol));
      continue;
    }
    final shiftedEndMs = endMs + offsetMs;
    if (shiftedEndMs <= 0) {
      // Drop cues whose shifted end falls at or before 00:00:00.000.
      continue;
    }
    final shiftedStartMs = max(0, startMs + offsetMs);
    final updatedLines = List<String>.of(block);
    updatedLines[timingIndex] =
        '${timingMatch.group(1)}${formatVttTimestampMs(shiftedStartMs)}'
        '${timingMatch.group(3)}${formatVttTimestampMs(shiftedEndMs)}'
        '${timingMatch.group(5)}';
    outputBlocks.add(updatedLines.join(eol));
  }
  final joined = outputBlocks.join('$eol$eol');
  return '$bom$joined${hasTrailingNewline && joined.isNotEmpty ? eol : ''}';
}

class AudioTrackOption {
  const AudioTrackOption({
    required this.groupIndex,
    required this.trackIndex,
    this.mediaGeneration,
    this.id = '',
    this.language = '',
    this.label = '',
    this.channels,
    this.bitrate,
    this.codec = '',
    this.selected = false,
    this.supported = true,
    this.override = false,
  });

  final int groupIndex, trackIndex;
  final int? mediaGeneration;
  final String id, language, label, codec;
  final int? channels, bitrate;
  final bool selected, supported, override;

  String displayTitle(int order) {
    final trimmedLabel = label.trim();
    final langLabel = _audioLanguageLabel(language);
    if (trimmedLabel.isNotEmpty) {
      if (langLabel.isNotEmpty &&
          !trimmedLabel.toLowerCase().contains(langLabel.toLowerCase())) {
        return '$trimmedLabel · $langLabel';
      }
      return trimmedLabel;
    }
    if (langLabel.isNotEmpty) return '$langLabel · 音轨 $order';
    return '音轨 $order';
  }

  String get detailText {
    final parts = <String>[];
    if (channels != null && channels! > 0) {
      parts.add(switch (channels) {
        1 => '单声道',
        2 => '立体声',
        6 => '5.1 声道',
        8 => '7.1 声道',
        _ => '$channels 声道',
      });
    }
    if (bitrate != null && bitrate! > 0) {
      parts.add('${(bitrate! / 1000).round()} kbps');
    }
    final cleanCodec = codec.trim();
    if (cleanCodec.isNotEmpty) {
      parts.add(cleanCodec.replaceFirst('audio/', '').toUpperCase());
    }
    return parts.join(' · ');
  }
}

String _audioLanguageLabel(String raw) {
  final code = raw.trim().toLowerCase();
  if (code.isEmpty || code == 'und') return '';
  final base = code.split(RegExp(r'[-_]')).first;
  return switch (base) {
    'zh' || 'chi' || 'zho' => '中文',
    'ja' || 'jpn' => '日语',
    'en' || 'eng' => '英语',
    'ko' || 'kor' => '韩语',
    'fr' || 'fra' || 'fre' => '法语',
    'de' || 'deu' || 'ger' => '德语',
    'es' || 'spa' => '西班牙语',
    'ru' || 'rus' => '俄语',
    _ => code.toUpperCase(),
  };
}

List<AudioTrackOption> parseAudioTracks(List<dynamic> raw) {
  final tracks = <AudioTrackOption>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final groupIndex = integer(item['groupIndex']);
    final trackIndex = integer(item['trackIndex']);
    if (groupIndex == null || trackIndex == null) continue;
    tracks.add(
      AudioTrackOption(
        groupIndex: groupIndex,
        trackIndex: trackIndex,
        mediaGeneration: integer(item['mediaGeneration']),
        id: string(item['id']),
        language: string(item['language']),
        label: string(item['label']),
        channels: integer(item['channels']),
        bitrate: integer(item['bitrate']),
        codec: string(item['codec']),
        selected: flag(item['selected']),
        supported: item['supported'] == null || flag(item['supported']),
        override: flag(item['override']),
      ),
    );
  }
  return tracks;
}

class ActionFeedbackPill extends StatelessWidget {
  const ActionFeedbackPill({this.icon, required this.label, super.key});

  final IconData? icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black87,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, color: Colors.white, size: 20),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class UpNextOverlay extends StatelessWidget {
  const UpNextOverlay({
    required this.countdownSeconds,
    required this.label,
    required this.onPlayNow,
    required this.onCancel,
    super.key,
  });

  final int countdownSeconds;
  final String label;
  final VoidCallback onPlayNow;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 340),
      child: Material(
        color: const Color(0xE6141417),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: Colors.white24),
        ),
        elevation: 4,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.skip_next_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '$countdownSeconds 秒后播放下一卷 · $label',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white70,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: onCancel,
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 6),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onPressed: onPlayNow,
                    child: const Text('立即播放'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SeekStepIcon extends StatelessWidget {
  const _SeekStepIcon({required this.seconds, required this.forward});

  final int seconds;
  final bool forward;

  @override
  Widget build(BuildContext context) {
    if (seconds == 5 || seconds == 10 || seconds == 30) {
      return Icon(
        forward ? forwardSeekStepIcon(seconds) : replaySeekStepIcon(seconds),
      );
    }
    final baseIcon = Icon(Icons.replay_rounded, size: 24);
    return SizedBox(
      width: 24,
      height: 24,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (forward)
            Transform.flip(flipX: true, child: baseIcon)
          else
            baseIcon,
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '$seconds',
              textScaler: TextScaler.noScaling,
              style: const TextStyle(
                fontSize: 8.5,
                fontWeight: FontWeight.w800,
                height: 1,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class PlayerControlBar extends StatelessWidget {
  const PlayerControlBar({
    required this.ready,
    required this.playing,
    required this.canSeek,
    required this.fullscreen,
    required this.showSubtitle,
    required this.subtitleActive,
    required this.speed,
    this.seekStepSeconds = defaultSeekStepSeconds,
    required this.onPlayPause,
    required this.onReplay10,
    required this.onForward10,
    required this.onSpeedOpened,
    required this.onSpeedCanceled,
    required this.onSpeedSelected,
    required this.onSubtitle,
    this.onAudio,
    required this.onFullscreen,
    this.onPip,
    super.key,
  });

  final bool ready, playing, canSeek, fullscreen, showSubtitle, subtitleActive;
  final double speed;
  final int seekStepSeconds;
  final VoidCallback onPlayPause,
      onReplay10,
      onForward10,
      onSpeedOpened,
      onSpeedCanceled,
      onSubtitle,
      onFullscreen;
  final VoidCallback? onAudio, onPip;
  final ValueChanged<double> onSpeedSelected;

  @override
  Widget build(BuildContext context) {
    final compact = VisualDensity.compact;
    const constraints = BoxConstraints(minWidth: 36, minHeight: 44);
    final accent = Theme.of(context).colorScheme.primary;
    Widget slot(Widget child) => Expanded(child: Center(child: child));
    // Order: 后退、快进、倍速、暂停（物理居中）、字幕、音频、全屏（最右）
    return Row(
      children: [
        slot(
          IconButton(
            tooltip: '后退 $seekStepSeconds 秒',
            visualDensity: compact,
            constraints: constraints,
            padding: EdgeInsets.zero,
            onPressed: canSeek ? onReplay10 : null,
            icon: _SeekStepIcon(seconds: seekStepSeconds, forward: false),
          ),
        ),
        slot(
          IconButton(
            tooltip: '前进 $seekStepSeconds 秒',
            visualDensity: compact,
            constraints: constraints,
            padding: EdgeInsets.zero,
            onPressed: canSeek ? onForward10 : null,
            icon: _SeekStepIcon(seconds: seekStepSeconds, forward: true),
          ),
        ),
        slot(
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
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${speed == speed.roundToDouble() ? speed.toInt() : speed}×',
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        slot(
          IconButton(
            tooltip: playing ? '暂停' : '播放',
            visualDensity: compact,
            constraints: constraints,
            padding: EdgeInsets.zero,
            iconSize: 28,
            onPressed: ready ? onPlayPause : null,
            icon: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            ),
          ),
        ),
        if (showSubtitle)
          slot(
            IconButton(
              tooltip: '字幕',
              visualDensity: compact,
              constraints: constraints,
              padding: EdgeInsets.zero,
              onPressed: ready ? onSubtitle : null,
              color: subtitleActive ? accent : null,
              icon: Icon(
                subtitleActive ? Icons.subtitles : Icons.subtitles_outlined,
              ),
            ),
          ),
        if (onAudio != null)
          slot(
            IconButton(
              tooltip: '音轨',
              visualDensity: compact,
              constraints: constraints,
              padding: EdgeInsets.zero,
              onPressed: ready ? onAudio : null,
              icon: const Icon(Icons.audiotrack_outlined),
            ),
          ),
        if (onPip != null)
          slot(
            IconButton(
              tooltip: '画中画',
              visualDensity: compact,
              constraints: constraints,
              padding: EdgeInsets.zero,
              onPressed: ready ? onPip : null,
              icon: const Icon(Icons.picture_in_picture_alt),
            ),
          ),
        slot(
          IconButton(
            tooltip: fullscreen ? '退出全屏' : '全屏',
            visualDensity: compact,
            constraints: constraints,
            padding: EdgeInsets.zero,
            onPressed: onFullscreen,
            icon: Icon(fullscreen ? Icons.fullscreen_exit : Icons.fullscreen),
          ),
        ),
      ],
    );
  }
}

class _OnlineSubtitleSearchSheet extends StatefulWidget {
  const _OnlineSubtitleSearchSheet({
    required this.repo,
    required this.assetId,
    required this.initialQuery,
  });

  final Repository repo;
  final int assetId;
  final String initialQuery;

  @override
  State<_OnlineSubtitleSearchSheet> createState() =>
      _OnlineSubtitleSearchSheetState();
}

class _OnlineSubtitleSearchSheetState
    extends State<_OnlineSubtitleSearchSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialQuery,
  );
  String _language = 'zh';
  String _activeQuery = '';
  String _activeLanguage = 'zh';
  bool _searching = false;
  bool _loadingMore = false;
  bool _hasSearched = false;
  bool _hasMore = false;
  int _offset = 0;
  int _searchGen = 0;
  int _pageGen = 0;
  int _pickGen = 0;
  String _source = 'SubtitleCat';
  String? _error;
  List<OnlineSubtitleHit> _results = const [];
  String? _busyHitId;
  final Map<String, List<OnlineSubtitleFile>> _expandedFiles = {};

  @override
  void initState() {
    super.initState();
    // 仅预填关键词，等待用户确认后再发起在线搜索请求。
  }

  @override
  void dispose() {
    _searchGen++;
    _pageGen++;
    _pickGen++;
    _controller.dispose();
    super.dispose();
  }

  Future<void> _runSearch({required bool reset}) async {
    if (!reset) {
      if (_searching || _loadingMore || !_hasMore || _activeQuery.isEmpty) {
        return;
      }
      final searchGen = _searchGen;
      final pageGen = ++_pageGen;
      final nextOffset = _offset + 6;
      setState(() {
        _error = null;
        _loadingMore = true;
      });
      try {
        final res = await widget.repo.searchOnlineSubtitles(
          _activeQuery,
          offset: nextOffset,
          language: _activeLanguage,
        );
        if (!mounted || searchGen != _searchGen || pageGen != _pageGen) return;
        setState(() {
          _loadingMore = false;
          _source = res.source;
          _offset = nextOffset;
          _hasMore = res.more;
          final seen = {for (final item in _results) item.id};
          _results = [
            ..._results,
            for (final item in res.results)
              if (seen.add(item.id)) item,
          ];
        });
      } catch (error) {
        if (!mounted || searchGen != _searchGen || pageGen != _pageGen) return;
        setState(() {
          _loadingMore = false;
          _error = errorText(error);
        });
      }
      return;
    }

    final query = _controller.text.trim();
    if (query.length < 3 || query.length > 200) {
      _searchGen++;
      _pageGen++;
      _pickGen++;
      setState(() {
        _error = '请输入 3～200 个字符的关键词（如番号或片名）';
        _hasSearched = true;
        _searching = false;
        _loadingMore = false;
        _activeQuery = '';
        _results = const [];
        _hasMore = false;
        _offset = 0;
        _expandedFiles.clear();
        _busyHitId = null;
      });
      return;
    }
    final searchGen = ++_searchGen;
    final pageGen = ++_pageGen;
    _pickGen++;
    _activeQuery = query;
    _activeLanguage = _language;
    setState(() {
      _error = null;
      _hasSearched = true;
      _searching = true;
      _loadingMore = false;
      _results = const [];
      _hasMore = false;
      _offset = 0;
      _expandedFiles.clear();
      _busyHitId = null;
    });
    try {
      final res = await widget.repo.searchOnlineSubtitles(
        _activeQuery,
        offset: 0,
        language: _activeLanguage,
      );
      if (!mounted || searchGen != _searchGen || pageGen != _pageGen) return;
      setState(() {
        _searching = false;
        _source = res.source;
        _offset = 0;
        _hasMore = res.more;
        _results = res.results;
      });
    } catch (error) {
      if (!mounted || searchGen != _searchGen || pageGen != _pageGen) return;
      setState(() {
        _searching = false;
        _error = errorText(error);
      });
    }
  }

  Future<void> _selectHit(OnlineSubtitleHit hit) async {
    if (_busyHitId != null) return;
    final cached = _expandedFiles[hit.id];
    if (cached != null) {
      if (cached.length == 1) {
        await _downloadFile(hit, cached.first);
      } else {
        setState(() => _expandedFiles.remove(hit.id));
      }
      return;
    }
    final searchGen = _searchGen;
    final pickGen = _pickGen;
    final requestLang = _activeLanguage;
    setState(() {
      _busyHitId = hit.id;
      _error = null;
    });
    try {
      final files = await widget.repo.onlineSubtitleFiles(
        hit.id,
        language: requestLang,
      );
      if (!mounted || searchGen != _searchGen || pickGen != _pickGen) return;
      if (files.isEmpty) {
        setState(() {
          _busyHitId = null;
          _error = '该条目暂无可用字幕文件，请尝试其他结果';
        });
        return;
      }
      if (files.length == 1) {
        await _downloadFile(
          hit,
          files.first,
          keepBusy: true,
          requestLanguage: requestLang,
          expectedSearchGen: searchGen,
          expectedPickGen: pickGen,
        );
        return;
      }
      setState(() {
        _busyHitId = null;
        _expandedFiles[hit.id] = files;
      });
    } catch (error) {
      if (!mounted || searchGen != _searchGen || pickGen != _pickGen) return;
      setState(() {
        _busyHitId = null;
        _error = errorText(error);
      });
    }
  }

  Future<void> _downloadFile(
    OnlineSubtitleHit hit,
    OnlineSubtitleFile file, {
    bool keepBusy = false,
    String? requestLanguage,
    int? expectedSearchGen,
    int? expectedPickGen,
  }) async {
    if (!keepBusy && _busyHitId != null) return;
    final searchGen = expectedSearchGen ?? _searchGen;
    final pickGen = expectedPickGen ?? _pickGen;
    final lang = requestLanguage ?? _activeLanguage;
    if (!keepBusy) {
      setState(() {
        _busyHitId = hit.id;
        _error = null;
      });
    }
    try {
      final downloaded = await widget.repo.downloadOnlineSubtitle(
        widget.assetId,
        hit.id,
        file,
        language: lang,
        displayName: hit.title,
      );
      if (!mounted || searchGen != _searchGen || pickGen != _pickGen) return;
      final route = ModalRoute.of(context);
      if (route == null || !route.isCurrent) {
        setState(() => _busyHitId = null);
        return;
      }
      Navigator.of(context).pop(downloaded);
    } catch (error) {
      if (!mounted || searchGen != _searchGen || pickGen != _pickGen) return;
      setState(() {
        _busyHitId = null;
        _error = errorText(error);
      });
    }
  }

  void _closeSheet() {
    _pickGen++;
    final route = ModalRoute.of(context);
    if (route != null && route.isCurrent) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.peach;
    final insetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: insetsBottom),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxH = constraints.hasBoundedHeight
                ? (insetsBottom > 0
                      ? constraints.maxHeight
                      : constraints.maxHeight * 0.85)
                : 520.0;
            final titleRow = Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '在线搜索字幕',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: _closeSheet,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            );
            final pinTitle = maxH >= 160;
            final header = Padding(
              padding: EdgeInsets.fromLTRB(16, pinTitle ? 4 : 12, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!pinTitle) ...[titleRow, const SizedBox(height: 2)],
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) => _runSearch(reset: true),
                          decoration: InputDecoration(
                            hintText: '输入番号或关键词（至少 3 个字符）',
                            isDense: true,
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon:
                                ValueListenableBuilder<TextEditingValue>(
                                  valueListenable: _controller,
                                  builder: (_, value, _) => value.text.isEmpty
                                      ? const SizedBox.shrink()
                                      : IconButton(
                                          tooltip: '清除',
                                          onPressed: () {
                                            _controller.clear();
                                            setState(() => _error = null);
                                          },
                                          icon: const Icon(Icons.clear_rounded),
                                        ),
                                ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _searching
                            ? null
                            : () => _runSearch(reset: true),
                        child: const Text('搜索'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final (code, label) in const [
                        ('zh', '中文（简/繁）'),
                        ('en', 'English'),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: _language == code,
                          onSelected: _searching
                              ? null
                              : (selected) {
                                  if (!selected || _language == code) return;
                                  setState(() => _language = code);
                                  if (_controller.text.trim().length >= 3) {
                                    unawaited(_runSearch(reset: true));
                                  }
                                },
                        ),
                      Text(
                        '来源：$_source',
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall?.copyWith(color: t.inkTertiary),
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            );
            final scrollView = CustomScrollView(
              slivers: [
                SliverToBoxAdapter(child: header),
                const SliverToBoxAdapter(child: Divider(height: 1)),
                if (_searching)
                  const SliverToBoxAdapter(
                    child: Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: CircularProgressIndicator(),
                      ),
                    ),
                  )
                else if (_results.isEmpty)
                  SliverToBoxAdapter(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          _hasSearched
                              ? '未找到匹配字幕，可尝试修改番号或切换语言'
                              : '输入番号或关键词后点击「搜索」',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: t.inkSecondary),
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                    sliver: SliverList.separated(
                      itemCount: _results.length + (_hasMore ? 1 : 0),
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: t.border),
                      itemBuilder: (context, index) {
                        if (index >= _results.length) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Center(
                              child: OutlinedButton(
                                onPressed: _loadingMore
                                    ? null
                                    : () => _runSearch(reset: false),
                                child: _loadingMore
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Text('加载更多'),
                              ),
                            ),
                          );
                        }
                        final hit = _results[index];
                        final isBusy = _busyHitId == hit.id;
                        final files = _expandedFiles[hit.id];
                        final langs = hit.languages
                            .map(subtitleLanguageLabel)
                            .join(' · ');
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              title: Text(
                                hit.title.isEmpty ? '未命名字幕' : hit.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                [
                                  if (langs.isNotEmpty) langs,
                                  hit.format.toUpperCase(),
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: isBusy
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Icon(
                                      files != null
                                          ? Icons.expand_less_rounded
                                          : Icons.download_rounded,
                                    ),
                              onTap: _busyHitId != null
                                  ? null
                                  : () => _selectHit(hit),
                            ),
                            if (files != null && files.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  0,
                                  12,
                                  10,
                                ),
                                child: Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    for (final file in files)
                                      ActionChip(
                                        avatar: const Icon(
                                          Icons.subtitles_outlined,
                                          size: 16,
                                        ),
                                        label: Text(
                                          subtitleLanguageLabel(file.language),
                                        ),
                                        onPressed: _busyHitId != null
                                            ? null
                                            : () => _downloadFile(hit, file),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
              ],
            );
            return SizedBox(
              height: maxH,
              child: pinTitle
                  ? Column(
                      children: [
                        titleRow,
                        Expanded(child: scrollView),
                      ],
                    )
                  : scrollView,
            );
          },
        ),
      ),
    );
  }
}
