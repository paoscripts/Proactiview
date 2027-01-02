package pl.proactivelive.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.os.Build
import android.os.SystemClock
import androidx.annotation.RequiresApi
import androidx.core.content.edit
import com.meta.wearable.dat.camera.addCamera
import com.meta.wearable.dat.camera.types.StreamConfiguration
import com.meta.wearable.dat.camera.types.StreamState
import com.meta.wearable.dat.camera.types.VideoFrame
import com.meta.wearable.dat.camera.types.VideoQuality
import com.meta.wearable.dat.core.Wearables
import com.meta.wearable.dat.core.selectors.AutoDeviceSelector
import com.meta.wearable.dat.core.session.DeviceSessionState
import com.meta.wearable.dat.core.types.Permission
import com.meta.wearable.dat.core.types.PermissionStatus
import com.meta.wearable.dat.core.types.RegistrationState
import java.io.ByteArrayOutputStream
import java.util.function.Consumer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull

@RequiresApi(29)
internal object RayBan {
    private const val ENABLED = "rayban.enabled"
    private var initialized = false

    @JvmStatic
    fun available() = BuildConfig.META_ENABLED

    @JvmStatic
    fun enabled(context: Context): Boolean {
        if (!available() || !context.getSharedPreferences(ENABLED, Context.MODE_PRIVATE)
                .getBoolean(ENABLED, false)) return false
        return initialize(context)
    }

    private fun initialize(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= 31 &&
            context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
        ) return false
        if (!initialized) {
            initialized = runCatching { Wearables.initialize(context.applicationContext).isSuccess }.getOrDefault(false)
        }
        return initialized
    }

    @JvmStatic
    fun registered() = initialized && Wearables.registrationState.value == RegistrationState.REGISTERED

    @JvmStatic
    fun handleReturn(activity: Activity, intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW || intent.data?.scheme != activity.packageName + ".meta") return
        if (enabled(activity)) runCatching { Wearables.handleIntent(intent) { } }
    }

    @JvmStatic
    fun status(context: Context): Int = when {
        !enabled(context) || !registered() -> R.string.rayban_disconnected
        Wearables.devices.value.isEmpty() -> R.string.rayban_waiting
        else -> R.string.rayban_ready
    }

    // Odczyt stanu nie otwiera okna zgody Meta. Zamknięcie ekranu anuluje odczyt.
    @JvmStatic
    fun checkCamera(result: Consumer<Boolean?>): Runnable {
        val job = CoroutineScope(Dispatchers.Main).launch {
            val status = try {
                withTimeoutOrNull(5000) {
                    Wearables.checkPermissionStatus(Permission.CAMERA).getOrNull() ?: run {
                        delay(1000)
                        Wearables.checkPermissionStatus(Permission.CAMERA).getOrNull()
                    }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
            if (isActive) result.accept(status?.let { it == PermissionStatus.Granted })
        }
        return Runnable { job.cancel() }
    }

    @JvmStatic
    fun connect(activity: Activity, connect: Boolean): Boolean {
        if (!initialize(activity)) return false
        return runCatching {
            if (connect && !registered()) Wearables.startRegistration(activity)
            if (!connect && registered()) Wearables.startUnregistration(activity)
            activity.getSharedPreferences(ENABLED, Context.MODE_PRIVATE).edit {
                putBoolean(ENABLED, connect)
            }
        }.isSuccess
    }

    @JvmStatic
    fun requestCamera(activity: Activity, requestCode: Int): Boolean {
        if (!registered()) return false
        return runCatching {
            val contract = Wearables.RequestPermissionContract()
            activity.startActivityForResult(contract.createIntent(activity, Permission.CAMERA), requestCode)
        }.isSuccess
    }

    @JvmStatic
    fun granted(code: Int, data: Intent?): Boolean? =
        Wearables.RequestPermissionContract().parseResult(code, data).getOrNull()?.let { it == PermissionStatus.Granted }
}

@RequiresApi(29)
internal class GlassesFeed(
    private val frame: Consumer<ByteArray>,
    private val lost: Runnable
) {
    private val scope = CoroutineScope(Dispatchers.Main.immediate)
    private var latest: ByteArray? = null
    private var lastAt = 0L

    fun photoFrame(): ByteArray? =
        latest?.takeIf { SystemClock.elapsedRealtime() - lastAt <= 3000 }

    fun close() {
        scope.cancel()
        latest = null
    }

    fun start() {
        scope.launch {
            val delays = longArrayOf(4000, 12000, 30000, 60000)
            var attempts = 0
            var recovering = false
            while (isActive) {
                var delivered = false
                try {
                    val selector = AutoDeviceSelector()
                    withTimeout(18000) {
                        Wearables.registrationState.first { it == RegistrationState.REGISTERED }
                        selector.activeDeviceFlow().first { it != null }
                    }
                    delay(1000)
                    if (Wearables.checkPermissionStatus(Permission.CAMERA).getOrNull() != PermissionStatus.Granted) {
                        lost.run()
                        return@launch
                    }
                    var firstFrame = 0L
                    stream(selector) { jpeg ->
                        delivered = true
                        if (firstFrame == 0L) firstFrame = SystemClock.elapsedRealtime()
                        if (SystemClock.elapsedRealtime() - firstFrame >= 30000) attempts = 0
                        latest = jpeg
                        lastAt = SystemClock.elapsedRealtime()
                        frame.accept(jpeg)
                    }
                } catch (cancelled: CancellationException) {
                    if (!isActive) throw cancelled
                } catch (_: Exception) {
                    // A broken session must never keep a stale frame available for photos.
                }
                latest = null
                if (delivered && !recovering) {
                    recovering = true
                    delay(1800)
                    continue
                }
                lost.run()
                recovering = false
                if (attempts == delays.size) break
                delay(delays[attempts++])
            }
        }
    }

    private suspend fun stream(selector: AutoDeviceSelector, deliver: (ByteArray) -> Unit) {
        val session = Wearables.createSession(selector).getOrThrow()
        try {
            session.start()
            withTimeout(12000) {
                session.state.first { it == DeviceSessionState.STARTED || it == DeviceSessionState.STOPPED }
            }
            check(session.state.value == DeviceSessionState.STARTED)
            val camera = session.addCamera(
                StreamConfiguration(videoQuality = VideoQuality.LOW, frameRate = 2, compressVideo = false)
            ).getOrThrow()
            try {
                val stream = camera.stream
                coroutineScope {
                    val frames = Channel<VideoFrame>(Channel.CONFLATED)
                    val receiver = launch(start = CoroutineStart.UNDISPATCHED) {
                        stream.videoStream.collect { frames.trySend(it) }
                    }
                    val watchdog = launch {
                        stream.state.first { it == StreamState.CLOSED || it == StreamState.STOPPING }
                        frames.close()
                    }
                    try {
                        withTimeout(15000) { stream.start().getOrThrow() }
                        var streak = 0
                        var previous = 0L
                        while (isActive) {
                            val input = withTimeout(if (streak >= 3) 8000L else 15000L) {
                                frames.receive()
                            }
                            val jpeg = withContext(Dispatchers.Default) { encode(input) }
                            val now = SystemClock.elapsedRealtime()
                            if (now - previous > 2000) streak = 0
                            previous = now
                            if (++streak >= 3) deliver(jpeg)
                        }
                    } finally {
                        receiver.cancel()
                        watchdog.cancel()
                        frames.cancel()
                    }
                }
            } finally {
                camera.stop()
            }
        } finally {
            session.stop()
        }
    }

    private fun encode(frame: VideoFrame): ByteArray {
        val width = frame.width
        val height = frame.height
        val pixels = width * height
        val buffer = frame.buffer.duplicate()
        require(!frame.isCompressed && width > 0 && height > 0 && width % 2 == 0 && height % 2 == 0)
        require(buffer.remaining() == pixels * 3 / 2)
        val nv21 = ByteArray(pixels * 3 / 2)
        buffer.get(nv21, 0, pixels)
        val u = buffer.position()
        val v = u + pixels / 4
        for (i in 0 until pixels / 4) {
            nv21[pixels + i * 2] = buffer.get(v + i)
            nv21[pixels + i * 2 + 1] = buffer.get(u + i)
        }
        val output = ByteArrayOutputStream()
        val image = YuvImage(nv21, ImageFormat.NV21, width, height, null)
        check(image.compressToJpeg(Rect(0, 0, width, height), 80, output))
        return output.toByteArray()
    }
}
