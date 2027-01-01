package com.studyos.reader.data

import android.content.Context
import com.studyos.reader.model.DriveSyncConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.text.Normalizer
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

data class DriveUploadResult(
    val success: Boolean,
    val fileId: String = "",
    val drivePath: String = "",
    val webViewLink: String = "",
    val message: String = ""
)

data class DriveSyncResult(
    val success: Boolean,
    val addedCount: Int = 0,
    val updatedCount: Int = 0,
    val skippedCount: Int = 0,
    val removedCount: Int = 0,
    val failedCount: Int = 0,
    val message: String
)

private data class RemoteFileMeta(
    val id: String,
    val name: String,
    val mimeType: String,
    val md5Checksum: String?,
    val modifiedTime: String?,
    val size: Long,
    val parents: List<String>
)

private data class RemotePdfItem(
    val relativePath: String,
    val meta: RemoteFileMeta
)

/**
 * Google Drive API v3 只读同步仓库：
 * - 单次扁平批量查询 + 内存建树（与 iOS 端一致，大幅降低网络往返）
 * - 5 路并发下载 + UUID 临时文件原子替换
 * - 401 自动刷新 Token 单次重试 + 失效旧缓存安全清理
 */
class GoogleDriveSyncRepository(
    @Suppress("unused") private val context: Context,
    private val libraryStore: LocalLibraryStore,
    private val preferences: ReadingPreferences,
    private val authManager: GoogleDriveAuthManager
) {
    private companion object {
        const val FOLDER_MIME = "application/vnd.google-apps.folder"
        const val PDF_MIME = "application/pdf"
        const val CONNECT_TIMEOUT_MS = 20_000
        const val READ_TIMEOUT_MS = 60_000
        const val MAX_CONCURRENT_DOWNLOADS = 5
        const val MAX_DOWNLOAD_RETRIES = 2
    }

    suspend fun syncReadOnly(onProgress: (String) -> Unit = {}): DriveSyncResult =
        withContext(Dispatchers.IO) {
            var token = authManager.getValidAccessToken().orEmpty().trim()
            if (token.isEmpty()) {
                return@withContext DriveSyncResult(
                    success = false,
                    message = "尚未登录 Google 账号。请在设置中点击「使用 Google 账号登录」，也可直接导入本地 PDF 阅读。"
                )
            }

            val rootFolderId = preferences.driveRootFolderId.first().trim()
                .ifEmpty { DriveSyncConfig.DEFAULT_ROOT_FOLDER_ID }

            try {
                onProgress("正在快速扫描 Google Drive 资料目录…")
                val remoteItems = try {
                    collectRemotePdfItemsFlat(rootFolderId = rootFolderId, accessToken = token)
                } catch (e: HttpStatusException) {
                    if (e.code == 401) {
                        val refreshed = authManager.forceRefreshAccessToken().orEmpty().trim()
                        if (refreshed.isEmpty()) throw e
                        token = refreshed
                        collectRemotePdfItemsFlat(rootFolderId = rootFolderId, accessToken = token)
                    } else {
                        throw e
                    }
                }

                val manifestJson = runCatching {
                    JSONObject(preferences.readCacheManifestJson())
                }.getOrDefault(JSONObject())
                val nextManifest = JSONObject()
                val seenPaths = mutableSetOf<String>()

                var added = 0
                var updated = 0
                var skipped = 0
                var removed = 0
                var failed = 0

                data class DownloadTask(
                    val item: RemotePdfItem,
                    val targetFile: File,
                    val cachedEntry: JSONObject?,
                    val existed: Boolean
                )
                val pendingDownloads = mutableListOf<DownloadTask>()

                for (item in remoteItems) {
                    val targetFile = libraryStore.resolveSafeDriveCacheFile(item.relativePath)
                    if (targetFile == null) {
                        failed++
                        continue
                    }
                    seenPaths += item.relativePath

                    val cachedEntry = manifestJson.optJSONObject(item.relativePath)
                    val isUnchanged = targetFile.exists() &&
                        cachedEntry != null &&
                        cachedEntry.optString("fileId") == item.meta.id &&
                        cachedEntry.optString("md5") == (item.meta.md5Checksum ?: "") &&
                        cachedEntry.optString("modifiedTime") == (item.meta.modifiedTime ?: "") &&
                        (item.meta.size <= 0L || targetFile.length() == item.meta.size)

                    if (isUnchanged) {
                        nextManifest.put(item.relativePath, cachedEntry)
                        skipped++
                        continue
                    }

                    pendingDownloads += DownloadTask(
                        item = item,
                        targetFile = targetFile,
                        cachedEntry = cachedEntry,
                        existed = targetFile.exists()
                    )
                }

                if (pendingDownloads.isNotEmpty()) {
                    val semaphore = Semaphore(MAX_CONCURRENT_DOWNLOADS)
                    val completedCount = AtomicInteger(0)
                    val totalPending = pendingDownloads.size
                    val tokenSnapshot = token
                    val results = coroutineScope {
                        pendingDownloads.map { task ->
                            async(Dispatchers.IO) {
                                semaphore.withPermit {
                                    val status = downloadFileWithRetry(task.item.meta.id, tokenSnapshot, task.targetFile)
                                    val done = completedCount.incrementAndGet()
                                    onProgress("正在并发缓存 ($done/$totalPending)：${task.item.meta.name}")
                                    Pair(task, status)
                                }
                            }
                        }.awaitAll()
                    }

                    for ((task, status) in results) {
                        if (status == DownloadStatus.SUCCESS) {
                            nextManifest.put(
                                task.item.relativePath,
                                JSONObject().apply {
                                    put("fileId", task.item.meta.id)
                                    put("md5", task.item.meta.md5Checksum ?: "")
                                    put("modifiedTime", task.item.meta.modifiedTime ?: "")
                                    put("size", task.item.meta.size)
                                }
                            )
                            if (task.existed) updated++ else added++
                        } else {
                            failed++
                            if (task.cachedEntry != null) {
                                nextManifest.put(task.item.relativePath, task.cachedEntry)
                            }
                        }
                    }
                }

                // Safely prune deleted remote PDFs strictly inside driveCacheRoot
                val keysIter = manifestJson.keys()
                while (keysIter.hasNext()) {
                    val staleRelPath = keysIter.next()
                    if (staleRelPath in seenPaths) continue
                    val staleFile = libraryStore.resolveSafeDriveCacheFile(staleRelPath)
                    if (staleFile != null && staleFile.exists() && staleFile.extension.equals("pdf", ignoreCase = true)) {
                        if (staleFile.delete()) removed++
                    }
                }

                preferences.writeCacheManifestJson(nextManifest.toString())
                preferences.setDriveLastSyncAt(System.currentTimeMillis())

                DriveSyncResult(
                    success = failed == 0 || (added + updated + skipped) > 0,
                    addedCount = added,
                    updatedCount = updated,
                    skippedCount = skipped,
                    removedCount = removed,
                    failedCount = failed,
                    message = buildString {
                        append("同步完成：新增 $added，更新 $updated，未变化 $skipped")
                        if (removed > 0) append("，清理 $removed")
                        if (failed > 0) append("，失败 $failed")
                    }
                )
            } catch (e: HttpStatusException) {
                val hint = when (e.code) {
                    401 -> "授权已过期或无效（HTTP 401），请重新登录 Google Drive。"
                    403 -> "无权限访问资料库目录（HTTP 403）。"
                    404 -> "未找到资料库文件夹 ID（HTTP 404）。"
                    else -> "Google Drive 接口错误（HTTP ${e.code}）。"
                }
                DriveSyncResult(success = false, message = hint)
            } catch (e: Exception) {
                DriveSyncResult(success = false, message = "同步失败：${e.message ?: "网络异常"}")
            }
        }

    /**
     * 单次扁平批量查询所有文件夹与 PDF，并在内存中从 rootFolderId 重建目录树。
     */
    private fun collectRemotePdfItemsFlat(
        rootFolderId: String,
        accessToken: String
    ): List<RemotePdfItem> {
        val query = "trashed = false and (mimeType = '$FOLDER_MIME' or mimeType = '$PDF_MIME' or name contains '.pdf')"
        val allEntries = listFilesByQuery(query, accessToken)

        val childrenByParent = HashMap<String, MutableList<RemoteFileMeta>>(128)
        for (meta in allEntries) {
            for (parentId in meta.parents) {
                childrenByParent.getOrPut(parentId) { mutableListOf() }.add(meta)
            }
        }

        val result = mutableListOf<RemotePdfItem>()
        val visited = mutableSetOf(rootFolderId)

        fun walk(folderId: String, prefixSegments: List<String>, depth: Int) {
            if (depth > DriveSyncConfig.MAX_RECURSION_DEPTH) return
            val children = childrenByParent[folderId] ?: return
            for (meta in children) {
                val normalizedName = Normalizer.normalize(meta.name, Normalizer.Form.NFC)
                if (normalizedName.startsWith(".")) continue
                if (meta.mimeType == FOLDER_MIME) {
                    if (normalizedName in DriveSyncConfig.EXCLUDED_FOLDER_NAMES) continue
                    if (!visited.add(meta.id)) continue
                    walk(meta.id, prefixSegments + normalizedName, depth + 1)
                } else if (
                    meta.mimeType == PDF_MIME ||
                    normalizedName.endsWith(".pdf", ignoreCase = true)
                ) {
                    val relPath = (prefixSegments + normalizedName).joinToString("/")
                    result += RemotePdfItem(relativePath = relPath, meta = meta)
                }
            }
        }

        walk(rootFolderId, emptyList(), 0)
        return result
    }

    private fun listFilesByQuery(query: String, accessToken: String): List<RemoteFileMeta> {
        val files = mutableListOf<RemoteFileMeta>()
        var pageToken: String? = null
        val fields = "nextPageToken,files(id,name,mimeType,md5Checksum,modifiedTime,size,parents)"

        do {
            val urlBuilder = StringBuilder(DriveSyncConfig.FILES_API_BASE)
                .append("?q=").append(URLEncoder.encode(query, "UTF-8"))
                .append("&pageSize=1000")
                .append("&supportsAllDrives=true&includeItemsFromAllDrives=true")
                .append("&fields=").append(URLEncoder.encode(fields, "UTF-8"))
            if (!pageToken.isNullOrBlank()) {
                urlBuilder.append("&pageToken=").append(URLEncoder.encode(pageToken, "UTF-8"))
            }

            val body = httpGetString(urlBuilder.toString(), accessToken)
            val json = JSONObject(body)
            val array = json.optJSONArray("files")
            if (array != null) {
                for (i in 0 until array.length()) {
                    val obj = array.getJSONObject(i)
                    val parentsArr = obj.optJSONArray("parents")
                    val parents = buildList {
                        if (parentsArr != null) {
                            for (p in 0 until parentsArr.length()) add(parentsArr.getString(p))
                        }
                    }
                    files += RemoteFileMeta(
                        id = obj.getString("id"),
                        name = obj.getString("name"),
                        mimeType = obj.optString("mimeType", ""),
                        md5Checksum = obj.optString("md5Checksum").takeIf { it.isNotBlank() },
                        modifiedTime = obj.optString("modifiedTime").takeIf { it.isNotBlank() },
                        size = obj.optString("size", "0").toLongOrNull() ?: 0L,
                        parents = parents
                    )
                }
            }
            pageToken = json.optString("nextPageToken").takeIf { it.isNotBlank() }
        } while (pageToken != null)

        return files
    }

    private suspend fun downloadFileWithRetry(fileId: String, accessToken: String, target: File): DownloadStatus {
        for (attempt in 0..MAX_DOWNLOAD_RETRIES) {
            val status = downloadFile(fileId, accessToken, target)
            if (status == DownloadStatus.SUCCESS || status == DownloadStatus.PERMANENT_FAILURE || attempt == MAX_DOWNLOAD_RETRIES) {
                return status
            }
            delay(if (attempt == 0) 500L else 1_200L)
        }
        return DownloadStatus.PERMANENT_FAILURE
    }

    private enum class DownloadStatus {
        SUCCESS,
        RETRYABLE_FAILURE,
        PERMANENT_FAILURE
    }

    private fun downloadFile(fileId: String, accessToken: String, target: File): DownloadStatus {
        target.parentFile?.mkdirs()
        val tempFile = File(target.parentFile, ".${target.name}.${UUID.randomUUID()}.part")
        val endpoint = "${DriveSyncConfig.FILES_API_BASE}/${URLEncoder.encode(fileId, "UTF-8")}?alt=media"
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Authorization", "Bearer $accessToken")
            }
            val code = conn.responseCode
            if (code !in 200..299) {
                tempFile.delete()
                return if (code == 429 || code in 500..599) {
                    DownloadStatus.RETRYABLE_FAILURE
                } else {
                    DownloadStatus.PERMANENT_FAILURE
                }
            }
            conn.inputStream.use { input ->
                FileOutputStream(tempFile).use { output ->
                    input.copyTo(output)
                }
            }
            if (target.exists()) target.delete()
            if (tempFile.renameTo(target)) DownloadStatus.SUCCESS else DownloadStatus.RETRYABLE_FAILURE
        } catch (_: Exception) {
            tempFile.delete()
            DownloadStatus.RETRYABLE_FAILURE
        } finally {
            conn?.disconnect()
        }
    }

    /**
     * 将手机拍摄的 JPEG 原件上传到 Google Drive 资料库对应学科目录，并返回 Drive File ID 与相对路径。
     */
    suspend fun uploadQueuePhoto(
        photoFile: File,
        subject: String,
        title: String
    ): DriveUploadResult = withContext(Dispatchers.IO) {
        if (!photoFile.exists() || photoFile.length() <= 0L) {
            return@withContext DriveUploadResult(success = false, message = "本地照片文件无效或为空。")
        }

        var token = authManager.getValidAccessToken().orEmpty().trim()
        if (token.isEmpty()) {
            return@withContext DriveUploadResult(
                success = false,
                message = "尚未登录 Google Drive，请先在设置页登录。"
            )
        }

        val rootFolderId = preferences.driveRootFolderId.first().trim()
            .ifEmpty { DriveSyncConfig.DEFAULT_ROOT_FOLDER_ID }
        if (rootFolderId == DriveSyncConfig.DEFAULT_ROOT_FOLDER_ID) {
            return@withContext DriveUploadResult(
                success = false,
                message = "请先在设置 → 高级设置中填写 Google Drive 根目录 Folder ID。"
            )
        }

        val folderName = subjectToDriveFolder(subject)
        val timestamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val safeTitle = sanitizeFileStem(title.ifBlank { "${subject}拍照" })
        val remoteFileName = "${timestamp}_${safeTitle}.jpg"

        suspend fun attempt(currentToken: String): DriveUploadResult {
            val targetFolderId = findOrCreateSubfolder(rootFolderId, folderName, currentToken)
                ?: return DriveUploadResult(success = false, message = "无法在 Drive 中定位或创建目录「$folderName」。")
            val uploaded = uploadMultipartJpeg(
                file = photoFile,
                fileName = remoteFileName,
                parentFolderId = targetFolderId,
                accessToken = currentToken
            )
            val id = uploaded.optString("id")
            if (id.isBlank()) {
                return DriveUploadResult(success = false, message = "Drive 上传返回缺少文件 ID。")
            }
            val webLink = uploaded.optString("webViewLink")
                .ifBlank { "https://drive.google.com/file/d/$id/view" }
            return DriveUploadResult(
                success = true,
                fileId = id,
                drivePath = "$folderName/$remoteFileName",
                webViewLink = webLink,
                message = "已上传至 $folderName/$remoteFileName"
            )
        }

        return@withContext try {
            try {
                attempt(token)
            } catch (e: HttpStatusException) {
                if (e.code == 401) {
                    val refreshed = authManager.forceRefreshAccessToken().orEmpty().trim()
                    if (refreshed.isEmpty()) throw e
                    token = refreshed
                    attempt(token)
                } else {
                    throw e
                }
            }
        } catch (e: HttpStatusException) {
            val hint = when (e.code) {
                401 -> "Google 授权已过期（401），请重新登录。"
                403 -> "缺少 Drive 写入权限（403），请在设置中重新授权登录。"
                404 -> "未找到资料库根目录 ID（404）。"
                else -> "Drive 上传失败（HTTP ${e.code}）。"
            }
            DriveUploadResult(success = false, message = hint)
        } catch (e: Exception) {
            DriveUploadResult(success = false, message = "Drive 上传失败：${e.message ?: "网络异常"}")
        }
    }

    private fun subjectToDriveFolder(subject: String): String {
        return when {
            subject.contains("语文") -> "01_语文"
            subject.contains("数学") -> "02_数学"
            subject.contains("英语") -> "03_英语"
            subject.contains("物理") -> "04_物理"
            subject.contains("化学") -> "05_化学"
            subject.contains("地理") -> "06_地理"
            else -> DriveSyncConfig.QUEUE_INBOX_FOLDER
        }
    }

    private fun sanitizeFileStem(raw: String): String {
        val cleaned = raw.trim()
            .replace(Regex("""[\\/:*?"<>|\r\n\t]+"""), "_")
            .replace(Regex("""\s+"""), "_")
            .trim('_')
        return cleaned.take(40).ifBlank { "photo" }
    }

    private fun findOrCreateSubfolder(
        parentFolderId: String,
        folderName: String,
        accessToken: String
    ): String? {
        val escapedName = folderName.replace("'", "\\'")
        val query = "trashed = false and mimeType = '$FOLDER_MIME' and name = '$escapedName' and '$parentFolderId' in parents"
        val existing = listFilesByQuery(query, accessToken)
        if (existing.isNotEmpty()) return existing.first().id

        val meta = JSONObject().apply {
            put("name", folderName)
            put("mimeType", FOLDER_MIME)
            put("parents", org.json.JSONArray().put(parentFolderId))
        }
        val created = httpPostJson(
            urlString = "${DriveSyncConfig.FILES_API_BASE}?fields=id,name",
            jsonBody = meta.toString(),
            accessToken = accessToken
        )
        return created.optString("id").takeIf { it.isNotBlank() }
    }

    private fun uploadMultipartJpeg(
        file: File,
        fileName: String,
        parentFolderId: String,
        accessToken: String
    ): JSONObject {
        val boundary = "studyos-${UUID.randomUUID()}"
        val metaJson = JSONObject().apply {
            put("name", fileName)
            put("mimeType", "image/jpeg")
            put("parents", org.json.JSONArray().put(parentFolderId))
        }.toString()

        val headBytes = buildString {
            append("--$boundary\r\n")
            append("Content-Type: application/json; charset=UTF-8\r\n\r\n")
            append(metaJson)
            append("\r\n--$boundary\r\n")
            append("Content-Type: image/jpeg\r\n\r\n")
        }.toByteArray(Charsets.UTF_8)
        val tailBytes = "\r\n--$boundary--\r\n".toByteArray(Charsets.UTF_8)
        val totalLength = headBytes.size.toLong() + file.length() + tailBytes.size.toLong()

        val endpoint = "${DriveSyncConfig.UPLOAD_API_BASE}?uploadType=multipart&fields=id,name,webViewLink"
        var conn: HttpURLConnection? = null
        try {
            conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Authorization", "Bearer $accessToken")
                setRequestProperty("Content-Type", "multipart/related; boundary=$boundary")
                setRequestProperty("Accept", "application/json")
                setFixedLengthStreamingMode(totalLength)
            }
            conn.outputStream.use { out ->
                out.write(headBytes)
                file.inputStream().use { input -> input.copyTo(out) }
                out.write(tailBytes)
            }
            val code = conn.responseCode
            if (code !in 200..299) {
                throw HttpStatusException(code)
            }
            val text = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            return JSONObject(text)
        } finally {
            conn?.disconnect()
        }
    }

    private fun httpPostJson(urlString: String, jsonBody: String, accessToken: String): JSONObject {
        var conn: HttpURLConnection? = null
        try {
            val bytes = jsonBody.toByteArray(Charsets.UTF_8)
            conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Authorization", "Bearer $accessToken")
                setRequestProperty("Content-Type", "application/json; charset=UTF-8")
                setRequestProperty("Accept", "application/json")
                setFixedLengthStreamingMode(bytes.size)
            }
            conn.outputStream.use { it.write(bytes) }
            val code = conn.responseCode
            if (code !in 200..299) {
                throw HttpStatusException(code)
            }
            val text = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            return JSONObject(text)
        } finally {
            conn?.disconnect()
        }
    }

    private fun httpGetString(urlString: String, accessToken: String): String {
        var conn: HttpURLConnection? = null
        try {
            conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Authorization", "Bearer $accessToken")
                setRequestProperty("Accept", "application/json")
            }
            val code = conn.responseCode
            if (code !in 200..299) {
                throw HttpStatusException(code)
            }
            return conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
        } finally {
            conn?.disconnect()
        }
    }

    private class HttpStatusException(val code: Int) : Exception("HTTP $code")
}
