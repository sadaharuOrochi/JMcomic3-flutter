package com.jmcomic3.yee

import android.app.Activity
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.DocumentsContract
import android.provider.Settings
import android.util.Log
import android.view.Display
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.io.File
import opensource.jenny.Jni
import com.mr.flutter.plugin.filepicker.FileUtils
import java.util.concurrent.LinkedBlockingQueue
import android.hardware.biometrics.BiometricPrompt
import java.util.concurrent.TimeUnit
import android.os.CancellationSignal
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {

    private var updateInstaller: UpdateInstaller? = null
    private var backgroundUpdateBridge: BackgroundUpdateBridge? = null
    private var comicDownloadBridge: ComicDownloadBridge? = null
    private var downloadNotificationPermission: DownloadNotificationPermission? = null
    private var activityVisible = false
    private var activeAuthentication: AuthenticationRequest? = null
    @Volatile private var engineActive = false
    private var pendingDirectoryResult: MethodChannel.Result? = null
    private val directoryPickerRequestCode = 0x4A4D

    private class AuthenticationRequest {
        val results = LinkedBlockingQueue<Boolean>(1)
        val completed = AtomicBoolean(false)
        val cancellation = CancellationSignal()

        fun complete(value: Boolean) {
            if (completed.compareAndSet(false, true)) results.offer(value)
        }
    }

    private val uiThreadHandler = Handler(Looper.getMainLooper())
    private val pool =
        Executors.newCachedThreadPool { runnable -> Thread(runnable).also { it.isDaemon = true } }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        engineActive = true
        // 初始化
        Jni.init(context.filesDir.absolutePath)
        // channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "methods").setMethodCallHandler(
            this::methods
        )
        //
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "volume_button")
            .setStreamHandler(volumeStreamHandler)
        updateInstaller = UpdateInstaller(this, flutterEngine.dartExecutor.binaryMessenger)
        backgroundUpdateBridge = BackgroundUpdateBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        comicDownloadBridge = ComicDownloadBridge(this) { activityVisible && engineActive }
        downloadNotificationPermission = DownloadNotificationPermission(this, flutterEngine.dartExecutor.binaryMessenger)
        // super
        super.configureFlutterEngine(flutterEngine)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == directoryPickerRequestCode) {
            val pending = pendingDirectoryResult
            pendingDirectoryResult = null
            if (pending != null) {
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (uri != null) {
                    persistDirectoryGrant(uri)
                    pending.success(uri.toString())
                } else {
                    pending.success(null)
                }
            }
            return
        }
        if (updateInstaller?.onActivityResult(requestCode) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun persistDirectoryGrant(uri: Uri) {
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (error: SecurityException) {
            Log.w("JMComic3", "Persistable directory grant was not accepted: ${error.message}")
        }
    }

    private fun androidPickDirectory(initialPath: String?, result: MethodChannel.Result) {
        if (pendingDirectoryResult != null) {
            result.error("directory_picker_busy", "Directory picker is already open", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
            )
            initialTreeUri(initialPath)?.let {
                putExtra(DocumentsContract.EXTRA_INITIAL_URI, it)
            }
        }
        pendingDirectoryResult = result
        try {
            startActivityForResult(intent, directoryPickerRequestCode)
        } catch (error: Exception) {
            pendingDirectoryResult = null
            result.error("directory_picker", error.message, null)
        }
    }

    /**
     * Builds a tree URI for the current cache directory so the SAF picker
     * opens there. Only primary shared storage has a stable document ID.
     */
    private fun initialTreeUri(path: String?): Uri? {
        val trimmed = path?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        val primary = try {
            Environment.getExternalStorageDirectory().canonicalPath
        } catch (_: Exception) {
            Environment.getExternalStorageDirectory().absolutePath
        }
        val relative = when {
            trimmed == primary -> ""
            trimmed.startsWith("$primary/") -> trimmed.removePrefix("$primary/")
            else -> return null
        }
        return try {
            val documentId = if (relative.isEmpty()) "primary:" else "primary:$relative"
            val authority = "com.android.externalstorage.documents"
            val tree = DocumentsContract.buildTreeDocumentUri(authority, documentId)
            DocumentsContract.buildDocumentUriUsingTree(tree, documentId)
        } catch (_: Exception) {
            null
        }
    }

    override fun onStart() {
        super.onStart()
        activityVisible = true
    }

    override fun onStop() {
        activityVisible = false
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        backgroundUpdateBridge?.onIntent(intent)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (downloadNotificationPermission?.onRequestPermissionsResult(requestCode) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        engineActive = false
        cancelDirectoryPicker()
        cancelAuthentication()
        updateInstaller?.dispose()
        updateInstaller = null
        backgroundUpdateBridge?.dispose()
        backgroundUpdateBridge = null
        comicDownloadBridge?.dispose()
        comicDownloadBridge = null
        downloadNotificationPermission?.dispose()
        downloadNotificationPermission = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        engineActive = false
        cancelDirectoryPicker()
        cancelAuthentication()
        // Let already-started native operations finish, then release the
        // activity's workers instead of retaining idle threads after exit.
        pool.shutdown()
        super.onDestroy()
    }

    private fun cancelDirectoryPicker() {
        val pending = pendingDirectoryResult ?: return
        pendingDirectoryResult = null
        try {
            pending.success(null)
        } catch (_: Exception) {
        }
    }

    private fun cancelAuthentication() {
        val request = activeAuthentication ?: return
        activeAuthentication = null
        request.complete(false)
        request.cancellation.cancel()
    }

    private fun methods(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "invoke") {
            val request = call.arguments<String>()
            if (request != null && comicDownloadBridge?.tryInvoke(request, result) == true) return
        }
        // Display/window state belongs to the platform thread. Acknowledge the
        // request only after the window attributes have actually been updated.
        if (call.method == "androidGetModes" || call.method == "androidSetMode") {
            try {
                if (call.method == "androidGetModes") {
                    result.success(modes())
                } else {
                    val modeId = call.argument<Int>("modeId")
                        ?: throw IllegalArgumentException("Missing display mode ID")
                    setMode(modeId)
                    result.success(null)
                }
            } catch (error: Exception) {
                result.error("display_mode", error.message, null)
            }
            return
        }
        if (call.method == "androidPickDirectory") {
            androidPickDirectory(call.arguments<String>(), result)
            return
        }
        if (call.method == "androidPowerStatus") {
            try {
                val power = getSystemService(Context.POWER_SERVICE) as PowerManager
                val ignoring = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    power.isIgnoringBatteryOptimizations(packageName)
                } else {
                    true
                }
                result.success(
                    mapOf(
                        "powerSaveMode" to power.isPowerSaveMode,
                        "ignoringBatteryOptimizations" to ignoring,
                    )
                )
            } catch (error: Exception) {
                result.error("power_status", error.message, null)
            }
            return
        }
        if (call.method == "androidRequestIgnoreBatteryOptimizations") {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    val power = getSystemService(Context.POWER_SERVICE) as PowerManager
                    if (!power.isIgnoringBatteryOptimizations(packageName)) {
                        startActivity(
                            Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                                .setData(Uri.parse("package:$packageName"))
                        )
                    }
                }
                result.success(null)
            } catch (error: Exception) {
                // Some ROMs reject the direct request; open the optimization list.
                try {
                    startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    result.success(null)
                } catch (fallback: Exception) {
                    result.error("battery_optimization", fallback.message, null)
                }
            }
            return
        }
        if (call.method == "androidStartIdleKeepAlive") {
            try {
                val args = call.arguments as? Map<*, *>
                IdleKeepAliveService.start(
                    this,
                    args?.get("title") as? String ?: "",
                    args?.get("content") as? String ?: "",
                )
                result.success(null)
            } catch (error: Exception) {
                result.error("idle_keep_alive", error.message, null)
            }
            return
        }
        if (call.method == "androidStopIdleKeepAlive") {
            try {
                IdleKeepAliveService.stop(this)
                result.success(null)
            } catch (error: Exception) {
                result.error("idle_keep_alive", error.message, null)
            }
            return
        }
        result.withCoroutine {
            when (call.method) {
                "invoke" -> Jni.invoke(call.arguments<String>())
                "saveImageFileToGallery" -> saveImageFileToGallery(call.arguments<String>()!!)
                "androidGetVersion" -> Build.VERSION.SDK_INT
                "device_status" -> deviceStatus()
                "androidStorageRoot" -> storageRoot()
                "androidAppCacheRoot" -> appCacheRoot()
                "androidDefaultExportsDir" -> androidDefaultExportsDir().absolutePath
                "androidDirectoryPath" -> androidDirectoryPath(
                    call.arguments<String>() ?: throw IllegalArgumentException("Missing directory URI"),
                )
                "androidMkdirs" -> androidMkdirs(
                    call.arguments<String>() ?: throw Exception("need arg"),
                )
                "picturesDir" -> picturesDir().absolutePath
                "verifyAuthentication" -> auth(call)
                else -> notImplementedToken
            }
        }
    }

    private val notImplementedToken = Any()

    private fun androidDirectoryPath(value: String): String {
        val uri = Uri.parse(value)
        require(uri.scheme == "content" && DocumentsContract.isTreeUri(uri)) {
            "Expected a content tree URI"
        }
        // Persist the SAF grant so OEM ROMs (vivo/Funtouch, etc.) cannot drop
        // it when the process is recycled. ACTION_OPEN_DOCUMENT_TREE grants
        // persistable access; this call records it in the system.
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (error: SecurityException) {
            Log.w("JMComic3", "Persistable SAF grant was not accepted: ${error.message}")
        }
        val documentId = DocumentsContract.getTreeDocumentId(uri)
        require(documentId.isNotEmpty()) { "Missing directory document ID" }
        val documentUri = DocumentsContract.buildDocumentUriUsingTree(uri, documentId)
        // Keep the picker's existing primary/SD-card/Downloads path rules.
        // The embedded backend works with filesystem paths, not SAF handles.
        val path = FileUtils.getFullPathFromTreeUri(documentUri, this)
        if (path.isNullOrEmpty()) {
            throw java.io.IOException("Unable to resolve the selected directory")
        }
        return path
    }

    private fun deviceStatus(): Map<String, Any?> {
        val battery = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val status = battery?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val network = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val capabilities = manager.getNetworkCapabilities(manager.activeNetwork)
            when {
                capabilities == null -> "none"
                !capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) -> "none"
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                else -> "unknown"
            }
        } else {
            @Suppress("DEPRECATION")
            val active = manager.activeNetworkInfo
            @Suppress("DEPRECATION")
            when {
                active?.isConnected != true -> "none"
                active.type == ConnectivityManager.TYPE_WIFI -> "wifi"
                active.type == ConnectivityManager.TYPE_MOBILE -> "mobile"
                active.type == ConnectivityManager.TYPE_ETHERNET -> "ethernet"
                else -> "unknown"
            }
        }
        return mapOf(
            "battery_level" to if (level >= 0 && scale > 0) (100 * level / scale).coerceIn(0, 100) else null,
            "charging" to (status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL),
            "network" to network
        )
    }
    private fun MethodChannel.Result.withCoroutine(exec: () -> Any?) {
        pool.submit {
            try {
                val data = exec()
                uiThreadHandler.post {
                    when (data) {
                        notImplementedToken -> {
                            notImplemented()
                        }
                        is Unit, null -> {
                            success(null)
                        }
                        else -> {
                            success(data)
                        }
                    }
                }
            } catch (e: Exception) {
                Log.e("Method", "Exception", e)
                uiThreadHandler.post {
                    error("", e.message, "")
                }
            }

        }
    }

    private fun saveImageFileToGallery(path: String) {
        val bitmap = BitmapFactory.decodeFile(path)
            ?: throw java.io.IOException("Unable to decode image")
        var inserted: android.net.Uri? = null
        try {
            val contentValues = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, System.currentTimeMillis().toString())
                put(MediaStore.MediaColumns.MIME_TYPE, "image/jpeg")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) { //this one
                    put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_PICTURES)
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
            }
            val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, contentValues)
                ?: throw java.io.IOException("Unable to create gallery entry")
            inserted = uri
            val output = contentResolver.openOutputStream(uri)
                ?: throw java.io.IOException("Unable to open gallery output")
            output.use {
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 100, it)) {
                    throw java.io.IOException("Unable to encode gallery image")
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                contentValues.clear()
                contentValues.put(MediaStore.MediaColumns.IS_PENDING, 0)
                if (contentResolver.update(uri, contentValues, null, null) != 1) {
                    throw java.io.IOException("Unable to publish gallery image")
                }
            }
        } catch (error: Exception) {
            // Failed writes must not leave an empty or permanently pending row.
            inserted?.let { uri ->
                try {
                    contentResolver.delete(uri, null, null)
                } catch (cleanup: Exception) {
                    error.addSuppressed(cleanup)
                }
            }
            throw error
        } finally {
            bitmap.recycle()
        }
    }

    // Display preferences request a hardware refresh mode, not a Flutter FPS cap.
    private fun mixDisplay(): Display? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display?.let {
                return it
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            windowManager.defaultDisplay?.let {
                return it
            }
        }
        return null
    }

    private fun modes(): List<Map<String, Any>> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            mixDisplay()?.let { display ->
                return display.supportedModes.map { mode ->
                    mapOf(
                        "id" to mode.modeId,
                        "width" to mode.physicalWidth,
                        "height" to mode.physicalHeight,
                        // Preserve Android's declared decimal rate, without
                        // widening Float rounding noise into the saved key.
                        "refreshRate" to mode.refreshRate.toString().toDouble(),
                    )
                }
            }
        }
        return emptyList()
    }

    private fun setMode(modeId: Int) {
        check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            "Display modes require Android 6 or newer"
        }
        val mode = if (modeId == 0) null else {
            val display = mixDisplay() ?: error("Display is unavailable")
            display.supportedModes.firstOrNull { it.modeId == modeId }
                ?: throw IllegalArgumentException("Display mode is no longer available")
        }
        window.attributes = window.attributes.also { attr ->
            attr.preferredDisplayModeId = mode?.modeId ?: 0
            attr.preferredRefreshRate = mode?.refreshRate ?: 0f
        }
    }

// volume_buttons

    private var volumeEvents: EventChannel.EventSink? = null

    private val volumeStreamHandler = object : EventChannel.StreamHandler {

        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            volumeEvents = events
        }

        override fun onCancel(arguments: Any?) {
            volumeEvents = null
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        volumeEvents?.let {
            if (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
                uiThreadHandler.post {
                    it.success("DOWN")
                }
                return true
            }
            if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) {
                uiThreadHandler.post {
                    it.success("UP")
                }
                return true
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    fun storageRoot(): String {
        return Environment.getExternalStorageDirectory().absolutePath
    }

    /**
     * The application's own private data directory (`getFilesDir()`).
     *
     * Every cache file lives here, so the app never needs a storage permission
     * and nothing depends on a user-selected or OEM-controlled folder.
     */
    private fun appCacheRoot(): String {
        return filesDir.absolutePath
    }

    private fun picturesDir(): File {
        return Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
            ?: throw java.lang.IllegalStateException()
    }

    private fun downloadsDir(): File {
        return Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            ?: throw java.lang.IllegalStateException()
    }

    private fun defaultJennyDir(): File {
        return File(downloadsDir(), "jmtt2mic")
    }

    private fun androidDefaultExportsDir(): File {
        return File(defaultJennyDir(), "exports")
    }

    private fun androidMkdirs(path: String) {
        val dir = File(path)
        if (!dir.isDirectory && !dir.mkdirs() && !dir.isDirectory) {
            throw java.io.IOException("Unable to create export directory")
        }
    }
    private fun auth(call: MethodCall): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        val request = AuthenticationRequest()
        uiThreadHandler.post {
            if (request.completed.get()) return@post
            if (!engineActive || isFinishing || isDestroyed || activeAuthentication != null) {
                request.complete(false)
                return@post
            }
            activeAuthentication = request
            request.cancellation.setOnCancelListener { request.complete(false) }
            try {
                val prompt = BiometricPrompt.Builder(this)
                    .setTitle(call.argument<String>("title")?.takeIf { it.isNotBlank() } ?: "Verify identity")
                    .setDescription(call.argument<String>("description") ?: "Please verify your identity")
                    .setNegativeButton(
                        call.argument<String>("cancelLabel")?.takeIf { it.isNotBlank() } ?: "Cancel",
                        mainExecutor
                    ) { _, _ -> request.complete(false) }
                    .build()
                val callback = object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                        request.complete(false)
                    }

                    // A nonmatching attempt is not terminal: Android keeps the
                    // prompt open and may subsequently report success.
                    override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                        request.complete(true)
                    }
                }
                prompt.authenticate(request.cancellation, mainExecutor, callback)
            } catch (_: Exception) {
                request.complete(false)
            }
        }
        try {
            return request.results.poll(5, TimeUnit.MINUTES) ?: false
        } finally {
            request.complete(false)
            uiThreadHandler.post {
                if (activeAuthentication === request) cancelAuthentication()
            }
        }
    }

}
