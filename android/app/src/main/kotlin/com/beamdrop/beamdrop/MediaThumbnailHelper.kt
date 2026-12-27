package com.beamdrop.beamdrop

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.LruCache
import android.util.Size
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.util.Locale

class MediaThumbnailHelper(private val context: Context) {

    private val cache = object : LruCache<String, ByteArray>(4 * 1024 * 1024) {
        override fun sizeOf(key: String, value: ByteArray): Int = value.size
    }

    fun getThumbnailBytes(
        pathOrUri: String,
        mimeType: String,
        fileName: String,
        maxSize: Int = 512
    ): ByteArray? {
        if (pathOrUri.isBlank()) return null
        val clampedSize = maxSize.coerceIn(128, 1600)
        val cacheKey = "$pathOrUri|$clampedSize"
        cache.get(cacheKey)?.let { return it }

        val resolvedMime = BeamProtocol.guessMimeType(fileName, mimeType).lowercase(Locale.ROOT)
        val lowerName = fileName.lowercase(Locale.ROOT)
        val uri = toUri(pathOrUri) ?: return null

        val bitmap = try {
            when {
                resolvedMime.startsWith("image/") -> decodeImage(uri, clampedSize)
                resolvedMime.startsWith("video/") -> decodeVideo(uri, pathOrUri, clampedSize)
                resolvedMime == "application/pdf" || lowerName.endsWith(".pdf") ->
                    decodePdfFirstPage(uri, clampedSize)
                else -> null
            }
        } catch (_: Exception) {
            null
        } ?: return null

        return try {
            val out = ByteArrayOutputStream()
            val quality = if (clampedSize > 800) 88 else 78
            bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
            val bytes = out.toByteArray()
            if (bytes.isNotEmpty() && bytes.size <= 2 * 1024 * 1024) {
                cache.put(cacheKey, bytes)
            }
            bytes
        } catch (_: Exception) {
            null
        } finally {
            if (!bitmap.isRecycled) {
                bitmap.recycle()
            }
        }
    }

    private fun toUri(pathOrUri: String): Uri? {
        return try {
            if (pathOrUri.startsWith("content://") || pathOrUri.startsWith("file://")) {
                Uri.parse(pathOrUri)
            } else {
                val file = File(pathOrUri)
                if (!file.exists()) return null
                Uri.fromFile(file)
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun decodeImage(uri: Uri, maxSize: Int): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && uri.scheme == "content" && maxSize <= 720) {
            try {
                return context.contentResolver.loadThumbnail(uri, Size(maxSize, maxSize), null)
            } catch (_: Exception) {
                // Fall back to manual stream decoding
            }
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, bounds)
        }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

        var sample = 1
        while ((bounds.outWidth / sample) > maxSize * 1.5 ||
            (bounds.outHeight / sample) > maxSize * 1.5
        ) {
            sample *= 2
        }

        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, opts)
        } ?: return null

        return scaleDown(decoded, maxSize)
    }

    private fun decodeVideo(uri: Uri, pathOrUri: String, maxSize: Int): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && uri.scheme == "content") {
            try {
                return context.contentResolver.loadThumbnail(uri, Size(maxSize, maxSize), null)
            } catch (_: Exception) {
                // Fall back to MediaMetadataRetriever
            }
        }
        val retriever = MediaMetadataRetriever()
        return try {
            if (uri.scheme == "content") {
                retriever.setDataSource(context, uri)
            } else {
                retriever.setDataSource(uri.path ?: pathOrUri)
            }
            val frame = retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: return null
            scaleDown(frame, maxSize)
        } catch (_: Exception) {
            null
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
                // Ignored
            }
        }
    }

    private fun decodePdfFirstPage(uri: Uri, maxSize: Int): Bitmap? {
        val pfd: ParcelFileDescriptor = context.contentResolver.openFileDescriptor(uri, "r")
            ?: return null
        return pfd.use { descriptor ->
            PdfRenderer(descriptor).use { renderer ->
                if (renderer.pageCount <= 0) return null
                renderer.openPage(0).use { page ->
                    val ratio = if (page.width > 0) page.height.toFloat() / page.width.toFloat() else 1.4f
                    val width = maxSize.coerceAtMost(600)
                    val height = (width * ratio).toInt().coerceIn(160, 820)
                    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    val canvas = Canvas(bitmap)
                    canvas.drawColor(Color.WHITE)
                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    bitmap
                }
            }
        }
    }

    private fun openInputStream(uri: Uri): InputStream? {
        return try {
            context.contentResolver.openInputStream(uri)
        } catch (_: Exception) {
            null
        }
    }

    private fun scaleDown(source: Bitmap, maxSize: Int): Bitmap {
        val longest = maxOf(source.width, source.height)
        if (longest <= maxSize) return source
        val scale = maxSize.toFloat() / longest.toFloat()
        val targetW = (source.width * scale).toInt().coerceAtLeast(1)
        val targetH = (source.height * scale).toInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(source, targetW, targetH, true)
        if (scaled !== source && !source.isRecycled) {
            source.recycle()
        }
        return scaled
    }
}
