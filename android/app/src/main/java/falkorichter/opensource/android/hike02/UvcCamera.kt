package falkorichter.opensource.android.hike02

import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.util.Log
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Minimal UVC bulk reader for the HIKMICRO E02 (same protocol as hikstream on macOS):
 * claim the interfaces, PROBE/COMMIT MJPEG, read the bulk endpoint and reassemble
 * JPEG frames from the UVC payload headers. The camera always sends 240x320 JPEGs.
 */
class UvcCamera(
    private val manager: UsbManager,
    private val device: UsbDevice,
    private val onFrame: (ByteArray) -> Unit,
    private val onStopped: (String?) -> Unit,
) {
    companion object {
        const val VENDOR_ID = 0x2bdf
        const val PRODUCT_ID = 0x017f
        private const val TAG = "UvcCamera"
        private const val CLASS_VIDEO = 14
        private const val SUBCLASS_CONTROL = 1
        private const val SUBCLASS_STREAMING = 2
        private const val TIMEOUT_MS = 1000
        private const val MAX_FRAME = 2 shl 20

        fun isE02(d: UsbDevice) = d.vendorId == VENDOR_ID && d.productId == PRODUCT_ID
    }

    @Volatile private var running = false
    private var thread: Thread? = null
    private var connection: UsbDeviceConnection? = null
    private val claimed = mutableListOf<UsbInterface>()

    fun start() {
        if (running) return
        running = true
        thread = Thread({ run() }, "uvc-reader").also { it.start() }
    }

    fun stop() {
        running = false
        thread?.join(2000)
        thread = null
    }

    private fun run() {
        var error: String? = null
        try {
            val conn = manager.openDevice(device) ?: throw IllegalStateException("openDevice failed (no permission?)")
            connection = conn

            val control = findInterface(SUBCLASS_CONTROL)
            val streaming = findInterface(SUBCLASS_STREAMING)
                ?: throw IllegalStateException("no UVC streaming interface")
            val endpoint = (0 until streaming.endpointCount).map { streaming.getEndpoint(it) }
                .firstOrNull { it.type == UsbConstants.USB_ENDPOINT_XFER_BULK && it.direction == UsbConstants.USB_DIR_IN }
                ?: throw IllegalStateException("no bulk IN endpoint")

            // force = true detaches the kernel uvcvideo driver if the phone has one bound.
            listOfNotNull(control, streaming).forEach {
                if (!conn.claimInterface(it, true)) throw IllegalStateException("claimInterface ${it.id} failed")
                claimed += it
            }

            val maxPayload = commitMjpeg(conn, streaming.id)
            Log.i(TAG, "streaming, max payload $maxPayload")
            readLoop(conn, endpoint, maxPayload)
        } catch (e: Exception) {
            Log.e(TAG, "camera error", e)
            error = e.message ?: e.toString()
        } finally {
            connection?.let { conn ->
                claimed.forEach { conn.releaseInterface(it) }
                conn.close()
            }
            claimed.clear()
            connection = null
            running = false
            onStopped(error)
        }
    }

    private fun findInterface(subclass: Int): UsbInterface? =
        (0 until device.interfaceCount).map { device.getInterface(it) }
            .firstOrNull { it.interfaceClass == CLASS_VIDEO && it.interfaceSubclass == subclass && it.alternateSetting == 0 }

    /** UVC PROBE/COMMIT for format 1 (MJPEG). Returns dwMaxPayloadTransferSize. */
    private fun commitMjpeg(conn: UsbDeviceConnection, iface: Int): Int {
        val probe = ByteBuffer.allocate(34).order(ByteOrder.LITTLE_ENDIAN)
        probe.putShort(0, 1)            // bmHint: dwFrameInterval
        probe.put(2, 1)                 // bFormatIndex: MJPEG
        probe.put(3, 5)                 // bFrameIndex: 640x512 (ignored by the camera)
        probe.putInt(4, 333_333)        // 30 fps
        val buf = probe.array()

        check(conn.controlTransfer(0x21, 0x01, 0x0100, iface, buf, 26, TIMEOUT_MS) >= 0) { "SET_CUR PROBE failed" }
        val len = conn.controlTransfer(0xA1, 0x81, 0x0100, iface, buf, 34, TIMEOUT_MS)
        check(len >= 26) { "GET_CUR PROBE failed ($len)" }
        check(conn.controlTransfer(0x21, 0x01, 0x0200, iface, buf, len, TIMEOUT_MS) >= 0) { "SET_CUR COMMIT failed" }

        val maxPayload = ByteBuffer.wrap(buf).order(ByteOrder.LITTLE_ENDIAN).getInt(22)
        return if (maxPayload in 512..(1 shl 20)) maxPayload else 16384
    }

    private fun readLoop(conn: UsbDeviceConnection, ep: UsbEndpoint, maxPayload: Int) {
        val packet = ByteArray(maxPayload)
        val frame = ByteArrayOutputStream(64 * 1024)
        var fid = -1
        var errors = 0

        while (running) {
            val got = conn.bulkTransfer(ep, packet, packet.size, TIMEOUT_MS)
            if (got < 0) {
                // -1 is returned for timeouts and for real errors alike.
                if (++errors > 50) throw IllegalStateException("bulk transfer keeps failing (camera unplugged?)")
                continue
            }
            errors = 0
            if (got < 2) continue
            val headerLength = packet[0].toInt() and 0xFF
            if (headerLength < 2 || headerLength > got) continue
            val info = packet[1].toInt() and 0xFF
            val f = info and 0x01
            val eof = info and 0x02 != 0
            val err = info and 0x40 != 0

            if (fid != -1 && f != fid && frame.size() > 0) {  // frame ID toggled without EOF
                publish(frame)
            }
            fid = f
            frame.write(packet, headerLength, got - headerLength)
            if (frame.size() > MAX_FRAME) frame.reset()

            if (eof) {
                if (!err) publish(frame) else frame.reset()
                fid = -1
            }
        }
    }

    private fun publish(frame: ByteArrayOutputStream) {
        val bytes = frame.toByteArray()
        frame.reset()
        if (bytes.size >= 4 && bytes[0] == 0xFF.toByte() && bytes[1] == 0xD8.toByte()) onFrame(bytes)
    }
}
