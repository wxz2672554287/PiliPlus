package com.example.piliplus

import android.app.Activity
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.DocumentsContract
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.util.Collections
import java.util.concurrent.Executors

/**
 * 本地合并成品保存桥：
 * - API 29+：MediaStore Downloads（Download/PiliPlus，IS_PENDING=1），无需存储权限；
 * - API <=28：写入公共下载目录/PiliPlus 并通知媒体扫描（权限由 Dart 端 permission_handler 申请）；
 * - SAF：ACTION_OPEN_DOCUMENT_TREE 选择目录并持久化读写授权，支持新增/跳过/覆盖与取消清理。
 */
class MuxSavePlugin(private val activity: Activity) : MethodChannel.MethodCallHandler {
    companion object {
        private const val CHANNEL = "piliplus/mux_save"
        private const val REQUEST_PICK_DIRECTORY = 43172
        private const val PREFS = "piliplus_mux_save"
        private const val KEY_TREE_URI = "saf_tree_uri"
        private const val KEY_TREE_NAME = "saf_tree_name"
        private const val DOWNLOAD_SUBDIR = "PiliPlus"
        private const val COPY_BUFFER = 256 * 1024
    }

    private var channel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val canceledJobs: MutableSet<String> = Collections.synchronizedSet(HashSet())
    private var pendingPickResult: MethodChannel.Result? = null

    private class PublishCanceledException : Exception("canceled")

    private val prefs get() = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun register(messenger: BinaryMessenger) {
        val ch = MethodChannel(messenger, CHANNEL)
        ch.setMethodCallHandler(this)
        channel = ch
    }

    fun dispose() {
        pendingPickResult?.success(null)
        pendingPickResult = null
        ioExecutor.shutdownNow()
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getSdkInt" -> result.success(Build.VERSION.SDK_INT)
            "getFreeSpace" -> getFreeSpace(call.argument<String>("path"), result)
            "pickDirectory" -> pickDirectory(result)
            "checkTree" -> result.success(checkTree())
            "clearTree" -> {
                prefs.edit().remove(KEY_TREE_URI).remove(KEY_TREE_NAME).apply()
                result.success(null)
            }
            "cancelPublish" -> {
                call.argument<String>("jobId")?.let { canceledJobs.add(it) }
                result.success(null)
            }
            "publishToDownloads" -> publishToDownloads(call, result)
            "publishToTree" -> publishToTree(call, result)
            else -> result.notImplemented()
        }
    }

    // ---------------------------------------------------------------------
    // SAF 目录选择 / 授权
    // ---------------------------------------------------------------------

    private fun pickDirectory(result: MethodChannel.Result) {
        if (pendingPickResult != null) {
            result.error("busy", "目录选择器正在显示", null)
            return
        }
        pendingPickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
            )
        }
        try {
            activity.startActivityForResult(intent, REQUEST_PICK_DIRECTORY)
        } catch (e: Exception) {
            pendingPickResult = null
            result.error("saf_picker", e.message ?: "无法打开目录选择器", null)
        }
    }

    /** 返回 true 表示已消费该结果。 */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK_DIRECTORY) return false
        val result = pendingPickResult ?: return true
        pendingPickResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return true
        }
        try {
            val flags = (data?.flags ?: 0) and (
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
            activity.contentResolver.takePersistableUriPermission(
                uri,
                flags or Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
            val name = displayNameOf(treeDocumentUri(uri) ?: uri)
                ?: uri.lastPathSegment
                ?: "PiliPlus"
            prefs.edit()
                .putString(KEY_TREE_URI, uri.toString())
                .putString(KEY_TREE_NAME, name)
                .apply()
            result.success(mapOf("uri" to uri.toString(), "name" to name))
        } catch (e: SecurityException) {
            result.error("saf_permission", e.message ?: "无法持久化目录授权", null)
        } catch (e: Exception) {
            result.error("saf_picker", e.message ?: "目录选择失败", null)
        }
        return true
    }

    private fun hasPersistedWrite(uri: Uri): Boolean {
        return activity.contentResolver.persistedUriPermissions.any {
            it.uri == uri && it.isWritePermission
        }
    }

    private fun checkTree(): Map<String, Any> {
        val uriStr = prefs.getString(KEY_TREE_URI, null)
            ?: return mapOf("present" to false, "valid" to false)
        val uri = Uri.parse(uriStr)
        val valid = hasPersistedWrite(uri)
        return mapOf(
            "present" to true,
            "valid" to valid,
            "uri" to uriStr,
            "name" to (prefs.getString(KEY_TREE_NAME, "") ?: "")
        )
    }

    private fun treeDocumentUri(treeUri: Uri): Uri? {
        return try {
            val treeId = DocumentsContract.getTreeDocumentId(treeUri)
            DocumentsContract.buildDocumentUriUsingTree(treeUri, treeId)
        } catch (_: Exception) {
            null
        }
    }

    private fun displayNameOf(uri: Uri): String? {
        return try {
            activity.contentResolver.query(
                uri,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null, null, null
            )?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun findTreeChild(treeUri: Uri, parentDocId: String, displayName: String): Uri? {
        val childrenUri =
            DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        try {
            activity.contentResolver.query(
                childrenUri,
                arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME
                ),
                null, null, null
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    if (cursor.getString(1) == displayName) {
                        return DocumentsContract.buildDocumentUriUsingTree(
                            treeUri,
                            cursor.getString(0)
                        )
                    }
                }
            }
        } catch (_: Exception) {
        }
        return null
    }

    // ---------------------------------------------------------------------
    // 空间探测
    // ---------------------------------------------------------------------

    private fun getFreeSpace(path: String?, result: MethodChannel.Result) {
        ioExecutor.execute {
            val bytes: Long = try {
                val target = if (!path.isNullOrEmpty() && !path.startsWith("content://") && File(path).exists()) {
                    path
                } else {
                    Environment.getExternalStorageDirectory().absolutePath
                }
                val stat = StatFs(target)
                stat.availableBytes
            } catch (_: Exception) {
                -1L
            }
            mainHandler.post { result.success(bytes) }
        }
    }

    // ---------------------------------------------------------------------
    // 发布：MediaStore / 公共下载目录 / SAF
    // ---------------------------------------------------------------------

    private fun publishToDownloads(call: MethodCall, result: MethodChannel.Result) {
        val jobId = call.argument<String>("jobId") ?: ""
        val stagingPath = call.argument<String>("stagingPath") ?: ""
        val fileName = call.argument<String>("fileName") ?: ""
        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
        val conflictPolicy = call.argument<String>("conflictPolicy") ?: "rename"
        if (jobId.isEmpty() || stagingPath.isEmpty() || fileName.isEmpty()) {
            result.success(failed("missingName", "缺少保存参数"))
            return
        }
        ioExecutor.execute {
            val outcome: Map<String, Any> = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    publishToMediaStore(jobId, stagingPath, fileName, mimeType, conflictPolicy)
                } else {
                    publishToPublicDownloads(jobId, stagingPath, fileName, mimeType, conflictPolicy)
                }
            } catch (e: PublishCanceledException) {
                mapOf("status" to "canceled")
            } catch (e: Exception) {
                if (canceledJobs.contains(jobId)) {
                    mapOf("status" to "canceled")
                } else {
                    failed(errorCode(e), e.message ?: "保存失败")
                }
            } finally {
                canceledJobs.remove(jobId)
            }
            mainHandler.post { result.success(outcome) }
        }
    }

    private fun publishToMediaStore(
        jobId: String,
        stagingPath: String,
        fileName: String,
        mimeType: String,
        conflictPolicy: String
    ): Map<String, Any> {
        val resolver = activity.contentResolver
        val collection = MediaStore.Downloads.EXTERNAL_CONTENT_URI
        val relativePath = Environment.DIRECTORY_DOWNLOADS + "/" + DOWNLOAD_SUBDIR + "/"
        val resolved = resolveMediaStoreName(resolver, collection, relativePath, fileName, conflictPolicy)
            ?: return mapOf("status" to "skipped", "savedName" to fileName)
        if (resolved is Map<*, *>) return castMap(resolved)
        val displayName = resolved as String
        val staging = File(stagingPath)
        if (!staging.exists() || staging.length() <= 0) {
            return failed("sourceMissing", "暂存成品不存在或为空")
        }
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, displayName)
            put(MediaStore.Downloads.MIME_TYPE, mimeType)
            put(MediaStore.Downloads.RELATIVE_PATH, relativePath)
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = resolver.insert(collection, values)
            ?: return failed("publishFailed", "无法在系统下载目录创建文件")
        var success = false
        try {
            if (canceledJobs.contains(jobId)) throw PublishCanceledException()
            resolver.openOutputStream(uri, "w")?.use { output ->
                copyFile(staging, output, jobId)
            } ?: throw IOException("无法打开输出流")
            if (canceledJobs.contains(jobId)) throw PublishCanceledException()
            val done = ContentValues().apply {
                put(MediaStore.Downloads.IS_PENDING, 0)
            }
            resolver.update(uri, done, null, null)
            success = true
            return mapOf(
                "status" to "saved",
                "savedName" to displayName,
                "savedPath" to uri.toString()
            )
        } finally {
            if (!success) {
                try {
                    resolver.delete(uri, null, null)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun resolveMediaStoreName(
        resolver: android.content.ContentResolver,
        collection: Uri,
        relativePath: String,
        fileName: String,
        conflictPolicy: String
    ): Any? {
        fun find(name: String): Uri? {
            try {
                resolver.query(
                    collection,
                    arrayOf(MediaStore.Downloads._ID),
                    MediaStore.Downloads.RELATIVE_PATH + "=? AND " +
                        MediaStore.Downloads.DISPLAY_NAME + "=?",
                    arrayOf(relativePath, name),
                    null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        return ContentUris.withAppendedId(collection, cursor.getLong(0))
                    }
                }
            } catch (_: Exception) {
            }
            return null
        }

        val dot = fileName.lastIndexOf('.')
        val base = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot) else ""
        var name = fileName
        var existing = find(name)
        when (conflictPolicy) {
            "skip" -> if (existing != null) return null
            "overwrite" -> if (existing != null) {
                try {
                    if (resolver.delete(existing, null, null) <= 0) {
                        return failed("overwriteDenied", "系统不允许覆盖同名文件，请改用自动重命名")
                    }
                } catch (e: SecurityException) {
                    return failed("overwriteDenied", "系统不允许覆盖其他应用创建的同名文件，请改用自动重命名")
                } catch (e: Exception) {
                    return failed("overwriteDenied", "无法覆盖同名文件，请改用自动重命名")
                }
            }
            else -> {
                var index = 2
                while (existing != null) {
                    name = "$base ($index)$ext"
                    existing = find(name)
                    index++
                    if (index > 100000) return failed("publishFailed", "无法生成不重名文件")
                }
            }
        }
        return name
    }

    private fun publishToPublicDownloads(
        jobId: String,
        stagingPath: String,
        fileName: String,
        mimeType: String,
        conflictPolicy: String
    ): Map<String, Any> {
        val staging = File(stagingPath)
        if (!staging.exists() || staging.length() <= 0) {
            return failed("sourceMissing", "暂存成品不存在或为空")
        }
        @Suppress("DEPRECATION")
        val publicDownloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        val targetDir = File(publicDownloads, DOWNLOAD_SUBDIR)
        if (!targetDir.exists() && !targetDir.mkdirs()) {
            return failed("targetNotWritable", "无法创建公共下载目录")
        }
        val dot = fileName.lastIndexOf('.')
        val base = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot) else ""
        var displayName = fileName
        var target = File(targetDir, displayName)
        when (conflictPolicy) {
            "skip" -> if (target.exists()) return mapOf("status" to "skipped", "savedName" to displayName)
            "overwrite" -> if (target.exists()) {
                if (!target.delete()) {
                    return failed("overwriteDenied", "同名文件被占用或不允许覆盖，请改用自动重命名")
                }
            }
            else -> {
                var index = 2
                while (target.exists()) {
                    displayName = "$base ($index)$ext"
                    target = File(targetDir, displayName)
                    index++
                    if (index > 100000) return failed("publishFailed", "无法生成不重名文件")
                }
            }
        }
        val temp = File(targetDir, ".piliplus-$jobId.part")
        try {
            FileInputStream(staging).use { input ->
                FileOutputStream(temp).use { output ->
                    copyFile(input, output, jobId)
                }
            }
            if (canceledJobs.contains(jobId)) throw PublishCanceledException()
            if (target.exists() && conflictPolicy != "overwrite") {
                return failed("targetLocked", "目标文件已存在，请重试")
            }
            if (!temp.renameTo(target)) {
                return failed("targetLocked", "目标文件被占用或无法写入")
            }
            MediaScannerConnection.scanFile(
                activity,
                arrayOf(target.absolutePath),
                arrayOf(mimeType),
                null
            )
            return mapOf(
                "status" to "saved",
                "savedName" to displayName,
                "savedPath" to target.absolutePath
            )
        } finally {
            if (temp.exists()) {
                temp.delete()
            }
        }
    }

    private fun publishToTree(call: MethodCall, result: MethodChannel.Result) {
        val jobId = call.argument<String>("jobId") ?: ""
        val stagingPath = call.argument<String>("stagingPath") ?: ""
        val fileName = call.argument<String>("fileName") ?: ""
        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
        val conflictPolicy = call.argument<String>("conflictPolicy") ?: "rename"
        if (jobId.isEmpty() || stagingPath.isEmpty() || fileName.isEmpty()) {
            result.success(failed("missingName", "缺少保存参数"))
            return
        }
        ioExecutor.execute {
            val outcome: Map<String, Any> = try {
                publishIntoTree(jobId, stagingPath, fileName, mimeType, conflictPolicy)
            } catch (e: PublishCanceledException) {
                mapOf("status" to "canceled")
            } catch (e: SecurityException) {
                mapOf(
                    "status" to "needsPermission",
                    "code" to "safPermissionRevoked",
                    "message" to "目录授权已失效，请重新选择保存目录"
                )
            } catch (e: Exception) {
                if (canceledJobs.contains(jobId)) {
                    mapOf("status" to "canceled")
                } else {
                    failed(errorCode(e), e.message ?: "保存到所选目录失败")
                }
            } finally {
                canceledJobs.remove(jobId)
            }
            mainHandler.post { result.success(outcome) }
        }
    }

    private fun publishIntoTree(
        jobId: String,
        stagingPath: String,
        fileName: String,
        mimeType: String,
        conflictPolicy: String
    ): Map<String, Any> {
        val treeStr = prefs.getString(KEY_TREE_URI, null)
        if (treeStr.isNullOrEmpty()) {
            return needsPermission("safPermissionRevoked", "尚未选择保存目录")
        }
        val treeUri = Uri.parse(treeStr)
        if (!hasPersistedWrite(treeUri)) {
            return needsPermission("safPermissionRevoked", "目录授权已失效，请重新选择保存目录")
        }
        val staging = File(stagingPath)
        if (!staging.exists() || staging.length() <= 0) {
            return failed("sourceMissing", "暂存成品不存在或为空")
        }
        val treeDocUri = treeDocumentUri(treeUri)
            ?: return needsPermission("safPermissionRevoked", "所选目录无效，请重新选择")
        val parentDocId = try {
            DocumentsContract.getDocumentId(treeDocUri)
        } catch (_: Exception) {
            return needsPermission("safPermissionRevoked", "所选目录无效，请重新选择")
        }
        val dot = fileName.lastIndexOf('.')
        val base = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot) else ""
        var displayName = fileName
        var existing = findTreeChild(treeUri, parentDocId, displayName)
        when (conflictPolicy) {
            "skip" -> if (existing != null) return mapOf("status" to "skipped", "savedName" to displayName)
            "overwrite" -> if (existing != null) {
                try {
                    val deleted = DocumentsContract.deleteDocument(activity.contentResolver, existing)
                    if (!deleted) {
                        return failed("overwriteDenied", "无法覆盖所选目录中的同名文件，请改用自动重命名")
                    }
                } catch (e: Exception) {
                    return failed("overwriteDenied", "无法覆盖所选目录中的同名文件，请改用自动重命名")
                }
            }
            else -> {
                var index = 2
                while (existing != null) {
                    displayName = "$base ($index)$ext"
                    existing = findTreeChild(treeUri, parentDocId, displayName)
                    index++
                    if (index > 100000) return failed("publishFailed", "无法生成不重名文件")
                }
            }
        }
        val resolver = activity.contentResolver
        val tempName = ".piliplus-$jobId.part"
        val tempUri = try {
            DocumentsContract.createDocument(resolver, treeDocUri, "application/octet-stream", tempName)
        } catch (e: Exception) {
            null
        } ?: return failed("targetNotWritable", "无法在所选目录创建临时文件")
        var renamedUri: Uri? = null
        try {
            if (canceledJobs.contains(jobId)) throw PublishCanceledException()
            resolver.openOutputStream(tempUri, "w")?.use { output ->
                FileInputStream(staging).use { input ->
                    copyFile(input, output, jobId)
                }
            } ?: throw IOException("无法写入所选目录")
            if (canceledJobs.contains(jobId)) throw PublishCanceledException()
            val existingAfter = findTreeChild(treeUri, parentDocId, displayName)
            if (existingAfter != null) {
                if (conflictPolicy == "skip") {
                    return mapOf("status" to "skipped", "savedName" to displayName)
                }
                return failed("targetLocked", "目标文件已存在，请重试")
            }
            renamedUri = DocumentsContract.renameDocument(resolver, tempUri, displayName)
            if (renamedUri == null) {
                return failed("targetLocked", "目标文件无法重命名，请重试")
            }
            return mapOf(
                "status" to "saved",
                "savedName" to displayName,
                "savedPath" to renamedUri.toString()
            )
        } finally {
            if (renamedUri == null) {
                try {
                    DocumentsContract.deleteDocument(resolver, tempUri)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun copyFile(input: FileInputStream, output: OutputStream, jobId: String) {
        val buffer = ByteArray(COPY_BUFFER)
        while (true) {
            if (canceledJobs.contains(jobId)) throw PublishCanceledException()
            val read = input.read(buffer)
            if (read <= 0) break
            output.write(buffer, 0, read)
        }
        output.flush()
        if (canceledJobs.contains(jobId)) throw PublishCanceledException()
    }

    private fun copyFile(input: File, output: OutputStream, jobId: String) {
        FileInputStream(input).use { stream ->
            copyFile(stream, output, jobId)
        }
    }

    private fun errorCode(e: Exception): String {
        if (e is SecurityException) return "permissionDenied"
        val message = (e.message ?: "").lowercase()
        if (message.contains("no space") || message.contains("enospc") || message.contains("disk full")) {
            return "insufficientSpace"
        }
        return "publishFailed"
    }

    private fun failed(code: String, message: String): Map<String, Any> =
        mapOf("status" to "failed", "code" to code, "message" to message)

    private fun needsPermission(code: String, message: String): Map<String, Any> =
        mapOf(
            "status" to "needsPermission",
            "code" to code,
            "message" to message,
            "permanentlyDenied" to false
        )

    @Suppress("UNCHECKED_CAST")
    private fun castMap(map: Map<*, *>): Map<String, Any> =
        map.entries.associate { it.key.toString() to (it.value ?: "") }
}
