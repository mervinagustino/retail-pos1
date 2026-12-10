package com.retailpos.retail_pos_app

import android.app.Presentation
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Typeface
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.Looper
import android.os.Bundle
import android.util.Base64
import android.view.Display
import android.view.Gravity
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.ScrollView
import android.widget.TextView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.Locale
import java.util.UUID

class MainActivity : FlutterActivity() {
    private val channelName = "retail_pos/native_customer_display"
    private val receiverChannel = "retail_pos/customer_display_receiver"
    private val receiverEvents = "retail_pos/customer_display_receiver/events"
    private val builtInPrinterChannel = "retail_pos/built_in_printer"
    private var customerPresentation: CustomerPresentation? = null
    private var eventSink: EventChannel.EventSink? = null
    private var serverSocket: BluetoothServerSocket? = null
    private var clientSocket: BluetoothSocket? = null
    private var receiverThread: Thread? = null
    private val sppUuid = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result -> handleDisplayCall(call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, receiverChannel)
            .setMethodCallHandler { call, result -> handleReceiverCall(call, result) }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, receiverEvents)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { eventSink = events }
                override fun onCancel(arguments: Any?) { eventSink = null }
            })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, builtInPrinterChannel)
            .setMethodCallHandler { call, result -> handleBuiltInPrinterCall(call, result) }
    }

    private fun handleBuiltInPrinterCall(call: MethodCall, result: MethodChannel.Result) {
        // SUNMI AIDL and Soonpos services are vendor/model-specific. The
        // project does not ship a verified SDK/service binding yet, so never
        // report a print as successful. Flutter will use Bluetooth ESC/POS.
        when (call.method) {
            "printEscPos" -> result.success(false)
            "getStatus" -> result.success(mapOf(
                "supported" to false,
                "reason" to "No verified SUNMI/Soonpos service binding is installed for this device."
            ))
            else -> result.notImplemented()
        }
    }

    private fun handleReceiverCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startServer" -> { startBluetoothServer(); result.success(true) }
            "stopServer" -> { stopBluetoothServer(); result.success(true) }
            else -> result.notImplemented()
        }
    }

    private fun startBluetoothServer() {
        stopBluetoothServer()
        val adapter = BluetoothAdapter.getDefaultAdapter() ?: return
        receiverThread = Thread {
            try {
                serverSocket = adapter.listenUsingRfcommWithServiceRecord("Retail POS Customer Display", sppUuid)
                clientSocket = serverSocket?.accept()
                serverSocket?.close()
                val socket = clientSocket ?: return@Thread
                BufferedReader(InputStreamReader(socket.inputStream)).use { reader ->
                    while (!Thread.currentThread().isInterrupted) {
                        val line = reader.readLine() ?: break
                        if (line.isNotBlank()) {
                            try {
                                val payload = org.json.JSONObject(line).toMap()
                                runOnUiThread { eventSink?.success(payload) }
                            } catch (_: Exception) { }
                        }
                    }
                }
            } catch (_: Exception) { }
        }.also { it.start() }
    }

    private fun stopBluetoothServer() {
        receiverThread?.interrupt()
        receiverThread = null
        try { clientSocket?.close() } catch (_: Exception) { }
        try { serverSocket?.close() } catch (_: Exception) { }
        clientSocket = null
        serverSocket = null
    }

    private fun handleDisplayCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getDisplays" -> result.success(availablePresentationDisplays().map { display ->
                mapOf("id" to display.displayId, "name" to (display.name ?: "External display"))
            })
            "show" -> {
                val displayId = call.argument<Number>("displayId")?.toInt()
                if (displayId == null) { result.error("INVALID_DISPLAY", "A displayId is required.", null); return }
                val display = availablePresentationDisplays().firstOrNull { it.displayId == displayId }
                if (display == null) { result.error("DISPLAY_NOT_FOUND", "The selected external display is no longer available.", null); return }
                try {
                    hidePresentation()
                    customerPresentation = CustomerPresentation(this, display).also { it.show() }
                    result.success(true)
                } catch (error: Exception) { result.error("DISPLAY_SHOW_FAILED", error.message, null) }
            }
            "update" -> {
                val payload = call.argument<Map<String, Any?>>("payload")
                if (payload == null) { result.error("INVALID_PAYLOAD", "A display payload is required.", null); return }
                customerPresentation?.update(payload)
                result.success(customerPresentation != null)
            }
            "hide" -> { hidePresentation(); result.success(true) }
            else -> result.notImplemented()
        }
    }

    private fun availablePresentationDisplays(): List<Display> {
        val manager = getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        return manager.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION).toList()
            .ifEmpty { manager.displays.filter { it.displayId != Display.DEFAULT_DISPLAY } }
    }
    private fun hidePresentation() { customerPresentation?.dismiss(); customerPresentation = null }
    override fun onDestroy() { stopBluetoothServer(); hidePresentation(); super.onDestroy() }

    private class CustomerPresentation(context: Context, display: Display) : Presentation(context, display) {
        private lateinit var itemsContainer: LinearLayout
        private lateinit var totalView: TextView
        private lateinit var statusView: TextView
        private lateinit var adView: TextView
        private lateinit var adContainer: FrameLayout
        private lateinit var adImageView: ImageView
        private val adHandler = Handler(Looper.getMainLooper())
        private var adSlides: List<String> = emptyList()
        private var adIndex = 0
        private val rotateAd = object : Runnable {
            override fun run() {
                if (adSlides.size > 1) {
                    adIndex = (adIndex + 1) % adSlides.size
                    showAdSlide()
                    adHandler.postDelayed(this, 5000)
                }
            }
        }

        override fun onCreate(savedInstanceState: Bundle?) {
            super.onCreate(savedInstanceState)
            window?.setFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN, WindowManager.LayoutParams.FLAG_FULLSCREEN)
            buildLayout()
        }
        private fun buildLayout() {
            val root = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL; setBackgroundColor(Color.WHITE) }
            adView = textView("Thank you for shopping with us", 28f, Color.WHITE, Typeface.BOLD).apply {
                gravity = Gravity.CENTER; setBackgroundColor(Color.rgb(15, 118, 110)); setPadding(24, 24, 24, 24)
            }
            adContainer = FrameLayout(context)
            adImageView = ImageView(context).apply {
                scaleType = ImageView.ScaleType.FIT_CENTER
                visibility = ImageView.GONE
            }
            adContainer.addView(adImageView, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
            adContainer.addView(adView, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
            root.addView(adContainer, LinearLayout.LayoutParams(0, -1, 1f))
            val transaction = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; setPadding(28, 20, 28, 16) }
            transaction.addView(textView("Your transaction", 24f, Color.rgb(31, 41, 55), Typeface.BOLD), LinearLayout.LayoutParams(-1, -2))
            val scrollView = ScrollView(context)
            itemsContainer = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; setPadding(0, 8, 0, 8) }
            scrollView.addView(itemsContainer)
            transaction.addView(scrollView, LinearLayout.LayoutParams(-1, 0, 1f))
            totalView = textView("TOTAL ₱0.00", 30f, Color.rgb(17, 24, 39), Typeface.BOLD).apply { gravity = Gravity.RIGHT; setPadding(0, 10, 0, 10) }
            transaction.addView(totalView, LinearLayout.LayoutParams(-1, -2))
            statusView = textView("Ready for your next purchase", 18f, Color.DKGRAY, Typeface.NORMAL).apply { gravity = Gravity.CENTER; setPadding(0, 8, 0, 8) }
            transaction.addView(statusView, LinearLayout.LayoutParams(-1, -2))
            root.addView(transaction, LinearLayout.LayoutParams(0, -1, 1f))
            setContentView(root)
        }
        fun update(payload: Map<String, Any?>) {
            if (!::itemsContainer.isInitialized) return
            adView.text = payload["ad"]?.toString()?.takeIf { it.isNotBlank() } ?: "Thank you for shopping with us"
            adSlides = (payload["adImagesData"] as? List<*>)
                ?.mapNotNull { value -> value?.toString()?.takeIf { it.isNotBlank() } }
                ?.take(12)
                ?: emptyList()
            if (adSlides.isEmpty()) {
                payload["adImageData"]?.toString()?.takeIf { it.isNotBlank() }?.let { adSlides = listOf(it) }
            }
            adIndex = 0
            adHandler.removeCallbacks(rotateAd)
            showAdSlide()
            if (adSlides.size > 1) adHandler.postDelayed(rotateAd, 5000)
            val items = payload["items"] as? List<*> ?: emptyList<Any>()
            totalView.text = String.format(Locale.US, "TOTAL ₱%,.2f", number(payload["total"]))
            statusView.text = payload["paymentStatus"]?.toString() ?: if (items.isEmpty()) "Ready for your next purchase" else "Review your items"
            itemsContainer.removeAllViews()
            if (items.isEmpty()) { itemsContainer.addView(textView("Welcome. Your items will appear here.", 20f, Color.GRAY, Typeface.NORMAL)); return }
            items.forEach { raw ->
                val item = raw as? Map<*, *> ?: return@forEach
                val row = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, 8, 0, 8) }
                row.addView(textView("${item["name"] ?: "Item"}\n${item["quantity"] ?: "1"} ×", 20f, Color.DKGRAY, Typeface.NORMAL), LinearLayout.LayoutParams(0, -2, 1f))
                row.addView(textView(String.format(Locale.US, "₱%,.2f", number(item["total"])), 20f, Color.DKGRAY, Typeface.BOLD).apply { gravity = Gravity.RIGHT }, LinearLayout.LayoutParams(-2, -2))
                itemsContainer.addView(row)
            }
        }
        private fun showAdSlide() {
            if (!::adImageView.isInitialized || !::adView.isInitialized) return
            val encoded = adSlides.getOrNull(adIndex)
            if (encoded.isNullOrBlank()) {
                adImageView.visibility = ImageView.GONE
                adView.visibility = TextView.VISIBLE
                return
            }
            try {
                val bytes = Base64.decode(encoded, Base64.DEFAULT)
                val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                if (bitmap == null) throw IllegalArgumentException("Invalid image")
                adImageView.setImageBitmap(bitmap)
                adImageView.visibility = ImageView.VISIBLE
                adView.visibility = TextView.GONE
            } catch (_: Exception) {
                adImageView.visibility = ImageView.GONE
                adView.visibility = TextView.VISIBLE
            }
        }
        override fun onStop() {
            adHandler.removeCallbacks(rotateAd)
            super.onStop()
        }
        override fun onStart() {
            super.onStart()
            if (adSlides.size > 1) {
                adHandler.removeCallbacks(rotateAd)
                adHandler.postDelayed(rotateAd, 5000)
            }
        }
        private fun textView(text: String, size: Float, color: Int, style: Int): TextView = TextView(context).apply { this.text = text; textSize = size; setTextColor(color); typeface = Typeface.create(Typeface.DEFAULT, style) }
        private fun number(value: Any?): Double = when (value) { is Number -> value.toDouble(); else -> value?.toString()?.toDoubleOrNull() ?: 0.0 }
    }
}

private fun org.json.JSONObject.toMap(): Map<String, Any?> {
    val map = mutableMapOf<String, Any?>()
    keys().forEach { key ->
        val value = get(key)
        map[key] = when (value) {
            is org.json.JSONObject -> value.toMap()
            is org.json.JSONArray -> (0 until value.length()).map { value.get(it) }
            org.json.JSONObject.NULL -> null
            else -> value
        }
    }
    return map
}
