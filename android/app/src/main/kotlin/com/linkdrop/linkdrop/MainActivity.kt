package com.linkdrop.linkdrop

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import kotlin.concurrent.thread

private const val PICK_FILES = 41
private const val ASK_NOTIFICATIONS = 42

class MainActivity : FlutterActivity() {
    private var picking: MethodChannel.Result? = null
    private var channel: MethodChannel? = null

    /** A share from another app, waiting for Dart to collect it. */
    private var shared: Intent? = null
    private var visible = false

    override fun onCreate(savedInstanceState: Bundle?) {
        // Not when the activity is only being rebuilt, or the share would repeat.
        if (savedInstanceState == null) keepShare(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (keepShare(intent)) channel?.invokeMethod("shared", null)
    }

    private fun keepShare(intent: Intent): Boolean {
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return false
        // Reopening from the recent apps list replays the old share.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return false
        shared = intent
        return true
    }

    override fun onResume() {
        super.onResume()
        visible = true
        getSystemService(NotificationManager::class.java).cancel(ARRIVED_ID)
    }

    override fun onPause() {
        visible = false
        super.onPause()
    }

    override fun onDestroy() {
        // The Dart code stops with the activity, so the connection does too.
        if (isFinishing) stopService(Intent(this, LinkService::class.java))
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val files = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "linkdrop/files")
        channel = files
        files.setMethodCallHandler { call, result ->
                when (call.method) {
                    "filesDir" -> result.success(filesDir.absolutePath)
                    "pickFiles" -> pickFiles(result)
                    "saveToDownloads" -> inBackground(result) {
                        save(File(call.argument<String>("path")!!), call.argument<String>("name")!!)
                    }
                    "openFile" -> open(call.argument<String>("location")!!, result)
                    "takeShared" -> takeShared(result)
                    "setBackground" -> {
                        setBackground(call.argument<Boolean>("on")!!, call.argument<String>("name")!!)
                        result.success(null)
                    }
                    "notify" -> {
                        if (!visible) {
                            showArrived(this, call.argument<String>("title")!!, call.argument<String>("text")!!)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun setBackground(on: Boolean, name: String) {
        val service = Intent(this, LinkService::class.java).putExtra("name", name)
        if (!on) {
            stopService(service)
            return
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), ASK_NOTIFICATIONS)
        }
        try {
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(service) else startService(service)
        } catch (error: IllegalStateException) {
            // Android refuses this from the background; the next open starts it.
        }
    }

    /** Hands Dart the shared text and copies of the shared files, once. */
    @Suppress("DEPRECATION")
    private fun takeShared(result: MethodChannel.Result) {
        val intent = shared
        shared = null
        if (intent == null) {
            result.success(null)
            return
        }
        val uris = if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        } else {
            listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
        }
        // Only what another app offers through Android, never a path into our own storage.
        val safe = uris.filter {
            it.scheme == "content" && it.authority?.startsWith(packageName) != true
        }
        val text = if (uris.isEmpty()) intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString() else null
        inBackground(result) { mapOf("text" to text, "files" to safe.map { copyIn(it) }) }
    }

    private fun inBackground(result: MethodChannel.Result, work: () -> Any) {
        thread {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (error: Exception) {
                runOnUiThread { result.error("files", error.message, null) }
            }
        }
    }

    private fun pickFiles(result: MethodChannel.Result) {
        if (picking != null) {
            result.success(emptyList<String>())
            return
        }
        picking = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        startActivityForResult(intent, PICK_FILES)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != PICK_FILES) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = picking ?: return
        picking = null
        val uris = mutableListOf<Uri>()
        if (resultCode == Activity.RESULT_OK) {
            val many = data?.clipData
            if (many != null) {
                for (i in 0 until many.itemCount) uris.add(many.getItemAt(i).uri)
            } else {
                data?.data?.let { uris.add(it) }
            }
        }
        // The app needs its own copy, so a transfer can resume later.
        inBackground(result) { uris.map { copyIn(it) } }
    }

    private fun copyIn(uri: Uri): String {
        var name = "file"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) name = it.getString(0) ?: name
        }
        name = name.replace('/', '_')
        if (name == "." || name == "..") name = "file"
        val folder = File(filesDir, "outgoing/${UUID.randomUUID()}")
        folder.mkdirs()
        val copy = File(folder, name)
        contentResolver.openInputStream(uri)!!.use { input ->
            copy.outputStream().use { input.copyTo(it) }
        }
        return copy.absolutePath
    }

    private fun mimeType(name: String): String =
        MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
            ?: "application/octet-stream"

    /** Moves a received file to Downloads/LinkDrop and says where it is. */
    private fun save(source: File, name: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, mimeType(name))
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/LinkDrop")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)!!
            try {
                contentResolver.openOutputStream(uri)!!.use { output ->
                    source.inputStream().use { it.copyTo(output) }
                }
            } catch (error: Exception) {
                contentResolver.delete(uri, null, null)
                throw error
            }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            source.delete()
            return uri.toString()
        }
        // Older Android: the app's own folder, which needs no permission.
        val folder = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)!!
        var target = File(folder, name)
        var n = 2
        while (target.exists()) target = File(folder, "${n++} $name")
        source.copyTo(target)
        source.delete()
        return target.absolutePath
    }

    private fun open(location: String, result: MethodChannel.Result) {
        if (!location.startsWith("content:")) {
            result.success(false)
            return
        }
        val uri = Uri.parse(location)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, contentResolver.getType(uri))
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        try {
            startActivity(intent)
            result.success(true)
        } catch (error: ActivityNotFoundException) {
            result.success(false)
        }
    }
}
