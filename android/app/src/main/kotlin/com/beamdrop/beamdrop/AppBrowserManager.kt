package com.beamdrop.beamdrop

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.os.Build
import android.util.LruCache
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.zip.Deflater
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class AppBrowserManager(private val context: Context) {

    private val pm: PackageManager = context.packageManager

    // Cache small PNG icons as raw ByteArray (no Base64 overhead over Flutter MethodChannel)
    private val iconCache = object : LruCache<String, ByteArray>(4 * 1024 * 1024) {
        override fun sizeOf(key: String, value: ByteArray): Int = value.size
    }

    @Volatile
    private var cachedUserApps: List<Map<String, Any?>>? = null
    @Volatile
    private var cachedAllApps: List<Map<String, Any?>>? = null
    @Volatile
    private var cacheTimestampMs: Long = 0L
    private val cacheTtlMs = 30_000L

    fun listInstalledApps(
        includeSystem: Boolean,
        forceRefresh: Boolean = false
    ): List<Map<String, Any?>> {
        val now = System.currentTimeMillis()
        if (!forceRefresh && (now - cacheTimestampMs) < cacheTtlMs) {
            val hit = if (includeSystem) cachedAllApps else cachedUserApps
            if (hit != null) return hit
        }

        val packages: List<PackageInfo> = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getInstalledPackages(PackageManager.PackageInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                pm.getInstalledPackages(0)
            }
        } catch (_: Exception) {
            emptyList()
        }

        val apps = ArrayList<Map<String, Any?>>(packages.size)
        for (pkg in packages) {
            val appInfo = pkg.applicationInfo ?: continue
            val isSystem = (appInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0 &&
                (appInfo.flags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) == 0
            if (!includeSystem && isSystem) continue

            val sourcePath = appInfo.sourceDir ?: continue
            val baseFile = File(sourcePath)
            val baseSize = baseFile.length()
            if (baseSize <= 0L) continue

            val splitDirs = appInfo.splitSourceDirs
            var splitSize = 0L
            var splitCount = 0
            if (!splitDirs.isNullOrEmpty()) {
                for (dir in splitDirs) {
                    val len = File(dir).length()
                    if (len > 0L) {
                        splitSize += len
                        splitCount++
                    }
                }
            }
            val isSplit = splitCount > 0
            val totalSize = baseSize + splitSize

            val label = try {
                pm.getApplicationLabel(appInfo).toString().ifBlank { pkg.packageName }
            } catch (_: Exception) {
                pkg.packageName
            }

            val versionName = pkg.versionName ?: "1.0"
            val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                pkg.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                pkg.versionCode.toLong()
            }

            val safeLabel = BeamProtocol.sanitizeFileName(label)
            val shareFileName = if (isSplit) {
                "${safeLabel}_${versionName}.apks"
            } else {
                "${safeLabel}_${versionName}.apk"
            }

            apps.add(
                mapOf(
                    "packageName" to pkg.packageName,
                    "name" to label,
                    "shareFileName" to shareFileName,
                    "versionName" to versionName,
                    "versionCode" to versionCode,
                    "size" to totalSize,
                    "baseSize" to baseSize,
                    "sourceDir" to sourcePath,
                    "splitCount" to splitCount,
                    "isSplitApk" to isSplit,
                    "isSystem" to isSystem,
                    "lastUpdateTime" to pkg.lastUpdateTime
                )
            )
        }

        val sorted = apps.sortedBy { (it["name"] as String).lowercase() }
        if (includeSystem) {
            cachedAllApps = sorted
        } else {
            cachedUserApps = sorted
        }
        cacheTimestampMs = now
        return sorted
    }

    fun getAppIconBytes(packageName: String, sizePx: Int = 84): ByteArray? {
        iconCache.get(packageName)?.let { return it }
        return try {
            val drawable = pm.getApplicationIcon(packageName)
            val bitmap = drawableToBitmap(drawable, sizePx)
            val out = ByteArrayOutputStream(4096)
            val format = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Bitmap.CompressFormat.WEBP_LOSSY
            } else {
                Bitmap.CompressFormat.PNG
            }
            bitmap.compress(format, 82, out)
            if (bitmap !== (drawable as? BitmapDrawable)?.bitmap) {
                bitmap.recycle()
            }
            val bytes = out.toByteArray()
            iconCache.put(packageName, bytes)
            bytes
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Prepares a readable File for sharing an installed app.
     * - For single APK apps: returns the original base APK file directly (zero copy).
     * - For split APK apps: bundles base.apk + all split APKs into a temporary `.apks` zip archive.
     */
    fun prepareAppArchiveForSend(packageName: String): PreparedAppFile {
        val appInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getApplicationInfo(packageName, PackageManager.ApplicationInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION")
            pm.getApplicationInfo(packageName, 0)
        }

        val baseFile = File(appInfo.sourceDir)
        val splitFiles = (appInfo.splitSourceDirs ?: emptyArray())
            .map { File(it) }
            .filter { it.exists() && it.canRead() }

        if (splitFiles.isEmpty()) {
            return PreparedAppFile(
                file = baseFile,
                isTemp = false,
                isSplitArchive = false,
                mimeType = "application/vnd.android.package-archive"
            )
        }

        val cacheDir = File(context.cacheDir, "beamdrop_apks").apply { mkdirs() }
        val bundleFile = File(cacheDir, "${BeamProtocol.sanitizeFileName(packageName)}_${System.currentTimeMillis()}.apks")

        ZipOutputStream(BufferedOutputStream(FileOutputStream(bundleFile))).use { zos ->
            // APKs are already compressed ZIPs; STORED is fast and preserves instant packing
            zos.setLevel(Deflater.NO_COMPRESSION)
            val allFiles = listOf(baseFile) + splitFiles
            val buffer = ByteArray(BeamProtocol.CHUNK_SIZE)
            for (apk in allFiles) {
                val entryName = if (apk == baseFile) "base.apk" else apk.name
                zos.putNextEntry(ZipEntry(entryName))
                BufferedInputStream(FileInputStream(apk), BeamProtocol.CHUNK_SIZE).use { input ->
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        zos.write(buffer, 0, read)
                    }
                }
                zos.closeEntry()
            }
        }

        return PreparedAppFile(
            file = bundleFile,
            isTemp = true,
            isSplitArchive = true,
            mimeType = "application/zip"
        )
    }

    private fun drawableToBitmap(drawable: Drawable, targetSize: Int): Bitmap {
        if (drawable is BitmapDrawable && drawable.bitmap != null) {
            return Bitmap.createScaledBitmap(drawable.bitmap, targetSize, targetSize, true)
        }
        val bitmap = Bitmap.createBitmap(targetSize, targetSize, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, canvas.width, canvas.height)
        drawable.draw(canvas)
        return bitmap
    }

    data class PreparedAppFile(
        val file: File,
        val isTemp: Boolean,
        val isSplitArchive: Boolean,
        val mimeType: String
    )
}
