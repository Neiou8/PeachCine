package app.peachcine.android

import android.app.PictureInPictureParams
import android.content.ComponentName
import android.content.Context
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Base64
import android.util.Rational
import android.view.LayoutInflater
import android.view.View
import android.view.WindowManager
import androidx.annotation.OptIn
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import androidx.media3.ui.SubtitleView
import com.google.common.util.concurrent.ListenableFuture
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import okhttp3.HttpUrl.Companion.toHttpUrl

@OptIn(UnstableApi::class)
class MainActivity : FlutterFragmentActivity() {
    private var surface: PlayerView? = null
    private var player: ExoPlayer? = null
    private var controllerFuture: ListenableFuture<MediaController>? = null
    private var sink: EventChannel.EventSink? = null
    private val handler = Handler(Looper.getMainLooper())
    private var background = false
    private var baseItem: MediaItem? = null
    private val loadedSubtitles = LinkedHashMap<String, MediaItem.SubtitleConfiguration>()
    private var activeSubtitleId: String? = null
    private var subtitlesEnabled = true
    private var seekRequest = 0
    private var decoderName = ""
    private var codec = ""
    private var lastError: Pair<String, Int>? = null
    private var savedBrightness: Float? = null
    private var savedVolume: Int? = null
    private var subtitleScale = 1.0f
    private var subtitleBottom = 0.08f
    private var resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
    private var normalSpeed = 1.0f
    private var speedBoostActive = false

    private val tick = object : Runnable {
        override fun run() {
            publish()
            handler.postDelayed(this, 500)
        }
    }

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) = publish()
        override fun onTracksChanged(tracks: Tracks) {
            val active = player ?: return
            if (subtitlesEnabled && activeSubtitleId != null) {
                applySubtitleSelection(active, activeSubtitleId)
            }
        }
        override fun onRenderedFirstFrame() {
            val timing = PlaybackService.current?.startup ?: return
            if (timing.firstFrame == null && timing.started > 0) timing.firstFrame = timing.elapsed()
            publish()
        }
        override fun onPlayerError(error: PlaybackException) {
            val response = generateSequence(error.cause) { it.cause }
                .filterIsInstance<HttpDataSource.InvalidResponseCodeException>().firstOrNull()?.responseCode ?: 0
            lastError = error.errorCodeName to response
            publish()
        }
    }
    private val analytics = object : AnalyticsListener {
        override fun onVideoDecoderInitialized(eventTime: AnalyticsListener.EventTime,
            decoderName: String, initializedTimestampMs: Long, initializationDurationMs: Long) {
            this@MainActivity.decoderName = decoderName
            publish()
        }

        override fun onVideoInputFormatChanged(eventTime: AnalyticsListener.EventTime,
            format: Format, decoderReuseEvaluation: androidx.media3.exoplayer.DecoderReuseEvaluation?) {
            codec = format.codecs ?: format.sampleMimeType.orEmpty()
            publish()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableHighRefreshRate()
    }

    override fun onResume() {
        super.onResume()
        enableHighRefreshRate()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        enableHighRefreshRate()
    }

    @Suppress("DEPRECATION")
    private fun enableHighRefreshRate() {
        val currentDisplay = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            windowManager.defaultDisplay
        } ?: return
        val active = currentDisplay.mode ?: return
        val best = currentDisplay.supportedModes
            .filter { it.physicalWidth == active.physicalWidth && it.physicalHeight == active.physicalHeight }
            .maxByOrNull { it.refreshRate } ?: return
        val params = window.attributes
        if (params.preferredDisplayModeId != best.modeId || params.preferredRefreshRate != best.refreshRate) {
            params.preferredDisplayModeId = best.modeId
            params.preferredRefreshRate = best.refreshRate
            window.attributes = params
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "app.peachcine.android/video", object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, id: Int, args: Any?): PlatformView {
                    val view = (LayoutInflater.from(context).inflate(R.layout.peach_player_view, null) as PlayerView).apply {
                        useController = false
                        resizeMode = this@MainActivity.resizeMode
                        player = this@MainActivity.player
                    }
                    view.addOnLayoutChangeListener { _, _, top, _, bottom, _, oldTop, _, oldBottom ->
                        if ((bottom - top) != (oldBottom - oldTop)) {
                            applySubtitleStyle(view)
                        }
                    }
                    surface = view
                    applySubtitleStyle(view)
                    return object : PlatformView {
                        override fun getView(): View = view
                        override fun dispose() {
                            view.player = null
                            if (surface === view) surface = null
                        }
                    }
                }
            })
        MethodChannel(messenger, "app.peachcine.android/player").setMethodCallHandler(::command)
        MethodChannel(messenger, "app.peachcine.android/system").setMethodCallHandler { call, result ->
            if (call.method != "secure") {
                result.notImplemented()
            } else {
                if (call.arguments == true) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                result.success(null)
            }
        }
        EventChannel(messenger, "app.peachcine.android/events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                sink = events
                handler.removeCallbacks(tick)
                handler.post(tick)
            }

            override fun onCancel(arguments: Any?) {
                sink = null
                handler.removeCallbacks(tick)
            }
        })
    }

    private fun publish() {
        val active = player ?: return
        sink?.success(mapOf(
            "position" to active.currentPosition,
            "responseMs" to PlaybackService.current?.startup?.firstResponse?.get()?.takeIf { it >= 0 },
            "firstFrameMs" to PlaybackService.current?.startup?.firstFrame,
            "aheadMs" to active.totalBufferedDuration,
            "seekRequest" to seekRequest,
            "duration" to active.duration.takeUnless { it == C.TIME_UNSET },
            "playing" to active.isPlaying,
            "buffering" to (active.playbackState == Player.STATE_BUFFERING),
            "ended" to (active.playbackState == Player.STATE_ENDED),
            "pip" to isInPictureInPictureMode,
            "decoder" to decoderName,
            "codec" to codec,
            "error" to lastError?.first,
            "status" to lastError?.second
        ))
    }

    private fun initialize(call: MethodCall, result: MethodChannel.Result) {
        release(resetWindow = false)
        val origin = requireNotNull(call.argument<String>("origin")).toHttpUrl()
        val token = call.argument<String>("token").orEmpty()
        val decoder = call.argument<String>("decoder").orEmpty()
        background = call.argument<Boolean>("background") == true
        val future = MediaController.Builder(this,
            SessionToken(this, ComponentName(this, PlaybackService::class.java))).buildAsync()
        controllerFuture = future
        future.addListener({
            if (controllerFuture !== future) {
                result.error("cancelled", "播放已关闭", null)
            } else {
                try {
                    future.get()
                    val active = requireNotNull(PlaybackService.current).configure(origin, token, decoder)
                    player = active
                    surface?.player = active
                    active.addListener(listener)
                    active.addAnalyticsListener(analytics)
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                } catch (_: Exception) {
                    release()
                    result.error("initialization", "无法启动原生播放器", null)
                }
            }
        }, ContextCompat.getMainExecutor(this))
    }

    private fun command(call: MethodCall, result: MethodChannel.Result) {
        try {
            if (call.method == "initializePlayer") {
                initialize(call, result)
                return
            }
            val active = player
            when (call.method) {
                "setMedia" -> {
                    requireNotNull(active)
                    loadedSubtitles.clear()
                    PlaybackService.current?.allowedSubtitleUris = emptySet()
                    val builder = MediaItem.Builder().setUri(requireNotNull(call.argument<String>("url")))
                        .setMediaMetadata(MediaMetadata.Builder().setTitle(call.argument<String>("title")).build())
                    if (call.argument<Boolean>("hls") == true) builder.setMimeType(MimeTypes.APPLICATION_M3U8)
                    baseItem = builder.build()
                    val initialSubtitle = registerSubtitle(call.argument<Map<String, String>>("subtitle"))
                    subtitlesEnabled = call.argument<Boolean>("subtitlesOff") != true
                    activeSubtitleId = initialSubtitle?.id
                    selectTextTracks(active, subtitlesEnabled, activeSubtitleId)
                    lastError = null
                    val item = if (loadedSubtitles.isEmpty()) requireNotNull(baseItem)
                        else builder.setSubtitleConfigurations(loadedSubtitles.values.toList()).build()
                    PlaybackService.current?.startup?.started = android.os.SystemClock.elapsedRealtime()
                    active.setMediaItem(item, call.argument<Number>("startPositionMs")?.toLong() ?: 0L)
                    active.prepare()
                    active.play()
                }
                "play" -> active?.play()
                "pause" -> active?.pause()
                "seekTo" -> {
                    val target = requireNotNull(call.argument<Number>("position")).toLong()
                    requireNotNull(active)
                    active.seekTo(target)
                    seekRequest = requireNotNull(call.argument<Number>("request")).toInt()
                    publish()
                }
                "setSpeed" -> {
                    val value = (call.arguments as Number).toFloat().coerceIn(0.25f, 4.0f)
                    normalSpeed = value
                    speedBoostActive = false
                    active?.setPlaybackSpeed(value)
                }
                "startSpeedBoost" -> {
                    requireNotNull(active)
                    if (!speedBoostActive) {
                        normalSpeed = active.playbackParameters.speed
                        speedBoostActive = true
                    }
                    active.setPlaybackSpeed(2.0f)
                }
                "stopSpeedBoost" -> restoreBoostSpeed()
                "setResizeMode" -> {
                    val mode = when (call.arguments as? String) {
                        "zoom" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                        "fill" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
                        else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
                    }
                    resizeMode = mode
                    surface?.resizeMode = mode
                }
                "setSubtitleStyle" -> {
                    val scale = (call.argument<Number>("sizeScale")?.toFloat() ?: 1.0f).coerceIn(0.6f, 2.0f)
                    val bottom = (call.argument<Number>("bottomFraction")?.toFloat() ?: 0.08f).coerceIn(0.02f, 0.3f)
                    subtitleScale = scale
                    subtitleBottom = bottom
                    surface?.let(::applySubtitleStyle)
                }
                "clearSubtitle" -> {
                    subtitlesEnabled = false
                    selectTextTracks(requireNotNull(active), false, null)
                }
                "setSubtitle" -> {
                    requireNotNull(active)
                    val id = requireNotNull(call.argument<String>("id"))
                    val alreadyLoaded = loadedSubtitles.containsKey(id)
                    subtitlesEnabled = true
                    activeSubtitleId = id
                    if (!alreadyLoaded) {
                        val item = requireNotNull(baseItem)
                        val position = active.currentPosition
                        val playing = active.playWhenReady
                        requireNotNull(registerSubtitle(call.arguments as? Map<*, *>))
                        lastError = null
                        active.setMediaItem(
                            item.buildUpon().setSubtitleConfigurations(loadedSubtitles.values.toList()).build(),
                            position
                        )
                        active.prepare()
                        active.playWhenReady = playing
                    }
                    selectTextTracks(active, true, id)
                    result.success(!alreadyLoaded)
                    return
                }
                "enterFullscreen" -> fullscreen(true)
                "exitFullscreen" -> fullscreen(false)
                "hideSystemBars" -> setSystemBars(false)
                "showSystemBars" -> setSystemBars(true)
                "enterPip" -> {
                    requireNotNull(active)
                    val width = active.videoSize.width
                    val height = active.videoSize.height
                    val ratio = if (width > 0 && height > 0 && width.toDouble() / height in 0.42..2.39)
                        Rational(width, height) else Rational(16, 9)
                    check(enterPictureInPictureMode(PictureInPictureParams.Builder().setAspectRatio(ratio).build()))
                }
                "getControlState" -> {
                    val manager = getSystemService(AudioManager::class.java)
                    val maxVol = manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                    val curVol = manager.getStreamVolume(AudioManager.STREAM_MUSIC)
                    savedVolume = curVol
                    val currentWindowBrightness = window.attributes.screenBrightness
                    savedBrightness = currentWindowBrightness
                    val brightness = if (currentWindowBrightness >= 0f) {
                        currentWindowBrightness
                    } else {
                        val sys = try {
                            Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS)
                        } catch (_: Exception) {
                            128
                        }
                        (sys / 255f).coerceIn(0.05f, 1f)
                    }
                    result.success(mapOf(
                        "brightness" to brightness.toDouble(),
                        "volume" to (curVol.toDouble() / maxVol.toDouble())
                    ))
                    return
                }
                "setBrightness" -> {
                    val level = (call.arguments as Number).toFloat().coerceIn(0.05f, 1f)
                    val attributes = window.attributes
                    attributes.screenBrightness = level
                    window.attributes = attributes
                }
                "setVolume" -> {
                    val level = (call.arguments as Number).toFloat().coerceIn(0f, 1f)
                    val manager = getSystemService(AudioManager::class.java)
                    val maxVol = manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                    val target = (level * maxVol).toInt().coerceIn(0, maxVol)
                    manager.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                }
                "restoreControlState" -> {
                    val kind = call.arguments as? String
                    if (kind == "brightness") {
                        savedBrightness?.let { prev ->
                            val attributes = window.attributes
                            attributes.screenBrightness = prev
                            window.attributes = attributes
                        }
                    } else if (kind == "volume") {
                        savedVolume?.let { prev ->
                            val manager = getSystemService(AudioManager::class.java)
                            manager.setStreamVolume(AudioManager.STREAM_MUSIC, prev, 0)
                        }
                    }
                }
                "brightness" -> {
                    val delta = (call.arguments as Number).toFloat()
                    val attributes = window.attributes
                    val base = if (attributes.screenBrightness < 0) 0.5f else attributes.screenBrightness
                    attributes.screenBrightness = (base + delta).coerceIn(0.05f, 1f)
                    window.attributes = attributes
                }
                "volume" -> {
                    val delta = (call.arguments as Number).toFloat()
                    val manager = getSystemService(AudioManager::class.java)
                    manager.adjustStreamVolume(AudioManager.STREAM_MUSIC,
                        if (delta > 0) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER, 0)
                }
                "release" -> release(call.arguments as? Boolean ?: true)
                else -> { result.notImplemented(); return }
            }
            result.success(null)
        } catch (_: Exception) {
            result.error("player", "播放器操作失败", null)
        }
    }

    private fun applySubtitleStyle(view: PlayerView) {
        view.subtitleView?.apply {
            setApplyEmbeddedStyles(false)
            setApplyEmbeddedFontSizes(false)
            setFractionalTextSize(SubtitleView.DEFAULT_TEXT_SIZE_FRACTION * subtitleScale)
            setBottomPaddingFraction(0.08f)
            val liftRatio = if (subtitleBottom >= 0.14f) 0.16f else 0.06f
            val extraBottomPx = (view.height * liftRatio).toInt()
                .coerceIn(0, (view.height * 0.35f).toInt())
            setPadding(paddingLeft, paddingTop, paddingRight, extraBottomPx)
        }
    }

    private fun restoreBoostSpeed() {
        if (!speedBoostActive) return
        speedBoostActive = false
        player?.setPlaybackSpeed(normalSpeed)
    }

    private fun registerSubtitle(args: Map<*, *>?): MediaItem.SubtitleConfiguration? {
        val id = args?.get("id") as? String
        val content = args?.get("text") as? String
        if (id == null || content == null) return null
        loadedSubtitles[id]?.let { return it }
        val encoded = Base64.encodeToString(content.toByteArray(Charsets.UTF_8), Base64.NO_WRAP)
        val uri = Uri.parse("data:text/vtt;base64,$encoded")
        val config = MediaItem.SubtitleConfiguration.Builder(uri)
            .setId(id)
            .setMimeType(MimeTypes.TEXT_VTT)
            .setLabel(args["name"] as? String)
            .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
            .build()
        loadedSubtitles[id] = config
        PlaybackService.current?.allowedSubtitleUris = loadedSubtitles.values.map { it.uri }.toSet()
        return config
    }

    private fun selectTextTracks(player: ExoPlayer, enabled: Boolean, targetId: String?) {
        val builder = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, !enabled)
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
        if (enabled && targetId != null) {
            findSubtitleOverride(player.currentTracks, targetId)?.let { builder.addOverride(it) }
        }
        player.trackSelectionParameters = builder.build()
    }

    private fun applySubtitleSelection(player: ExoPlayer, targetId: String?) {
        if (targetId == null || loadedSubtitles.size <= 1) return
        val override = findSubtitleOverride(player.currentTracks, targetId) ?: return
        val existing = player.trackSelectionParameters.overrides.values
        if (existing.any { it.mediaTrackGroup == override.mediaTrackGroup && it.trackIndices == override.trackIndices }) {
            return
        }
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .addOverride(override)
            .build()
    }

    private fun findSubtitleOverride(tracks: Tracks, targetId: String): TrackSelectionOverride? {
        val label = loadedSubtitles[targetId]?.label
        var fallback: TrackSelectionOverride? = null
        for (group in tracks.groups) {
            if (group.type != C.TRACK_TYPE_TEXT) continue
            for (index in 0 until group.length) {
                val format = group.getTrackFormat(index)
                val fid = format.id
                if (fid == targetId || (fid != null && fid.endsWith(":$targetId"))) {
                    return TrackSelectionOverride(group.mediaTrackGroup, listOf(index))
                }
                if (fallback == null && label != null && format.label == label) {
                    fallback = TrackSelectionOverride(group.mediaTrackGroup, listOf(index))
                }
            }
        }
        return fallback
    }

    private fun setSystemBars(visible: Boolean) {
        val insets = WindowCompat.getInsetsController(window, window.decorView)
        if (visible) {
            insets.show(WindowInsetsCompat.Type.systemBars())
        } else {
            insets.systemBarsBehavior = androidx.core.view.WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            insets.hide(WindowInsetsCompat.Type.systemBars())
        }
    }

    private fun fullscreen(enabled: Boolean) {
        requestedOrientation = if (enabled) ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            else ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        setSystemBars(!enabled)
    }

    private fun release(resetWindow: Boolean = true) {
        restoreBoostSpeed()
        normalSpeed = 1.0f
        surface?.player = null
        player?.removeListener(listener)
        player?.removeAnalyticsListener(analytics)
        player?.stop()
        player?.clearMediaItems()
        if (player != null) PlaybackService.current?.allowedSubtitleUris = emptySet()
        player = null
        baseItem = null
        loadedSubtitles.clear()
        activeSubtitleId = null
        subtitlesEnabled = true
        seekRequest = 0
        lastError = null
        decoderName = ""
        codec = ""
        savedBrightness = null
        savedVolume = null
        controllerFuture?.let(MediaController::releaseFuture)
        controllerFuture = null
        if (!resetWindow) return
        setSystemBars(true)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val attributes = window.attributes
        attributes.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        window.attributes = attributes
    }

    override fun onPictureInPictureModeChanged(inPip: Boolean, configuration: Configuration) {
        super.onPictureInPictureModeChanged(inPip, configuration)
        if (inPip) restoreBoostSpeed()
        if (!inPip && !background && !hasWindowFocus()) player?.pause()
        publish()
    }

    override fun onStop() {
        restoreBoostSpeed()
        if (!background && !isInPictureInPictureMode) player?.pause()
        super.onStop()
    }

    override fun onDestroy() {
        handler.removeCallbacks(tick)
        release()
        super.onDestroy()
    }
}
