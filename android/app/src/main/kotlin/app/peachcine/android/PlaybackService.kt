package app.peachcine.android

import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import java.io.IOException
import java.net.Proxy

@OptIn(UnstableApi::class)
class PlaybackService : MediaSessionService() {
    lateinit var player: ExoPlayer
        private set
    private var session: MediaSession? = null
    class Startup {
        @Volatile var started = 0L
        val firstResponse = java.util.concurrent.atomic.AtomicLong(-1)
        var firstFrame: Long? = null
        fun elapsed() = android.os.SystemClock.elapsedRealtime() - started
    }
    var startup = Startup()
        private set
    private val transport = OkHttpClient.Builder().proxy(Proxy.NO_PROXY)
        .followRedirects(false).followSslRedirects(false).build()
    @Volatile var allowedSubtitleUris: Set<Uri> = emptySet()

    override fun onCreate() {
        super.onCreate()
        current = this
        player = ExoPlayer.Builder(this).build()
        val openApp = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        session = MediaSession.Builder(this, player).setSessionActivity(openApp).build()
    }

    fun configure(
        origin: HttpUrl,
        token: String,
        decoder: String,
        previewOnly: Boolean = false
    ): ExoPlayer {
        require(origin.scheme == "http" || origin.scheme == "https") {
            "Unsupported media origin scheme"
        }
        val timing = Startup()
        startup = timing
        val client = transport.newBuilder()
            .addInterceptor { chain ->
                val request = chain.request()
                val url = request.url
                val path = url.encodedPath
                val rawLower = path.lowercase()
                val hasUnsafePath = rawLower.contains("%2e") ||
                    rawLower.contains("%2f") ||
                    rawLower.contains("%5c") ||
                    url.pathSegments.any { seg ->
                        seg == "." || seg == ".." || seg.contains('\\') ||
                            seg.any { ch -> ch.code < 0x20 || ch.code == 0x7F }
                    }
                val pathAllowed = if (previewOnly) {
                    url.pathSegments.size >= 2 &&
                        url.pathSegments[0] == "jav-preview" &&
                        url.pathSegments[1].isNotEmpty()
                } else {
                    path == "/stream" ||
                        path == "/follow-stream" ||
                        path.startsWith("/stream/hls/")
                }
                if (url.scheme != origin.scheme || url.host != origin.host || url.port != origin.port ||
                    url.username.isNotEmpty() || url.password.isNotEmpty() ||
                    hasUnsafePath || !pathAllowed) {
                    throw IOException("Media origin rejected")
                }
                val response = chain.proceed(request.newBuilder().header("X-Token", token).build())
                timing.firstResponse.compareAndSet(-1, timing.elapsed())
                response
            }.build()
        allowedSubtitleUris = emptySet()
        val http = OkHttpDataSource.Factory(client)
        val guarded = ResolvingDataSource.Factory(DefaultDataSource.Factory(this, http)) { spec ->
            if (spec.uri.scheme != origin.scheme && spec.uri !in allowedSubtitleUris) {
                throw IOException("Unsupported media URI")
            }
            spec
        }
        val renderers = DefaultRenderersFactory(this)
            .setEnableDecoderFallback(decoder != "software")
            .setMediaCodecSelector { mime, secure, tunnel ->
                val codecs = MediaCodecSelector.DEFAULT.getDecoderInfos(mime, secure, tunnel)
                if (!mime.startsWith("video/")) codecs else when (decoder) {
                    "software" -> codecs.filter { it.softwareOnly }
                    else -> codecs.sortedByDescending { it.hardwareAccelerated }
                }
            }
        val audioAttributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
            .build()
        val replacement = ExoPlayer.Builder(this, renderers)
            .setLoadControl(androidx.media3.exoplayer.DefaultLoadControl.Builder()
                .setBufferDurationsMs(30000, 60000, 2000, 4000)
                .setBackBuffer(5000, true)
                .build())
            .setMediaSourceFactory(DefaultMediaSourceFactory(guarded))
            .setAudioAttributes(audioAttributes, true)
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_LOCAL)
            .build()
        val previous = player
        player = replacement
        session?.setPlayer(replacement)
        previous.release()
        return replacement
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    override fun onDestroy() {
        if (current === this) current = null
        session?.release()
        player.release()
        super.onDestroy()
    }

    companion object {
        var current: PlaybackService? = null
            private set
    }
}
