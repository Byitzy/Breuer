package center.breuer.app.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import androidx.core.graphics.scale
import androidx.exifinterface.media.ExifInterface
import center.breuer.app.e2ee.PhotoInput
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

object ImageProcessing {
    const val MAX_SIDE = 2048
    const val THUMB_SIDE = 400
    private const val JPEG_QUALITY = 85
    private const val THUMB_QUALITY = 80

    /**
     * Reads [uri], applies EXIF rotation and makes the two JPEGs of an
     * encrypted post: the photo (longest side at most [MAX_SIDE]) and its
     * thumbnail (longest side at most [THUMB_SIDE]).
     */
    suspend fun preparePhoto(context: Context, uri: Uri): PhotoInput = withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri).use { BitmapFactory.decodeStream(it, null, bounds) }
        require(bounds.outWidth > 0 && bounds.outHeight > 0) { "Unreadable image" }

        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= MAX_SIDE) sample *= 2
        val decoded = resolver.openInputStream(uri).use {
            BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample })
        } ?: error("Unreadable image")

        val orientation = runCatching {
            resolver.openInputStream(uri)?.use { ExifInterface(it).rotationDegrees } ?: 0
        }.getOrDefault(0)

        val rotated = if (orientation != 0) {
            val matrix = Matrix().apply { postRotate(orientation.toFloat()) }
            Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
        } else {
            decoded
        }
        val full = fit(rotated, MAX_SIDE)
        val thumb = fit(full, THUMB_SIDE)
        val result = PhotoInput(
            full = jpeg(full, JPEG_QUALITY),
            width = full.width,
            height = full.height,
            thumb = jpeg(thumb, THUMB_QUALITY),
            thumbWidth = thumb.width,
            thumbHeight = thumb.height,
        )
        setOf(decoded, rotated, full, thumb).forEach { it.recycle() }
        result
    }

    private fun fit(source: Bitmap, maxSide: Int): Bitmap {
        val longest = max(source.width, source.height)
        if (longest <= maxSide) return source
        val scale = maxSide.toFloat() / longest
        val w = (source.width * scale).roundToInt().coerceIn(1, maxSide)
        val h = (source.height * scale).roundToInt().coerceIn(1, maxSide)
        return source.scale(w, h)
    }

    private fun jpeg(bitmap: Bitmap, quality: Int): ByteArray = ByteArrayOutputStream().use { out ->
        bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
        out.toByteArray()
    }
}
