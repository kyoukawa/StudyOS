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
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.text.Normalizer
import java.util.concurrent.atomic.AtomicInteger

data class DriveSyncResult(
    val success: Boolean,
    val addedCount: Int = 0,
    val updatedCount: Int = 0,
    val skippedCount: Int = 0,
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
 * Google Drive API v3 只读同步骨架（零第三方 HTTP/JSON 依赖）。
 *
 * 与 iOS 端 `GoogleDriveSyncService` 对齐：
 * - 默认根目录 ID：`YOUR_ROOT_FOLDER_ID`（`StudyOS_Library`）
 * - 自动忽略目录：`99_待清理旧版`、`GoodNotes`、`00_StudyOS笔迹回传`、`tex源码`
 * - 仅拉取 PDF 文件进行离线缓存，按 `md5Checksum` + `modifiedTime` 做增量跳过
 * - OAuth 登录流程占位：回到电脑后可在 Google Cloud Console 配置 Android OAuth Client ID
 *   并接入 Credential Manager / AppAuth 获取 `drive.readonly` scope access token。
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
        const val MAX_CONCURRENT_DOWNLOADS = 3
        const val MAX_DOWNLOAD_RETRIES = 2
    }

    suspend fun syncReadOnly(onProgress: (String) -> Unit = {}): DriveSyncResult =
        withContext(Dispatchers.IO) {
            val token = authManager.getValidAccessToken().orEmpty().trim()
            if (token.isEmpty()) {
                return@withContext DriveSyncResult(
                    success = false,
                    message = "尚未登录 Google 账号。请在设置中点击「使用 Google 账号登录」，也可直接导入本地 PDF 阅读。"
                )
            }

            val rootFolderId = preferences.driveRootFolderId.first().trim()
                .ifEmpty { DriveSyncConfig.DEFAULT_ROOT_FOLDER_ID }

            try {
                onProgress("正在扫描 Google Drive 资料目录…")
                val remoteItems = collectRemotePdfItems(rootFolderId = rootFolderId, accessToken = token)

                val manifestJson = runCatching {
                    JSONObject(preferences.readCacheManifestJson())
                }.getOrDefault(JSONObject())
                val nextManifest = JSONObject()

                var added = 0
                var updated = 0
                var skipped = 0
                var failed = 0
                data class DownloadTask(
                    val item: RemotePdfItem,
                    val targetFile: java.io.File,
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

                    val cachedEntry = manifestJson.optJSONObject(item.relativePath)
                    val isUnchanged = targetFile.exists() &&
                        cachedEntry != null &&
                        cachedEntry.optString("fileId") == item.meta.id &&
                        cachedEntry.optString("md5") == (item.meta.md5Checksum ?: "") &&
                        cachedEntry.optString("modifiedTime") == (item.meta.modifiedTime ?: "")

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
                    val results = coroutineScope {
                        pendingDownloads.map { task ->
                            async(Dispatchers.IO) {
                                semaphore.withPermit {
                                    val ok = downloadFileWithRetry(task.item.meta.id, token, task.targetFile)
                                    val done = completedCount.incrementAndGet()
                                    onProgress("正在并发缓存 ($done/$totalPending)：${task.item.meta.name}")
                                    Pair(task, ok)
                                }
                            }
                        }.awaitAll()
                    }

                    for ((task, ok) in results) {
                        if (ok) {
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

                preferences.writeCacheManifestJson(nextManifest.toString())
                preferences.setDriveLastSyncAt(System.currentTimeMillis())

                DriveSyncResult(
                    success = failed == 0 || (added + updated + skipped) > 0,
                    addedCount = added,
                    updatedCount = updated,
                    skippedCount = skipped,
                    failedCount = failed,
                    message = "同步完成：新增 $added，更新 $updated，未变化 $skipped" +
                        if (failed > 0) "，失败 $failed" else ""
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

    private fun collectRemotePdfItems(
        rootFolderId: String,
        accessToken: String
    ): List<RemotePdfItem> {
        val result = mutableListOf<RemotePdfItem>()

        fun traverse(folderId: String, prefixSegments: List<String>, depth: Int) {
            if (depth > DriveSyncConfig.MAX_RECURSION_DEPTH) return
            val children = listChildren(folderId, accessToken)
            for (meta in children) {
                val normalizedName = Normalizer.normalize(meta.name, Normalizer.Form.NFC)
                if (meta.mimeType == FOLDER_MIME) {
                    if (normalizedName in DriveSyncConfig.EXCLUDED_FOLDER_NAMES) continue
                    traverse(meta.id, prefixSegments + normalizedName, depth + 1)
                } else if (
                    meta.mimeType == PDF_MIME ||
                    normalizedName.endsWith(".pdf", ignoreCase = true)
                ) {
                    val relPath = (prefixSegments + normalizedName).joinToString("/")
                    result += RemotePdfItem(relativePath = relPath, meta = meta)
                }
            }
        }

        traverse(rootFolderId, emptyList(), 0)
        return result
    }

    private fun listChildren(folderId: String, accessToken: String): List<RemoteFileMeta> {
        val files = mutableListOf<RemoteFileMeta>()
        var pageToken: String? = null
        val escapedId = folderId.replace("'", "\\'")
        val query = "'$escapedId' in parents and trashed = false"
        val fields = "nextPageToken,files(id,name,mimeType,md5Checksum,modifiedTime,size,parents)"

        do {
            val urlBuilder = StringBuilder(DriveSyncConfig.FILES_API_BASE)
                .append("?q=").append(URLEncoder.encode(query, "UTF-8"))
                .append("&pageSize=200")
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

    private suspend fun downloadFileWithRetry(fileId: String, accessToken: String, target: java.io.File): Boolean {
        for (attempt in 0..MAX_DOWNLOAD_RETRIES) {
            val status = downloadFile(fileId, accessToken, target)
            if (status == DownloadStatus.SUCCESS) return true
            if (status == DownloadStatus.PERMANENT_FAILURE || attempt == MAX_DOWNLOAD_RETRIES) return false
            delay(if (attempt == 0) 500L else 1_200L)
        }
        return false
    }

    private enum class DownloadStatus {
        SUCCESS,
        RETRYABLE_FAILURE,
        PERMANENT_FAILURE
    }

    private fun downloadFile(fileId: String, accessToken: String, target: java.io.File): DownloadStatus {
        target.parentFile?.mkdirs()
        val tempFile = java.io.File(target.parentFile, "${target.name}.tmp")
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
