package com.shannonsonlinebookkeeping.aloft

import android.content.ContentValues
import android.content.Intent
import android.graphics.BitmapFactory
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import java.io.File

// FlutterFragmentActivity is required by local_auth (fingerprint / face / PIN prompt).
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Keeps the screen out of the recent-apps view and screenshots when the setting is on.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aloft/screen_privacy")
            .setMethodCallHandler { call, result ->
                if (call.method == "setSecure") {
                    if (call.arguments == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }

        // Reads the text on a vial label photo, on the phone (ML Kit, bundled model, no network).
        // Labels are often photographed sideways, so it reads the photo upright and turned
        // both ways, and returns all three; the app keeps whichever finds the most.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aloft/text")
            .setMethodCallHandler { call, result ->
                if (call.method != "read") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                val bitmap = path?.let { BitmapFactory.decodeFile(it) }
                if (path == null || bitmap == null) {
                    result.error("unreadable", "The photo couldn't be opened.", null)
                    return@setMethodCallHandler
                }
                val upright = try {
                    when (ExifInterface(path).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                        ExifInterface.ORIENTATION_ROTATE_90 -> 90
                        ExifInterface.ORIENTATION_ROTATE_180 -> 180
                        ExifInterface.ORIENTATION_ROTATE_270 -> 270
                        else -> 0
                    }
                } catch (e: Exception) {
                    0
                }
                val recognizer = try {
                    TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
                } catch (e: Throwable) {
                    result.error("unreadable", "Text reader didn't start: ${e.javaClass.simpleName}: ${e.message}", null)
                    return@setMethodCallHandler
                }
                val turns = listOf(0, 90, 270)
                val texts = MutableList(turns.size) { "" }
                val errors = mutableListOf<String>()
                var left = turns.size
                turns.forEachIndexed { i, turn ->
                    val task = try {
                        recognizer.process(InputImage.fromBitmap(bitmap, (upright + turn) % 360))
                    } catch (e: Throwable) {
                        errors.add("${e.javaClass.simpleName}: ${e.message}")
                        null
                    }
                    if (task == null) {
                        left -= 1
                        if (left == 0) finish(recognizer, texts, errors, bitmap, result)
                        return@forEachIndexed
                    }
                    task.addOnSuccessListener { texts[i] = it.text }
                        .addOnFailureListener { e -> synchronized(errors) { errors.add("${e.javaClass.simpleName}: ${e.message}") } }
                        .addOnCompleteListener {
                            left -= 1
                            if (left == 0) finish(recognizer, texts, errors, bitmap, result)
                        }
                }
            }

        // Saves a backup or export straight into Documents/Aloft, with no chooser and no
        // storage permission. Returns nothing on Android 9 and older, which have no such folder
        // an app can write to without a permission; the app then offers the share sheet.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aloft/files")
            .setMethodCallHandler { call, result ->
                if (call.method == "view") {
                    // Opens a file this app saved in whatever the phone uses for that type.
                    val opened = try {
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(Uri.parse(call.argument<String>("uri")), call.argument<String>("mime"))
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(intent)
                        true
                    } catch (e: Exception) {
                        // No app on the phone can show it.
                        false
                    }
                    result.success(opened)
                    return@setMethodCallHandler
                }
                if (call.method != "saveToDocuments") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                val name = call.argument<String>("name")
                if (path == null || name == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                    result.success(null)
                    return@setMethodCallHandler
                }
                Thread {
                    val resolver = applicationContext.contentResolver
                    val values = ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                        put(MediaStore.MediaColumns.MIME_TYPE, call.argument<String>("mime") ?: "application/zip")
                        put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOCUMENTS + "/Aloft")
                        put(MediaStore.MediaColumns.IS_PENDING, 1)
                    }
                    val uri = try {
                        resolver.insert(MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
                    } catch (e: Exception) {
                        null
                    }
                    var saved = false
                    if (uri != null) {
                        try {
                            resolver.openOutputStream(uri)!!.use { out -> File(path).inputStream().use { it.copyTo(out) } }
                            resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
                            saved = true
                        } catch (e: Exception) {
                            // Don't leave a half-written file behind.
                            try { resolver.delete(uri, null, null) } catch (ignored: Exception) {}
                        }
                    }
                    // The saved file's address, for opening it afterwards; null when it wasn't saved.
                    runOnUiThread { result.success(if (saved) uri.toString() else null) }
                }.start()
            }
    }

    /// Hands back what was read. When nothing was read and the reader failed, says why, so the
    /// app can show it instead of "no text found".
    private fun finish(
        recognizer: com.google.mlkit.vision.text.TextRecognizer,
        texts: List<String>,
        errors: List<String>,
        bitmap: android.graphics.Bitmap,
        result: MethodChannel.Result,
    ) {
        recognizer.close()
        if (texts.all { it.isBlank() } && errors.isNotEmpty()) {
            result.error("unreadable", "${errors.distinct().joinToString("; ")} (photo ${bitmap.width}x${bitmap.height})", null)
        } else {
            result.success(texts)
        }
    }
}
