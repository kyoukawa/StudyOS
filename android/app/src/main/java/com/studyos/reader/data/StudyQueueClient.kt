package com.studyos.reader.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

data class QueueItem(
    val id: Int,
    val position: Int,
    val title: String,
    val subject: String,
    val kind: String,
    val note: String,
    val sourceUrl: String,
    val drivePath: String,
    val driveFileId: String,
    val studyMode: String,
    val status: String,
    val createdAt: String
)

data class QueueHeadResponse(
    val ok: Boolean,
    val item: QueueItem? = null,
    val pendingCount: Int = 0,
    val doneCount: Int = 0,
    val authRequired: Boolean = false,
    val errorMessage: String? = null
)

data class QueueCreatePayload(
    val title: String,
    val subject: String = "通用",
    val kind: String = "图片",
    val note: String = "",
    val sourceUrl: String = "",
    val drivePath: String = "",
    val driveFileId: String = "",
    val studyMode: String = "blank_page"
)

data class QueueActionResult(
    val ok: Boolean,
    val item: QueueItem? = null,
    val nextItem: QueueItem? = null,
    val pendingCount: Int = 0,
    val doneCount: Int = 0,
    val errorMessage: String? = null
)

data class QueueOutboxEntry(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val subject: String,
    val kind: String,
    val note: String,
    val sourceUrl: String,
    val localPhotoPath: String? = null,
    val drivePath: String = "",
    val driveFileId: String = ""
)

/**
 * 轻量 VPS 先进先出学习队列客户端（零第三方网络依赖，支持 X-Queue-Token 与离线 Outbox 暂存）。
 */
class StudyQueueClient(
    private val context: Context,
    private val preferences: ReadingPreferences
) {
    private companion object {
        const val CONNECT_TIMEOUT_MS = 10_000
        const val READ_TIMEOUT_MS = 15_000
    }

    suspend fun loadCachedHead(): QueueHeadResponse? = withContext(Dispatchers.IO) {
        val raw = preferences.readQueueCachedHeadJson()
        if (raw.isBlank()) return@withContext null
        runCatching { parseHeadJson(JSONObject(raw)) }.getOrNull()
    }

    suspend fun fetchHead(): QueueHeadResponse = withContext(Dispatchers.IO) {
        val (baseUrl, token) = readConfig()
        val endpoint = "$baseUrl/api/head"
        var conn: HttpURLConnection? = null
        try {
            conn = openConnection(endpoint, "GET", token)
            val code = conn.responseCode
            val body = readBody(conn)
            if (code !in 200..299) {
                return@withContext QueueHeadResponse(
                    ok = false,
                    errorMessage = parseError(body, code)
                )
            }
            val json = JSONObject(body)
            preferences.writeQueueCachedHeadJson(body)
            parseHeadJson(json)
        } catch (e: Exception) {
            QueueHeadResponse(
                ok = false,
                errorMessage = "队列连接失败：${e.message ?: "网络异常"}"
            )
        } finally {
            conn?.disconnect()
        }
    }

    suspend fun enqueueItem(payload: QueueCreatePayload): QueueActionResult = withContext(Dispatchers.IO) {
        val (baseUrl, token) = readConfig()
        val bodyJson = JSONObject().apply {
            put("title", payload.title)
            put("subject", payload.subject)
            put("kind", payload.kind)
            put("note", payload.note)
            put("source_url", payload.sourceUrl)
            put("drive_path", payload.drivePath)
            put("drive_file_id", payload.driveFileId)
            put("study_mode", payload.studyMode)
        }.toString()
        postAction("$baseUrl/api/items", bodyJson, token)
    }

    suspend fun markDone(itemId: Int): QueueActionResult = withContext(Dispatchers.IO) {
        val (baseUrl, token) = readConfig()
        postAction("$baseUrl/api/items/$itemId/done", "{}", token)
    }

    suspend fun deferItem(itemId: Int): QueueActionResult = withContext(Dispatchers.IO) {
        val (baseUrl, token) = readConfig()
        postAction("$baseUrl/api/items/$itemId/defer", "{}", token)
    }

    suspend fun readOutbox(): List<QueueOutboxEntry> = withContext(Dispatchers.IO) {
        val raw = preferences.readQueueOutboxJson()
        runCatching {
            val arr = JSONArray(raw)
            buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    add(
                        QueueOutboxEntry(
                            id = o.optString("id", UUID.randomUUID().toString()),
                            title = o.optString("title"),
                            subject = o.optString("subject", "通用"),
                            kind = o.optString("kind", "图片"),
                            note = o.optString("note"),
                            sourceUrl = o.optString("source_url"),
                            localPhotoPath = o.optString("local_photo_path").takeIf { it.isNotBlank() },
                            drivePath = o.optString("drive_path"),
                            driveFileId = o.optString("drive_file_id")
                        )
                    )
                }
            }
        }.getOrDefault(emptyList())
    }

    suspend fun writeOutbox(entries: List<QueueOutboxEntry>) = withContext(Dispatchers.IO) {
        val arr = JSONArray()
        for (e in entries) {
            arr.put(
                JSONObject().apply {
                    put("id", e.id)
                    put("title", e.title)
                    put("subject", e.subject)
                    put("kind", e.kind)
                    put("note", e.note)
                    put("source_url", e.sourceUrl)
                    put("local_photo_path", e.localPhotoPath.orEmpty())
                    put("drive_path", e.drivePath)
                    put("drive_file_id", e.driveFileId)
                }
            )
        }
        preferences.writeQueueOutboxJson(arr.toString())
    }

    fun outboxDirectory(): File {
        return File(context.filesDir, "queue_outbox").apply { mkdirs() }
    }

    /**
     * 将任意相册/相机 Uri 压缩为清晰且体积适中的 JPEG（默认长边 <= 2048px，质量 86）。
     */
    suspend fun compressImageToJpeg(
        sourceUri: Uri,
        destFile: File,
        maxEdgePx: Int = 2048,
        quality: Int = 86
    ): Boolean = withContext(Dispatchers.IO) {
        runCatching {
            destFile.parentFile?.mkdirs()
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            context.contentResolver.openInputStream(sourceUri)?.use {
                BitmapFactory.decodeStream(it, null, bounds)
            } ?: return@runCatching false

            val rawW = bounds.outWidth
            val rawH = bounds.outHeight
            if (rawW <= 0 || rawH <= 0) return@runCatching false

            var sampleSize = 1
            while (maxOf(rawW / sampleSize, rawH / sampleSize) > maxEdgePx * 2) {
                sampleSize *= 2
            }

            val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
            val decoded = context.contentResolver.openInputStream(sourceUri)?.use {
                BitmapFactory.decodeStream(it, null, decodeOpts)
            } ?: return@runCatching false

            val longest = maxOf(decoded.width, decoded.height)
            val scaled = if (longest > maxEdgePx) {
                val ratio = maxEdgePx.toFloat() / longest.toFloat()
                val targetW = (decoded.width * ratio).toInt().coerceAtLeast(1)
                val targetH = (decoded.height * ratio).toInt().coerceAtLeast(1)
                Bitmap.createScaledBitmap(decoded, targetW, targetH, true).also {
                    if (it !== decoded) decoded.recycle()
                }
            } else {
                decoded
            }

            try {
                FileOutputStream(destFile).use { out ->
                    scaled.compress(Bitmap.CompressFormat.JPEG, quality, out)
                }
            } finally {
                scaled.recycle()
            }
            destFile.exists() && destFile.length() > 0L
        }.getOrDefault(false)
    }

    private suspend fun readConfig(): Pair<String, String> {
        val baseUrl = preferences.queueBaseUrl.first().trim().trimEnd('/')
        val token = preferences.queueAccessToken.first().trim()
        return baseUrl to token
    }

    private fun openConnection(urlString: String, method: String, token: String): HttpURLConnection {
        return (URL(urlString).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = CONNECT_TIMEOUT_MS
            readTimeout = READ_TIMEOUT_MS
            setRequestProperty("Accept", "application/json")
            if (token.isNotEmpty()) {
                setRequestProperty("X-Queue-Token", token)
            }
        }
    }

    private fun postAction(endpoint: String, bodyJson: String, token: String): QueueActionResult {
        var conn: HttpURLConnection? = null
        return try {
            val bytes = bodyJson.toByteArray(Charsets.UTF_8)
            conn = openConnection(endpoint, "POST", token).apply {
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=UTF-8")
                setFixedLengthStreamingMode(bytes.size)
            }
            conn.outputStream.use { it.write(bytes) }
            val code = conn.responseCode
            val body = readBody(conn)
            if (code !in 200..299) {
                return QueueActionResult(
                    ok = false,
                    errorMessage = parseError(body, code)
                )
            }
            val json = JSONObject(body)
            QueueActionResult(
                ok = true,
                item = json.optJSONObject("item")?.let(::parseItem),
                nextItem = json.optJSONObject("next_item")?.let(::parseItem),
                pendingCount = json.optInt("pending_count", 0),
                doneCount = json.optInt("done_count", 0)
            )
        } catch (e: Exception) {
            QueueActionResult(
                ok = false,
                errorMessage = "队列请求失败：${e.message ?: "网络异常"}"
            )
        } finally {
            conn?.disconnect()
        }
    }

    private fun readBody(conn: HttpURLConnection): String {
        val stream = if (conn.responseCode in 200..299) conn.inputStream else conn.errorStream
        return stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
    }

    private fun parseHeadJson(json: JSONObject): QueueHeadResponse {
        return QueueHeadResponse(
            ok = true,
            item = json.optJSONObject("item")?.let(::parseItem),
            pendingCount = json.optInt("pending_count", 0),
            doneCount = json.optInt("done_count", 0),
            authRequired = json.optBoolean("auth_required", false)
        )
    }

    private fun parseItem(o: JSONObject): QueueItem {
        return QueueItem(
            id = o.optInt("id"),
            position = o.optInt("position", 0),
            title = o.optString("title"),
            subject = o.optString("subject", "通用"),
            kind = o.optString("kind", "链接"),
            note = o.optString("note"),
            sourceUrl = o.optString("source_url"),
            drivePath = o.optString("drive_path"),
            driveFileId = o.optString("drive_file_id"),
            studyMode = o.optString("study_mode", "blank_page"),
            status = o.optString("status", "pending"),
            createdAt = o.optString("created_at")
        )
    }

    private fun parseError(body: String, code: Int): String {
        if (code == 401) return "写入口令无效（401），请在设置中检查 Access Token。"
        val parsed = runCatching { JSONObject(body).optString("error") }.getOrDefault("")
        return parsed.ifBlank { "队列服务错误（HTTP $code）" }
    }
}
