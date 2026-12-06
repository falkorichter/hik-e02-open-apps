package falkorichter.opensource.android.hike02

import android.app.Activity
import android.app.AlertDialog
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.SystemClock
import android.provider.MediaStore
import android.text.Html
import android.text.method.LinkMovementMethod
import android.view.WindowManager
import android.widget.Button
import android.widget.ImageView
import android.widget.TextView
import android.widget.Toast
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : Activity() {

    companion object {
        private const val ACTION_USB_PERMISSION = "falkorichter.opensource.android.hike02.USB_PERMISSION"
        private const val ALBUM = "HIKMICRO"
        private const val REQUEST_CAMERA = 1
    }

    private lateinit var usb: UsbManager
    private lateinit var preview: ImageView
    private lateinit var status: TextView
    private lateinit var recordButton: Button

    private var camera: UvcCamera? = null
    @Volatile private var lastJpeg: ByteArray? = null
    @Volatile private var recorder: Mp4Recorder? = null
    private var recordingUri: Uri? = null
    /** Device to open once the CAMERA permission is granted. */
    private var pendingDevice: UsbDevice? = null

    private var frameCount = 0
    private var fpsWindowStart = 0L
    private var fps = 0

    private val usbReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val device = intent.usbDevice() ?: return
            when (intent.action) {
                ACTION_USB_PERMISSION ->
                    if (intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)) open(device)
                    else setStatus("USB permission denied")
                UsbManager.ACTION_USB_DEVICE_DETACHED ->
                    if (UvcCamera.isE02(device)) closeCamera("Camera unplugged")
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        usb = getSystemService(UsbManager::class.java)
        preview = findViewById(R.id.preview)
        status = findViewById(R.id.status)
        recordButton = findViewById(R.id.record)

        findViewById<Button>(R.id.connect).setOnClickListener { connect() }
        findViewById<Button>(R.id.snapshot).setOnClickListener { snapshot() }
        recordButton.setOnClickListener { if (recorder == null) startRecording() else stopRecording() }
        findViewById<Button>(R.id.info).setOnClickListener { showInfo() }

        val filter = IntentFilter().apply {
            addAction(ACTION_USB_PERMISSION)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(usbReceiver, filter, RECEIVER_NOT_EXPORTED)
        else registerReceiver(usbReceiver, filter)

        setStatus("Set the E02 to USB mode UVC and plug it in (USB-C / OTG).")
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
        checkSelfPermission(android.Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_CAMERA) return
        val device = pendingDevice
        pendingDevice = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            if (device != null) open(device) else connect()
        } else {
            setStatus("Camera permission denied. Android requires it for USB cameras.")
        }
    }

    private fun connect() {
        if (camera != null) return
        val device = usb.deviceList.values.firstOrNull { UvcCamera.isE02(it) }
        if (device == null) {
            setStatus("No E02 found (USB ID 2bdf:017f). Is it in UVC mode?")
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
            setStatus("Waiting for camera permission…")
            requestPermissions(arrayOf(android.Manifest.permission.CAMERA), REQUEST_CAMERA)
            return
        }
        setStatus("Connecting…")
        fpsWindowStart = SystemClock.elapsedRealtime()
        camera = UvcCamera(usb, device, ::onFrame) { error ->
            runOnUiThread {
                camera = null
                stopRecording()
                setStatus(error?.let { "Stopped: $it" } ?: "Disconnected")
            }
        }.also { it.start() }
    }

    private fun closeCamera(message: String?) {
        camera?.stop()
        camera = null
        message?.let { setStatus(it) }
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
        runOnUiThread {
            preview.setImageBitmap(bitmap)
            status.text = text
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
        recordButton.text = "Stop"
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
        recordButton.text = "Record"
    }

    private fun setStatus(text: String) {
        status.text = text
    }

    private fun showInfo() {
        val version = packageManager.getPackageInfo(packageName, 0).versionName
        val html = """
            Version $version<br><br>
            Live view, snapshots and video for the HIKMICRO E02 thermal camera in UVC mode.
            Unofficial: not affiliated with HIKMICRO.<br><br>
            <a href="https://github.com/falkorichter/hik-e02-open-apps">Source code (GitHub)</a><br>
            <a href="https://ifsmb.de/news/2026/12/06/thermal-camera-on-mac-and-android/">Blog post (English)</a> ·
            <a href="https://ifsmb.de/news/2026/12/06/waermebildkamera-am-mac-und-android/">Deutsch</a><br>
            <a href="https://github.com/falkorichter/hik-e02-open-apps/blob/main/LICENSE">License: Apache-2.0</a>
        """.trimIndent()
        val dialog = AlertDialog.Builder(this)
            .setTitle(getString(R.string.app_name))
            .setMessage(Html.fromHtml(html, Html.FROM_HTML_MODE_COMPACT))
            .setPositiveButton(android.R.string.ok, null)
            .show()
        dialog.findViewById<TextView>(android.R.id.message)?.movementMethod = LinkMovementMethod.getInstance()
    }

    private fun toast(text: String) = Toast.makeText(this, text, Toast.LENGTH_SHORT).show()

    private fun timestamp() = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())

    private fun Intent.usbDevice(): UsbDevice? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
        else @Suppress("DEPRECATION") getParcelableExtra(UsbManager.EXTRA_DEVICE)
}
