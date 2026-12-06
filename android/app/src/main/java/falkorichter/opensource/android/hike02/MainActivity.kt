package falkorichter.opensource.android.hike02

import android.Manifest
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.SystemClock
import android.provider.MediaStore
import android.view.WindowManager
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : ComponentActivity() {

    companion object {
        private const val ACTION_USB_PERMISSION = "falkorichter.opensource.android.hike02.USB_PERMISSION"
        private const val ALBUM = "HIKMICRO"
    }

    private lateinit var usb: UsbManager

    // UI state, read by Compose. Written on the main thread only.
    private var frame by mutableStateOf<ImageBitmap?>(null)
    private var status by mutableStateOf("Set the E02 to USB mode UVC and plug it in (USB-C / OTG).")
    private var recording by mutableStateOf(false)
    private var showInfo by mutableStateOf(false)

    private var camera: UvcCamera? = null
    @Volatile private var lastJpeg: ByteArray? = null
    @Volatile private var recorder: Mp4Recorder? = null
    private var recordingUri: Uri? = null
    /** Device to open once the CAMERA permission is granted. */
    private var pendingDevice: UsbDevice? = null

    private var frameCount = 0
    private var fpsWindowStart = 0L
    private var fps = 0

    private val cameraPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val device = pendingDevice
        pendingDevice = null
        if (granted) {
            if (device != null) open(device) else connect()
        } else {
            status = "Camera permission denied. Android requires it for USB cameras."
        }
    }

    private val usbReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val device = intent.usbDevice() ?: return
            when (intent.action) {
                ACTION_USB_PERMISSION ->
                    if (intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)) open(device)
                    else status = "USB permission denied"
                UsbManager.ACTION_USB_DEVICE_DETACHED ->
                    if (UvcCamera.isE02(device)) closeCamera("Camera unplugged")
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        usb = getSystemService(UsbManager::class.java)

        setContent {
            MaterialTheme(colorScheme = darkColorScheme()) {
                CameraScreen(
                    frame = frame,
                    status = status,
                    recording = recording,
                    onConnect = ::connect,
                    onSnapshot = ::snapshot,
                    onRecord = { if (recorder == null) startRecording() else stopRecording() },
                    onInfo = { showInfo = true },
                )
                if (showInfo) InfoDialog(version = versionName()) { showInfo = false }
            }
        }

        val filter = IntentFilter().apply {
            addAction(ACTION_USB_PERMISSION)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(usbReceiver, filter, RECEIVER_NOT_EXPORTED)
        else registerReceiver(usbReceiver, filter)

        handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    override fun onDestroy() {
        stopRecording()
        closeCamera(null)
        unregisterReceiver(usbReceiver)
        super.onDestroy()
    }

    private fun handleIntent(intent: Intent?) {
        // Launched via USB_DEVICE_ATTACHED: USB permission is already granted.
        if (intent?.action == UsbManager.ACTION_USB_DEVICE_ATTACHED) intent.usbDevice()?.let { open(it) }
        else connect()
    }

    private fun hasCameraPermission() =
        checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun connect() {
        if (camera != null) return
        val device = usb.deviceList.values.firstOrNull { UvcCamera.isE02(it) }
        if (device == null) {
            status = "No E02 found (USB ID 2bdf:017f). Is it in UVC mode?"
            return
        }
        if (usb.hasPermission(device)) {
            open(device)
        } else {
            val pi = PendingIntent.getBroadcast(
                this, 0, Intent(ACTION_USB_PERMISSION).setPackage(packageName),
                PendingIntent.FLAG_MUTABLE,
            )
            usb.requestPermission(device, pi)
        }
    }

    private fun open(device: UsbDevice) {
        if (camera != null || !UvcCamera.isE02(device)) return
        if (!hasCameraPermission()) {
            pendingDevice = device
            status = "Waiting for camera permission…"
            cameraPermission.launch(Manifest.permission.CAMERA)
            return
        }
        status = "Connecting…"
        fpsWindowStart = SystemClock.elapsedRealtime()
        camera = UvcCamera(usb, device, ::onFrame) { error ->
            runOnUiThread {
                camera = null
                stopRecording()
                status = error?.let { "Stopped: $it" } ?: "Disconnected"
            }
        }.also { it.start() }
    }

    private fun closeCamera(message: String?) {
        camera?.stop()
        camera = null
        message?.let { status = it }
    }

    /** Camera thread. */
    private fun onFrame(jpeg: ByteArray) {
        val bitmap = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size) ?: return
        lastJpeg = jpeg
        recorder?.addFrame(bitmap)

        frameCount++
        val now = SystemClock.elapsedRealtime()
        if (now - fpsWindowStart >= 1000) {
            fps = (frameCount * 1000 / (now - fpsWindowStart)).toInt()
            frameCount = 0
            fpsWindowStart = now
        }
        val text = "Live ${bitmap.width}×${bitmap.height}, $fps fps" + if (recorder != null) "  ● REC" else ""
        val image = bitmap.asImageBitmap()
        runOnUiThread {
            frame = image
            status = text
        }
    }

    private fun snapshot() {
        val jpeg = lastJpeg ?: return toast("No frame yet")
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, "E02_${timestamp()}.jpg")
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/$ALBUM")
        }
        val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: return toast("Could not create image")
        contentResolver.openOutputStream(uri)?.use { it.write(jpeg) }
        toast("Saved to Pictures/$ALBUM")
    }

    private fun startRecording() {
        if (camera == null) return toast("Not connected")
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, "E02_${timestamp()}.mp4")
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/$ALBUM")
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
            ?: return toast("Could not create video")
        val fd = contentResolver.openFileDescriptor(uri, "rw") ?: return toast("Could not open video")
        // 2x the camera's 240x320 for player compatibility; the source is still 240x320.
        recorder = Mp4Recorder(fd, 480, 640)
        recordingUri = uri
        recording = true
    }

    private fun stopRecording() {
        val rec = recorder ?: return
        recorder = null
        rec.stop()
        recordingUri?.let { uri ->
            contentResolver.update(uri, ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }, null, null)
            toast("Saved to Movies/$ALBUM")
        }
        recordingUri = null
        recording = false
    }

    private fun versionName(): String = packageManager.getPackageInfo(packageName, 0).versionName ?: "?"

    private fun toast(text: String) = Toast.makeText(this, text, Toast.LENGTH_SHORT).show()

    private fun timestamp() = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())

    private fun Intent.usbDevice(): UsbDevice? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
        else @Suppress("DEPRECATION") getParcelableExtra(UsbManager.EXTRA_DEVICE)
}

@Composable
private fun CameraScreen(
    frame: ImageBitmap?,
    status: String,
    recording: Boolean,
    onConnect: () -> Unit,
    onSnapshot: () -> Unit,
    onRecord: () -> Unit,
    onInfo: () -> Unit,
) {
    Column(
        Modifier
            .fillMaxSize()
            .background(Color(0xFF111111))
            .safeDrawingPadding(),
    ) {
        Box(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .background(Color.Black),
            contentAlignment = Alignment.Center,
        ) {
            if (frame != null) {
                Image(
                    bitmap = frame,
                    contentDescription = "Live thermal image",
                    contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize(),
                )
            }
        }
        Text(
            text = status,
            color = Color(0xFFDDDDDD),
            fontSize = 14.sp,
            modifier = Modifier.fillMaxWidth().padding(8.dp),
        )
        Row(
            Modifier.fillMaxWidth().padding(8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            val buttons = listOf(
                "Connect" to onConnect,
                "Snapshot" to onSnapshot,
                (if (recording) "Stop" else "Record") to onRecord,
                "Info" to onInfo,
            )
            for ((label, action) in buttons) {
                FilledTonalButton(
                    onClick = action,
                    modifier = Modifier.weight(1f),
                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 8.dp),
                ) {
                    Text(label, maxLines = 1)
                }
            }
        }
    }
}

@Composable
private fun InfoDialog(version: String, onDismiss: () -> Unit) {
    val linkStyle = TextLinkStyles(SpanStyle(color = Color(0xFF8AB4F8), textDecoration = TextDecoration.Underline))
    val text = buildAnnotatedString {
        append("Version $version\n\n")
        append("Live view, snapshots and video for the HIKMICRO E02 thermal camera in UVC mode. ")
        append("Unofficial: not affiliated with HIKMICRO.\n\n")
        withLink(LinkAnnotation.Url("https://github.com/falkorichter/hik-e02-open-apps", linkStyle)) {
            append("Source code (GitHub)")
        }
        append("\n")
        withLink(LinkAnnotation.Url("https://ifsmb.de/news/2026/12/06/thermal-camera-on-mac-and-android/", linkStyle)) {
            append("Blog post (English)")
        }
        append(" · ")
        withLink(LinkAnnotation.Url("https://ifsmb.de/news/2026/12/06/waermebildkamera-am-mac-und-android/", linkStyle)) {
            append("Deutsch")
        }
        append("\n")
        withLink(LinkAnnotation.Url("https://github.com/falkorichter/hik-e02-open-apps/blob/main/LICENSE", linkStyle)) {
            append("License: Apache-2.0")
        }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = { TextButton(onClick = onDismiss) { Text("OK") } },
        title = { Text("HIK-Android") },
        text = { Text(text) },
    )
}
