package app.peachcine.android

import android.app.PictureInPictureParams
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioManager
import android.media.MediaCodecInfo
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
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.Lifecycle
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
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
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
import java.io.File
import okhttp3.HttpUrl.Companion.toHttpUrl

@OptIn(UnstableApi::class)
class MainActivity : FlutterFragmentActivity() {
    private var surface: PlayerView? = null
    private var player: ExoPlayer? = null
    private var controllerFuture: ListenableFuture<MediaController>? = null
    private var sink: EventChannel.EventSink? = null
    private val handler = Handler(Looper.getMainLooper())
    private var background = false
    private var privacyNotification = false
    private var currentRawTitle: String? = null
    private var baseItem: MediaItem? = null

    private fun buildMediaMetadata(rawTitle: String?): MediaMetadata =
        if (privacyNotification) {
            PlaybackService.SANITIZED_METADATA
        } else {
            MediaMetadata.Builder()
                .setTitle(rawTitle)
                .build()
        }

    private fun refreshActiveMediaMetadata() {
        PlaybackService.current?.setPrivacyNotification(privacyNotification)
        val currentBase = baseItem ?: return
        val metadata = buildMediaMetadata(currentRawTitle)
        val updatedBase = currentBase.buildUpon().setMediaMetadata(metadata).build()
        baseItem = updatedBase
        val active = player ?: return
        if (active.mediaItemCount > 0) {
            val index = active.currentMediaItemIndex
            val currentItem = active.getMediaItemAt(index)
            val updatedItem = currentItem.buildUpon().setMediaMetadata(metadata).build()
            active.replaceMediaItem(index, updatedItem)
        }
    }
    private var mediaGeneration = 0
    private val loadedSubtitles = LinkedHashMap<String, MediaItem.SubtitleConfiguration>()
    private var activeSubtitleId: String? = null
    private var subtitlesEnabled = true
    private var seekRequest = 0
    private var seekToken = 0
    private var seekInFlight = false
    private var seekAcked = false
    private var seekIndicatorShown = false
    private var activityStopped = false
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

    private val seekIndicatorRunnable = Runnable {
        if (seekInFlight && !seekIndicatorShown) {
            seekIndicatorShown = true
            publish()
        }
    }

    private val pendingPipExitPause = Runnable {
        if (!isInPictureInPictureMode && !background &&
            (activityStopped || !lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED))) {
            player?.pause()
            publish()
        }
    }

    private val tick = object : Runnable {
        override fun run() {
            publish()
            handler.postDelayed(this, 500)
        }
    }

    private fun resetSeekingState() {
        seekToken++
        handler.removeCallbacks(seekIndicatorRunnable)
        seekInFlight = false
        seekAcked = false
        seekIndicatorShown = false
    }

    private fun maybeClearSeeking(active: Player) {
        if (!seekInFlight) return
        val state = active.playbackState
        if (state == Player.STATE_IDLE || state == Player.STATE_ENDED ||
            (seekAcked && state != Player.STATE_BUFFERING)) {
            handler.removeCallbacks(seekIndicatorRunnable)
            seekInFlight = false
            seekAcked = false
            seekIndicatorShown = false
        }
    }

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) {
            maybeClearSeeking(player)
            publish()
        }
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
            resetSeekingState()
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

    override fun onStart() {
        super.onStart()
        activityStopped = false
        handler.removeCallbacks(pendingPipExitPause)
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
            when (call.method) {
                "secure" -> {
                    if (call.arguments == true) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(null)
                }
                "privacyNotification" -> {
                    privacyNotification = call.arguments == true
                    refreshActiveMediaMetadata()
                    result.success(null)
                }
                "openUrl" -> {
                    val raw = (call.arguments as? String)?.trim().orEmpty()
                    val allowedExternalUrls = setOf(
                        "https://github.com/Neiou8/PeachCine",
                        "https://github.com/Neiou8/PeachCine/issues",
                        "https://github.com/Neiou8/PeachCine/releases",
                    )
                    val releaseTagPrefix = "https://github.com/Neiou8/PeachCine/releases/tag/"
                    val releaseTagPattern = Regex("^[A-Za-z0-9._-]+$")
                    val isAllowedReleaseTag = raw.startsWith(releaseTagPrefix) && run {
                        val tag = raw.removePrefix(releaseTagPrefix)
                        tag.isNotEmpty() && tag != "." && tag != ".." && releaseTagPattern.matches(tag)
                    }
                    if (raw !in allowedExternalUrls && !isAllowedReleaseTag) {
                        result.success(false)
                    } else {
                        val opened = runCatching {
                            startActivity(
                                Intent(Intent.ACTION_VIEW, Uri.parse(raw)).apply {
                                    addCategory(Intent.CATEGORY_BROWSABLE)
                                }
                            )
                            true
                        }.getOrDefault(false)
                        result.success(opened)
                    }
                }
                "getAppVersion" -> {
                    val info = runCatching {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                    }.getOrNull()
                    if (info == null) {
                        result.success(null)
                    } else {
                        val build = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            info.longVersionCode.toString()
                        } else {
                            @Suppress("DEPRECATION")
                            info.versionCode.toString()
                        }
                        result.success(mapOf(
                            "version" to (info.versionName ?: ""),
                            "build" to build
                        ))
                    }
                }
                "installApk" -> {
                    val rawPath = (call.arguments as? String)?.trim().orEmpty()
                    val outcome = runCatching {
                        val updatesDir = File(cacheDir, "updates").canonicalFile
                        val file = File(rawPath).canonicalFile
                        val updatesPrefix = updatesDir.path + File.separator
                        if (!file.path.startsWith(updatesPrefix) || !file.isFile || !file.name.endsWith(".apk", ignoreCase = true)) {
                            return@runCatching "invalid_path"
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                            val openedSettings = runCatching {
                                startActivity(
                                    Intent(
                                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName")
                                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                                true
                            }.getOrDefault(false)
                            return@runCatching if (openedSettings) "permission_required" else "permission_settings_failed"
                        }
                        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                        val baseIntent = Intent(Intent.ACTION_VIEW)
                            .setDataAndType(uri, "application/vnd.android.package-archive")
                        val resolved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.queryIntentActivities(
                                baseIntent,
                                PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong())
                            )
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.queryIntentActivities(baseIntent, PackageManager.MATCH_DEFAULT_ONLY)
                        }
                        val systemInstallers = resolved.mapNotNull { it.activityInfo }.filter { info ->
                            val flags = info.applicationInfo?.flags ?: 0
                            (flags and ApplicationInfo.FLAG_SYSTEM) != 0 ||
                                (flags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0
                        }
                        val target = systemInstallers.firstOrNull {
                            it.packageName.contains("packageinstaller", ignoreCase = true)
                        } ?: systemInstallers.firstOrNull()
                        if (target == null) {
                            return@runCatching "no_installer"
                        }
                        grantUriPermission(target.packageName, uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        baseIntent
                            .setComponent(ComponentName(target.packageName, target.name))
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(baseIntent)
                        "started"
                    }.getOrElse { "failed" }
                    result.success(outcome)
                }
                else -> result.notImplemented()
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
            "mediaGeneration" to mediaGeneration,
            "position" to active.currentPosition,
            "responseMs" to PlaybackService.current?.startup?.firstResponse?.get()?.takeIf { it >= 0 },
            "firstFrameMs" to PlaybackService.current?.startup?.firstFrame,
            "aheadMs" to active.totalBufferedDuration,
            "seekRequest" to seekRequest,
            "duration" to active.duration.takeUnless { it == C.TIME_UNSET },
            "playing" to active.isPlaying,
            "playWhenReady" to active.playWhenReady,
            "buffering" to (active.playbackState == Player.STATE_BUFFERING),
            "seeking" to seekInFlight,
            "seekLoading" to (seekInFlight && seekIndicatorShown),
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
        val previewOnly = call.argument<Boolean>("previewOnly") == true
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
                    val active = requireNotNull(PlaybackService.current)
                        .configure(origin, token, decoder, previewOnly)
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
            if (call.method == "getDecodeCapabilities") {
                result.success(detectDecodeCapabilities())
                return
            }
            val active = player
            when (call.method) {
                "setMedia" -> {
                    requireNotNull(active)
                    resetSeekingState()
                    mediaGeneration++
                    loadedSubtitles.clear()
                    PlaybackService.current?.allowedSubtitleUris = emptySet()
                    PlaybackService.current?.setPrivacyNotification(privacyNotification)
                    val rawTitle = call.argument<String>("title")
                    currentRawTitle = rawTitle
                    val builder = MediaItem.Builder().setUri(requireNotNull(call.argument<String>("url")))
                        .setMediaMetadata(buildMediaMetadata(rawTitle))
                    if (call.argument<Boolean>("hls") == true) builder.setMimeType(MimeTypes.APPLICATION_M3U8)
                    baseItem = builder.build()
                    val initialSubtitle = registerSubtitle(call.argument<Map<String, String>>("subtitle"))
                    subtitlesEnabled = call.argument<Boolean>("subtitlesOff") != true
                    activeSubtitleId = initialSubtitle?.id
                    active.trackSelectionParameters = active.trackSelectionParameters.buildUpon()
                        .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
                        .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                        .build()
                    selectTextTracks(active, subtitlesEnabled, activeSubtitleId)
                    lastError = null
                    val item = if (loadedSubtitles.isEmpty()) requireNotNull(baseItem)
                        else builder.setSubtitleConfigurations(loadedSubtitles.values.toList()).build()
                    PlaybackService.current?.startup?.started = android.os.SystemClock.elapsedRealtime()
                    val autoPlay = call.argument<Boolean>("autoPlay") != false
                    active.setMediaItem(item, call.argument<Number>("startPositionMs")?.toLong() ?: 0L)
                    active.playWhenReady = autoPlay
                    active.prepare()
                    result.success(mediaGeneration)
                    return
                }
                "play" -> active?.play()
                "pause" -> active?.pause()
                "seekTo" -> {
                    val target = requireNotNull(call.argument<Number>("position")).toLong()
                    requireNotNull(active)
                    resetSeekingState()
                    seekRequest = requireNotNull(call.argument<Number>("request")).toInt()
                    val shouldTrackSeek = active.playbackState != Player.STATE_IDLE
                    if (shouldTrackSeek) {
                        seekInFlight = true
                        val token = seekToken
                        try {
                            active.seekTo(target)
                        } catch (error: Exception) {
                            resetSeekingState()
                            publish()
                            throw error
                        }
                        handler.postDelayed(seekIndicatorRunnable, 150)
                        val looper = active.playbackLooper
                        if (looper.thread.isAlive) {
                            val looperHandler = Handler(looper)
                            val posted = looperHandler.post {
                                val postedSecond = looperHandler.post {
                                    handler.post {
                                        if (seekToken == token && player === active) {
                                            seekAcked = true
                                            maybeClearSeeking(active)
                                            publish()
                                        }
                                    }
                                }
                                if (!postedSecond) {
                                    handler.post {
                                        if (seekToken == token) {
                                            resetSeekingState()
                                            publish()
                                        }
                                    }
                                }
                            }
                            if (!posted) resetSeekingState()
                        } else {
                            resetSeekingState()
                        }
                    } else {
                        active.seekTo(target)
                    }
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
                    val forceReload = call.argument<Boolean>("forceReload") == true
                    val alreadyLoaded = loadedSubtitles.containsKey(id)
                    subtitlesEnabled = true
                    activeSubtitleId = id
                    if (!alreadyLoaded || forceReload) {
                        val item = requireNotNull(baseItem)
                        val position = active.currentPosition.coerceAtLeast(0L)
                        val playing = active.playWhenReady
                        requireNotNull(registerSubtitle(call.arguments as? Map<*, *>, overwrite = forceReload))
                        resetSeekingState()
                        lastError = null
                        active.setMediaItem(
                            item.buildUpon().setSubtitleConfigurations(loadedSubtitles.values.toList()).build(),
                            position
                        )
                        active.prepare()
                        active.playWhenReady = playing
                    }
                    selectTextTracks(active, true, id)
                    result.success(!alreadyLoaded || forceReload)
                    return
                }
                "getAudioTracks" -> {
                    val tracks = active?.currentTracks ?: Tracks.EMPTY
                    val hasOverride = active?.trackSelectionParameters?.overrides?.values
                        ?.any { it.type == C.TRACK_TYPE_AUDIO } == true
                    val list = ArrayList<Map<String, Any?>>()
                    for ((groupIndex, group) in tracks.groups.withIndex()) {
                        if (group.type != C.TRACK_TYPE_AUDIO) continue
                        for (trackIndex in 0 until group.length) {
                            val format = group.getTrackFormat(trackIndex)
                            list.add(mapOf(
                                "mediaGeneration" to mediaGeneration,
                                "groupIndex" to groupIndex,
                                "trackIndex" to trackIndex,
                                "id" to format.id,
                                "language" to format.language,
                                "label" to format.label,
                                "channels" to format.channelCount.takeIf { it != Format.NO_VALUE && it > 0 },
                                "bitrate" to format.bitrate.takeIf { it != Format.NO_VALUE && it > 0 },
                                "sampleRate" to format.sampleRate.takeIf { it != Format.NO_VALUE && it > 0 },
                                "codec" to (format.codecs ?: format.sampleMimeType),
                                "selected" to group.isTrackSelected(trackIndex),
                                "supported" to group.isTrackSupported(trackIndex),
                                "override" to hasOverride
                            ))
                        }
                    }
                    result.success(list)
                    return
                }
                "setAudioTrack" -> {
                    requireNotNull(active)
                    val args = call.arguments
                    val clearOverride = args == null ||
                        (args is Number && args.toInt() < 0) ||
                        (args is Map<*, *> && args["auto"] == true)
                    if (clearOverride) {
                        active.trackSelectionParameters = active.trackSelectionParameters.buildUpon()
                            .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
                            .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                            .build()
                        result.success(true)
                        return
                    }
                    if (args !is Map<*, *>) {
                        result.success(false)
                        return
                    }
                    val expectedGeneration = (args["mediaGeneration"] as? Number)?.toInt()
                    if (expectedGeneration != null && expectedGeneration != mediaGeneration) {
                        result.success(false)
                        return
                    }
                    val groupIndex = (args["groupIndex"] as? Number)?.toInt()
                    val trackIndex = (args["trackIndex"] as? Number)?.toInt()
                    val groups = active.currentTracks.groups
                    if (groupIndex == null || trackIndex == null || groupIndex !in groups.indices) {
                        result.success(false)
                        return
                    }
                    val group = groups[groupIndex]
                    if (group.type != C.TRACK_TYPE_AUDIO ||
                        trackIndex !in 0 until group.length ||
                        !group.isTrackSupported(trackIndex)
                    ) {
                        result.success(false)
                        return
                    }
                    val format = group.getTrackFormat(trackIndex)
                    val expectedChannels = (args["channels"] as? Number)?.toInt()
                    val actualChannels = format.channelCount.takeIf { it != Format.NO_VALUE && it > 0 }
                    val matchesSnapshot =
                        (!args.containsKey("id") || (args["id"] as? String).orEmpty() == format.id.orEmpty()) &&
                        (!args.containsKey("label") || (args["label"] as? String).orEmpty() == format.label.orEmpty()) &&
                        (!args.containsKey("language") || (args["language"] as? String).orEmpty() == format.language.orEmpty()) &&
                        (!args.containsKey("channels") || expectedChannels == actualChannels)
                    if (!matchesSnapshot) {
                        result.success(false)
                        return
                    }
                    active.trackSelectionParameters = active.trackSelectionParameters.buildUpon()
                        .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
                        .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                        .addOverride(TrackSelectionOverride(group.mediaTrackGroup, listOf(trackIndex)))
                        .build()
                    result.success(true)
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

    private fun detectDecodeCapabilities(): String {
        val caps = LinkedHashSet<String>()
        val decoders = MediaCodecSelector.DEFAULT.getDecoderInfos(MimeTypes.VIDEO_H265, false, false)
        for (info in decoders) {
            if (!info.hardwareAccelerated) continue
            caps.add("hevc")
            caps.add("hev1")
            for (profile in info.profileLevels) {
                if (profile.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 ||
                    profile.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10) {
                    caps.add("hevc10")
                }
            }
        }
        return caps.joinToString(",")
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

    private fun registerSubtitle(args: Map<*, *>?, overwrite: Boolean = false): MediaItem.SubtitleConfiguration? {
        val id = args?.get("id") as? String
        val content = args?.get("text") as? String
        if (id == null || content == null) return null
        if (!overwrite) {
            loadedSubtitles[id]?.let { return it }
        }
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
        currentRawTitle = null
        mediaGeneration++
        loadedSubtitles.clear()
        activeSubtitleId = null
        subtitlesEnabled = true
        handler.removeCallbacks(pendingPipExitPause)
        resetSeekingState()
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
        handler.removeCallbacks(pendingPipExitPause)
        if (inPip) restoreBoostSpeed()
        if (!inPip && !background &&
            (activityStopped || !lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED))) {
            handler.postDelayed(pendingPipExitPause, 100)
        }
        publish()
    }

    override fun onStop() {
        activityStopped = true
        handler.removeCallbacks(pendingPipExitPause)
        restoreBoostSpeed()
        if (!background && !isInPictureInPictureMode) player?.pause()
        super.onStop()
    }

    override fun onDestroy() {
        handler.removeCallbacks(tick)
        handler.removeCallbacks(pendingPipExitPause)
        release()
        super.onDestroy()
    }
}
