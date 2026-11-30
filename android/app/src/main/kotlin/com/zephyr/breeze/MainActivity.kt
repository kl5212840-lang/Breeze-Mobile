package com.zephyr.breeze

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Debug
import android.os.Bundle
import android.os.StatFs
import android.util.Log
import android.view.KeyEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import java.io.File
import java.util.concurrent.Executors
import io.flutter.embedding.android.FlutterFragment
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

open class MainActivity: FlutterFragmentActivity() {
    companion object {
        private const val TAG = "ImpellerConfig"
        private const val IMPELLER_CHANNEL = "impeller_config"
        private const val PREFS_NAME = "flutter_engine_config"
        private const val KEY_USE_COMPATIBILITY_RENDERER = "use_compatibility_renderer"

        init {
            System.loadLibrary("windcore")
        }

        @JvmStatic
        private external fun initRustlsPlatformVerifier(context: Context)
    }

    private val CHANNEL = "memory_monitor"
    private val VOLUME_CHANNEL = "volume_key_handler"
    private val VOLUME_EVENT_CHANNEL = "volume_key_events"
    private val SYSTEM_UI_CHANNEL = "system_ui_control"
    private val REALSR_CHANNEL = "realsr_super_resolution"
    private val FILE_PICKER_CHANNEL = "com.zephyr.breeze/file_picker"
    private val REQUEST_CODE_PICK_BACKUP_ZIP = 1001
    private val memoryWorker = Executors.newSingleThreadExecutor()

    private var volumeKeyInterceptionEnabled = false
    private var volumeEventSink: EventChannel.EventSink? = null
    private var pendingFilePickerResult: MethodChannel.Result? = null
    private var pendingFilePickerDestPath: String? = null
    private var videoSystemActions: VideoSystemActions? = null
    private var videoScreenBrightness: VideoScreenBrightness? = null
    private var videoSeekPreview: AndroidVideoSeekPreview? = null
    private var androidHlsAssets: AndroidHlsAssets? = null
    private var backupSecurity: BackupSecurityStore? = null
    private var comicFolderPicker: AndroidComicFolderPicker? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        initRustlsPlatformVerifier(applicationContext)
        super.onCreate(savedInstanceState)
    }

    override fun createFlutterFragment(): FlutterFragment {
        val shellArgs = FlutterShellArgs.fromIntent(intent)
        if (usesCompatibilityRenderer()) {
            shellArgs.add(FlutterShellArgs.ARG_DISABLE_IMPELLER)
            Log.i(TAG, "Android renderer mode: compatibility")
        } else {
            Log.i(TAG, "Android renderer mode: automatic")
        }

        return FlutterFragment.withNewEngine()
            .flutterShellArgs(shellArgs)
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        LauncherAppIcon.register(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        videoSystemActions?.close()
        videoSystemActions = VideoSystemActions(this, flutterEngine.dartExecutor.binaryMessenger)
        videoScreenBrightness?.close()
        videoScreenBrightness = VideoScreenBrightness(this, flutterEngine.dartExecutor.binaryMessenger)
        videoSeekPreview?.close()
        videoSeekPreview = AndroidVideoSeekPreview(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        androidHlsAssets?.close()
        androidHlsAssets = AndroidHlsAssets(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        backupSecurity?.close()
        backupSecurity = BackupSecurityStore(this, flutterEngine.dartExecutor.binaryMessenger)
        comicFolderPicker?.close()
        comicFolderPicker = AndroidComicFolderPicker(this, flutterEngine.dartExecutor.binaryMessenger)
        
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "breeze.download.capacity")
            .setMethodCallHandler { call, result ->
                if (call.method != "availableBytes") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                result.success(runCatching { StatFs(applicationContext.filesDir.path).availableBytes }.getOrNull())
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            val sample: (() -> Map<String, Long>)? = when (call.method) {
                "getMemoryInfo" -> ::getMemoryInfo
                "getDartMemoryInfo" -> ::getDartMemoryInfo
                else -> null
            }
            if (sample == null) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            memoryWorker.execute {
                val measured = runCatching(sample)
                runOnUiThread {
                    measured.fold(
                        onSuccess = { result.success(it) },
                        onFailure = { result.error("MEMORY_ERROR", "Memory sample failed", null) }
                    )
                }
            }
        }

        // 音量键拦截 MethodChannel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, VOLUME_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "enableInterception" -> {
                    volumeKeyInterceptionEnabled = true
                    result.success(null)
                }
                "disableInterception" -> {
                    volumeKeyInterceptionEnabled = false
                    result.success(null)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }

        // 音量键事件 EventChannel
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, VOLUME_EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    volumeEventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    volumeEventSink = null
                }
            }
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, IMPELLER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "setUseCompatibilityRenderer" -> {
                    val enabled = call.argument<Boolean>("enabled")
                    if (enabled == null) {
                        result.error("invalid_argument", "Missing renderer preference", null)
                    } else {
                        saveUseCompatibilityRenderer(enabled)
                        result.success(null)
                    }
                }
                "getUseCompatibilityRenderer" -> result.success(usesCompatibilityRenderer())
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SYSTEM_UI_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "hideSystemBars" -> {
                    setInstantSystemUiVisibility(
                        immersive = true,
                        showStatusBar = call.argument<Boolean>("showStatusBar") == true,
                    )
                    result.success(null)
                }
                "showSystemBars" -> {
                    setInstantSystemUiVisibility(immersive = false)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, REALSR_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getWaifu2xCliPath" -> {
                    Thread {
                        try {
                            val nativeLibDir = applicationInfo.nativeLibraryDir
                            val cli = File(nativeLibDir, "libwaifu2x_cli.so")
                            if (!cli.exists()) {
                                runOnUiThread { result.error("CLI_NOT_FOUND", "libwaifu2x_cli.so not found in $nativeLibDir", null) }
                                return@Thread
                            }
                            runOnUiThread { result.success(cli.absolutePath) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("GET_CLI_PATH_ERROR", e.message, e.stackTraceToString()) }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILE_PICKER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "pickBackupZip" -> {
                    val destPath = call.argument<String>("destPath")
                    if (destPath == null) {
                        result.error("INVALID_ARGS", "destPath is required", null)
                    } else {
                        pendingFilePickerResult = result
                        pendingFilePickerDestPath = destPath
                        openBackupZipPicker()
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openBackupZipPicker() {
        Log.i("FilePicker", "打开系统文件选择器")
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/zip", "application/octet-stream"))
        }
        try {
            startActivityForResult(intent, REQUEST_CODE_PICK_BACKUP_ZIP)
        } catch (e: Exception) {
            Log.e("FilePicker", "打开选择器失败", e)
            pendingFilePickerResult?.error("PICKER_ERROR", e.message, e.stackTraceToString())
            pendingFilePickerResult = null
            pendingFilePickerDestPath = null
        }
    }

    private fun copyUriToFile(uri: Uri, destFile: File) {
        destFile.parentFile?.mkdirs()
        contentResolver.openInputStream(uri)?.use { input ->
            destFile.outputStream().use { output ->
                val buffer = ByteArray(1024 * 1024)
                var bytesRead: Int
                var totalCopied = 0L
                while (input.read(buffer).also { bytesRead = it } > 0) {
                    output.write(buffer, 0, bytesRead)
                    totalCopied += bytesRead
                    if (totalCopied % (50 * 1024 * 1024) == 0L) {
                        Log.i("FilePicker", "已拷贝 ${totalCopied / 1024 / 1024} MB")
                    }
                }
            }
        } ?: throw IllegalStateException("Cannot open input stream for $uri")
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (videoSystemActions?.onActivityResult(requestCode, resultCode, data) == true) return
        if (backupSecurity?.onActivityResult(requestCode, resultCode, data) == true) return
        if (comicFolderPicker?.onActivityResult(requestCode, resultCode, data) == true) return
        if (requestCode == REQUEST_CODE_PICK_BACKUP_ZIP) {
            Log.i("FilePicker", "onActivityResult: resultCode=$resultCode, data=$data")
            val result = pendingFilePickerResult
            val destPath = pendingFilePickerDestPath
            pendingFilePickerResult = null
            pendingFilePickerDestPath = null

            if (resultCode == Activity.RESULT_OK && data?.data != null && destPath != null) {
                val uri = data.data!!
                Thread {
                    try {
                        copyUriToFile(uri, File(destPath))
                        Log.i("FilePicker", "拷贝完成：$destPath")
                        runOnUiThread { result?.success(destPath) }
                    } catch (e: Exception) {
                        Log.e("FilePicker", "拷贝失败", e)
                        runOnUiThread { result?.error("COPY_ERROR", e.message, e.stackTraceToString()) }
                    }
                }.start()
            } else {
                Log.i("FilePicker", "用户取消或失败")
                result?.success(null)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        videoSeekPreview?.setForeground(true)
    }

    override fun onStop() {
        videoSeekPreview?.setForeground(false)
        videoScreenBrightness?.restore()
        super.onStop()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        videoSystemActions?.close()
        videoSystemActions = null
        videoScreenBrightness?.close()
        videoScreenBrightness = null
        videoSeekPreview?.close()
        videoSeekPreview = null
        androidHlsAssets?.close()
        androidHlsAssets = null
        comicFolderPicker?.close()
        comicFolderPicker = null
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "breeze.download.capacity")
            .setMethodCallHandler(null)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler(null)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        memoryWorker.shutdownNow()
        super.onDestroy()
    }

    private fun saveUseCompatibilityRenderer(enabled: Boolean) {
        getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_USE_COMPATIBILITY_RENDERER, enabled)
            .apply()
    }

    private fun usesCompatibilityRenderer(): Boolean {
        // The retired force-enable flag was off by default. Its false value
        // cannot distinguish a normal install from an intentional opt-out.
        return getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_USE_COMPATIBILITY_RENDERER, false)
    }

    private fun getMemoryInfo(): Map<String, Long> {
        val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memoryInfo = ActivityManager.MemoryInfo()
        activityManager.getMemoryInfo(memoryInfo)

        // 获取应用的内存使用情况
        val memoryClass = activityManager.memoryClass
        val largeMemoryClass = activityManager.largeMemoryClass
        
        // 获取当前进程的内存使用
        val runtime = Runtime.getRuntime()
        val nativeHeapSize = Debug.getNativeHeapSize()
        val nativeHeapAllocatedSize = Debug.getNativeHeapAllocatedSize()
        val nativeHeapFreeSize = Debug.getNativeHeapFreeSize()

        return mapOf(
            "totalMemory" to memoryInfo.totalMem,
            "availableMemory" to memoryInfo.availMem,
            "threshold" to memoryInfo.threshold,
            "lowMemory" to if (memoryInfo.lowMemory) 1L else 0L,
            "memoryClass" to memoryClass.toLong() * 1024 * 1024, // Convert MB to bytes
            "largeMemoryClass" to largeMemoryClass.toLong() * 1024 * 1024,
            "maxMemory" to runtime.maxMemory(),
            "totalMemoryRuntime" to runtime.totalMemory(),
            "freeMemoryRuntime" to runtime.freeMemory(),
            "nativeHeapSize" to nativeHeapSize,
            "nativeHeapAllocatedSize" to nativeHeapAllocatedSize,
            "nativeHeapFreeSize" to nativeHeapFreeSize
        )
    }

    private fun getDartMemoryInfo(): Map<String, Long> {
        val runtime = Runtime.getRuntime()
        
        // 获取 Runtime 内存信息
        val maxMemory = runtime.maxMemory()
        val totalMemory = runtime.totalMemory()
        val freeMemory = runtime.freeMemory()
        val usedMemory = totalMemory - freeMemory
        
        // 获取进程内存信息
        val rollup = readProcessMemoryRollup()
        val pmi = if (rollup == null) {
            val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            activityManager.getProcessMemoryInfo(intArrayOf(android.os.Process.myPid())).firstOrNull()
        } else {
            null
        }
        
        // 获取 Native 堆信息
        val nativeHeapSize = Debug.getNativeHeapSize()
        val nativeHeapAllocated = Debug.getNativeHeapAllocatedSize()
        val nativeHeapFree = Debug.getNativeHeapFreeSize()
        
        return mapOf(
            "dartHeapUsed" to usedMemory,
            "dartHeapCapacity" to maxMemory,
            "dartHeapCommitted" to totalMemory,
            "externalMemory" to nativeHeapAllocated,
            "maxMemory" to maxMemory,
            "totalMemory" to totalMemory,
            "freeMemory" to freeMemory,
            "usedMemory" to usedMemory,
            "nativeHeapSize" to nativeHeapSize,
            "nativeHeapAllocated" to nativeHeapAllocated,
            "nativeHeapFree" to nativeHeapFree,
            "processPss" to (rollup?.get("Pss") ?: pmi?.totalPss?.toLong()?.times(1024) ?: 0L),
            "processPrivateDirty" to (rollup?.get("Private_Dirty") ?: pmi?.totalPrivateDirty?.toLong()?.times(1024) ?: 0L),
            "processSharedDirty" to (rollup?.get("Shared_Dirty") ?: pmi?.totalSharedDirty?.toLong()?.times(1024) ?: 0L)
        )
    }

    private fun readProcessMemoryRollup(): Map<String, Long>? = runCatching {
        val wanted = setOf("Pss", "Private_Dirty", "Shared_Dirty")
        val measured = mutableMapOf<String, Long>()
        File("/proc/self/smaps_rollup").useLines { lines ->
            lines.forEach { line ->
                val name = line.substringBefore(':')
                if (name in wanted) {
                    val kilobytes = line.substringAfter(':').trim().substringBefore(' ')
                    kilobytes.toLongOrNull()?.let { measured[name] = it * 1024L }
                }
            }
        }
        measured.takeIf { it.keys.containsAll(wanted) }
    }.getOrNull()

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumeKeyInterceptionEnabled) {
            when (keyCode) {
                KeyEvent.KEYCODE_VOLUME_DOWN -> {
                    volumeEventSink?.success("volume_down")
                    return true // 拦截事件
                }
                KeyEvent.KEYCODE_VOLUME_UP -> {
                    volumeEventSink?.success("volume_up")
                    return true // 拦截事件
                }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    @Suppress("DEPRECATION")
    private fun setInstantSystemUiVisibility(immersive: Boolean, showStatusBar: Boolean = false) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val controller = window.decorView.windowInsetsController ?: run {
                fallbackSystemUiVisibility(immersive, showStatusBar)
                return
            }
            if (immersive) {
                controller.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                val statusBars = WindowInsets.Type.statusBars()
                controller.hide(WindowInsets.Type.navigationBars())
                if (showStatusBar) controller.show(statusBars) else controller.hide(statusBars)
            } else {
                controller.systemBarsBehavior = WindowInsetsController.BEHAVIOR_DEFAULT
                controller.show(WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars())
            }
            return
        }
        fallbackSystemUiVisibility(immersive, showStatusBar)
    }

    @Suppress("DEPRECATION")
    private fun fallbackSystemUiVisibility(immersive: Boolean, showStatusBar: Boolean) {
        var flags = (
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE
            or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
            or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
        )
        if (immersive) {
            flags = flags or (
                View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_IMMERSIVE
            )
            if (!showStatusBar) flags = flags or View.SYSTEM_UI_FLAG_FULLSCREEN
        }
        window.decorView.systemUiVisibility = flags
    }
}
