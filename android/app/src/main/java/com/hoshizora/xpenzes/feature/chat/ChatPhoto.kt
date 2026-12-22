package com.hoshizora.xpenzes.feature.chat

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.util.LruCache
import androidx.core.graphics.createBitmap
import androidx.core.graphics.scale
import com.hoshizora.xpenzes.core.Backend
import io.github.jan.supabase.storage.storage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.util.UUID
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Where a message's photo is stored and its pixel size (specs/chat-photos.md, Data). */
data class ChatPhotoRef(val path: String, val width: Int, val height: Int)

/** A picked photo, already scaled and re-encoded, waiting to be sent. Compared by identity. */
class ChatPhotoDraft(val jpeg: ByteArray, val width: Int, val height: Int)

/** Pure rules for chat photos: sizes (rules 2 and 4) and the storage path. */
object ChatPhoto {
    const val BUCKET = "chat-photos"
    private const val MAX_UPLOAD_SIDE = 1600.0

    data class Size(val width: Int, val height: Int)

    /** Pixels to send: long side at most 1600, never upscaled. */
    fun uploadSize(width: Int, height: Int): Size {
        val factor = min(1.0, MAX_UPLOAD_SIDE / max(max(width, height), 1))
        return Size(max(1, (width * factor).roundToInt()), max(1, (height * factor).roundToInt()))
    }

    /** dp in the chat: fitted into 240 x 300, each side at least 80. */
    fun displaySize(width: Int, height: Int): Size {
        val w = max(width, 1).toDouble()
        val h = max(height, 1).toDouble()
        val scale = min(240 / w, 300 / h)
        return Size(max(80, (w * scale).roundToInt()), max(80, (h * scale).roundToInt()))
    }

    /** `<group_id>/<author_id>/<uuid>.jpg`, lowercase (the server checks it). */
    fun newPath(groupId: String, authorId: String): String = "$groupId/$authorId/${UUID.randomUUID()}.jpg".lowercase()
}

/** Reads a picked or taken photo: upright, scaled, re-encoded without its metadata (rule 2). */
object ChatPhotoReader {
    suspend fun read(context: Context, uri: Uri): ChatPhotoDraft = withContext(Dispatchers.IO) {
        val bitmap = decode(context, uri)
        val size = ChatPhoto.uploadSize(bitmap.width, bitmap.height)
        val scaled = if (size.width == bitmap.width && size.height == bitmap.height) bitmap else bitmap.scale(size.width, size.height)
        val out = ByteArrayOutputStream()
        check(opaque(scaled).compress(Bitmap.CompressFormat.JPEG, 70, out)) { "Couldn't encode the photo" }
        ChatPhotoDraft(out.toByteArray(), size.width, size.height)
    }

    private fun decode(context: Context, uri: Uri): Bitmap {
        val resolver = context.contentResolver
        if (Build.VERSION.SDK_INT >= 28) {
            // Applies the photo's orientation, and scales while decoding (a 50 MP photo is 200 MB otherwise).
            return ImageDecoder.decodeBitmap(ImageDecoder.createSource(resolver, uri)) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val size = ChatPhoto.uploadSize(info.size.width, info.size.height)
                decoder.setTargetSize(size.width, size.height)
            }
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri).use { BitmapFactory.decodeStream(it, null, bounds) }
        val options = BitmapFactory.Options().apply {
            inSampleSize = 1
            while (max(bounds.outWidth, bounds.outHeight) / (inSampleSize * 2) >= 1600) inSampleSize *= 2
        }
        val bitmap = resolver.openInputStream(uri).use { BitmapFactory.decodeStream(it, null, options) } ?: error("Not an image")
        val degrees = resolver.openInputStream(uri)?.use {
            when (ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        } ?: 0f
        if (degrees == 0f) return bitmap
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, Matrix().apply { postRotate(degrees) }, true)
    }

    /** JPEG has no transparency: a transparent PNG would turn black. */
    private fun opaque(bitmap: Bitmap): Bitmap {
        if (!bitmap.hasAlpha()) return bitmap
        val out = createBitmap(bitmap.width, bitmap.height)
        Canvas(out).apply { drawColor(Color.WHITE); drawBitmap(bitmap, 0f, 0f, null) }
        return out
    }
}

/** Downloaded chat photos, in memory for the session (rule 10). */
object ChatPhotoStore {
    private val cache = object : LruCache<String, Bitmap>(64 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.allocationByteCount
    }

    fun cached(path: String): Bitmap? = cache.get(path)

    /** My own photo, once uploaded: no need to download it again. */
    suspend fun seed(path: String, jpeg: ByteArray) {
        decode(jpeg)?.let { cache.put(path, it) }
    }

    suspend fun load(path: String): Bitmap {
        cached(path)?.let { return it }
        val bytes = Backend.client.storage.from(ChatPhoto.BUCKET).downloadAuthenticated(path)
        val bitmap = decode(bytes) ?: error("Not an image")
        cache.put(path, bitmap)
        return bitmap
    }

    suspend fun decode(jpeg: ByteArray): Bitmap? = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size) }
}
