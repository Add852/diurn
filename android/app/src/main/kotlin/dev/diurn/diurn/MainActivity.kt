package dev.diurn.diurn

import android.content.ContentUris
import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Size
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val thumbnails = Executors.newFixedThreadPool(4)
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "diurn/media")
            .setMethodCallHandler { call, result ->
                if (call.method != "thumbnail") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val id = call.argument<Number>("id")?.toLong()
                val size = call.argument<Int>("size") ?: 320
                if (id == null || Build.VERSION.SDK_INT < 29) {
                    result.error("unsupported", "Native MediaStore thumbnails unavailable", null)
                    return@setMethodCallHandler
                }
                thumbnails.execute {
                    try {
                        val uri = ContentUris.withAppendedId(
                            MediaStore.Files.getContentUri("external"), id
                        )
                        val bitmap = contentResolver.loadThumbnail(uri, Size(size, size), null)
                        val bytes = ByteArrayOutputStream().use { output ->
                            bitmap.compress(Bitmap.CompressFormat.JPEG, 80, output)
                            output.toByteArray()
                        }
                        bitmap.recycle()
                        mainHandler.post { result.success(bytes) }
                    } catch (error: Exception) {
                        mainHandler.post {
                            result.error("thumbnail", error.message, null)
                        }
                    }
                }
            }
    }

    override fun onDestroy() {
        thumbnails.shutdown()
        super.onDestroy()
    }
}
