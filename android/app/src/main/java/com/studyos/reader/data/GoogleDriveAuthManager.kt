package com.studyos.reader.data

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Base64
import androidx.activity.result.IntentSenderRequest
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.api.Scope
import com.studyos.reader.model.DriveSyncConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom

data class OAuthResult(
    val success: Boolean,
    val message: String,
    val email: String? = null
)

/**
 * Google Drive 只读授权管理器：
 * 1. 优先使用 Google Play Services `Identity.getAuthorizationClient`（一键弹出系统原生 Google 账号选择与授权，无需手动填写 Token）
 * 2. 若设备无 GMS（部分国产 ROM），自动回退到系统浏览器 OAuth 2.0 + PKCE (S256)
 *
 * 权限收敛为只读：`https://www.googleapis.com/auth/drive.readonly`
 */
class GoogleDriveAuthManager(
    private val context: Context,
    private val preferences: ReadingPreferences
) {
    companion object {
        const val REDIRECT_URI = "com.studyos.reader:/oauth2redirect/google"
        private const val AUTH_ENDPOINT = "https://accounts.google.com/o/oauth2/v2/auth"
        private const val TOKEN_ENDPOINT = "https://oauth2.googleapis.com/token"
        private const val ABOUT_ENDPOINT = "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress,displayName)"
        private const val CONNECT_TIMEOUT_MS = 15_000
        private const val READ_TIMEOUT_MS = 20_000
    }

    fun isPlayServicesAvailable(): Boolean {
        return runCatching {
            GoogleApiAvailability.getInstance()
                .isGooglePlayServicesAvailable(context) == ConnectionResult.SUCCESS
        }.getOrDefault(false)
    }

    /**
     * 启动 Google Play Services 原生「使用 Google 账号登录」与 Drive 只读授权。
     */
    fun startGoogleSignIn(
        activity: Activity,
        onNeedsResolution: (IntentSenderRequest) -> Unit,
        onResult: (OAuthResult, accessToken: String?) -> Unit
    ) {
        val request = AuthorizationRequest.builder()
            .setRequestedScopes(DriveSyncConfig.SYNC_SCOPES.map { Scope(it) })
            .build()

        Identity.getAuthorizationClient(activity)
            .authorize(request)
            .addOnSuccessListener { result ->
                if (result.hasResolution()) {
                    val pendingIntent = result.pendingIntent
                    if (pendingIntent != null) {
                        onNeedsResolution(
                            IntentSenderRequest.Builder(pendingIntent.intentSender).build()
                        )
                    } else {
                        onResult(OAuthResult(false, "未能打开 Google 授权界面，请重试。"), null)
                    }
                } else {
                    val token = result.accessToken
                    if (!token.isNullOrBlank()) {
                        onResult(OAuthResult(true, "正在获取账号信息…"), token)
                    } else {
                        onResult(OAuthResult(false, "未获取到 Google Drive 访问令牌。"), null)
                    }
                }
            }
            .addOnFailureListener { err ->
                onResult(
                    OAuthResult(
                        success = false,
                        message = "Google 授权失败：${err.localizedMessage ?: "请确认已在 Google Cloud 配置该应用的 Android OAuth Client ID（包名 + SHA-1）"}"
                    ),
                    null
                )
            }
    }

    /**
     * 解析 GMS 授权弹窗返回结果并持久化会话。
     */
    suspend fun handleGoogleSignInIntent(
        activity: Activity,
        data: Intent?
    ): OAuthResult = withContext(Dispatchers.IO) {
        if (data == null) {
            return@withContext OAuthResult(false, "已取消 Google 账号登录。")
        }
        return@withContext try {
            val authResult = Identity.getAuthorizationClient(activity)
                .getAuthorizationResultFromIntent(data)
            val token = authResult.accessToken
            if (token.isNullOrBlank()) {
                OAuthResult(false, "未获取到 Google Drive 授权令牌。")
            } else {
                persistGoogleAccessToken(token)
            }
        } catch (e: Exception) {
            OAuthResult(false, "授权返回解析失败：${e.localizedMessage ?: "未知错误"}")
        }
    }

    /**
     * 保存 GMS 返回的 access token 并查询当前登录邮箱。
     */
    suspend fun persistGoogleAccessToken(accessToken: String): OAuthResult =
        withContext(Dispatchers.IO) {
            val email = fetchUserEmail(accessToken)
            // GMS access tokens typically last ~1 hour; refresh silently when near expiry
            val expiresAt = System.currentTimeMillis() + 50L * 60L * 1000L
            preferences.saveOAuthSession(
                accessToken = accessToken,
                refreshToken = null,
                expiresAtMillis = expiresAt,
                userEmail = email
            )
            OAuthResult(
                success = true,
                message = if (!email.isNullOrBlank()) "已登录：$email" else "已连接 Google Drive",
                email = email
            )
        }

    /**
     * 无 GMS 机型兜底：构造 PKCE 授权 URL 并打开系统浏览器。
     */
    suspend fun startOAuthFlow(clientId: String): OAuthResult {
        val trimmedClientId = clientId.trim()
        if (trimmedClientId.isEmpty() || trimmedClientId.startsWith("YOUR_")) {
            return OAuthResult(
                success = false,
                message = "当前设备无 Google Play 服务，请先在高级设置中填入 Android OAuth Client ID。"
            )
        }
        preferences.setDriveOAuthClientId(trimmedClientId)

        val verifier = generateRandomUrlSafe(32)
        val challenge = sha256Base64Url(verifier)
        val state = generateRandomUrlSafe(16)
        preferences.savePkceSession(verifier = verifier, state = state)

        val authUri = Uri.parse(AUTH_ENDPOINT).buildUpon()
            .appendQueryParameter("client_id", trimmedClientId)
            .appendQueryParameter("redirect_uri", REDIRECT_URI)
            .appendQueryParameter("response_type", "code")
            .appendQueryParameter("scope", DriveSyncConfig.SYNC_SCOPES.joinToString(" "))
            .appendQueryParameter("code_challenge", challenge)
            .appendQueryParameter("code_challenge_method", "S256")
            .appendQueryParameter("access_type", "offline")
            .appendQueryParameter("prompt", "consent")
            .appendQueryParameter("state", state)
            .build()

        return runCatching {
            val intent = Intent(Intent.ACTION_VIEW, authUri).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            OAuthResult(success = true, message = "已跳转浏览器，请完成 Google 账号只读授权。")
        }.getOrElse { err ->
            OAuthResult(success = false, message = "无法打开浏览器：${err.message ?: "未知错误"}")
        }
    }

    /**
     * 处理 `com.studyos.reader:/oauth2redirect/google?code=...&state=...` 回调。
     */
    suspend fun handleOAuthCallback(uri: Uri): OAuthResult = withContext(Dispatchers.IO) {
        val error = uri.getQueryParameter("error")
        if (!error.isNullOrBlank()) {
            return@withContext OAuthResult(success = false, message = "Google 授权取消或失败：$error")
        }

        val code = uri.getQueryParameter("code")
        val returnedState = uri.getQueryParameter("state")
        if (code.isNullOrBlank()) {
            return@withContext OAuthResult(success = false, message = "授权回调缺少 authorization code。")
        }

        val pkce = preferences.consumePkceSession()
            ?: return@withContext OAuthResult(success = false, message = "本地 PKCE 会话已过期，请重新点击登录。")
        val (verifier, expectedState) = pkce
        if (returnedState != expectedState) {
            return@withContext OAuthResult(success = false, message = "授权状态校验失败（state 不匹配）。")
        }

        val clientId = preferences.driveOAuthClientId.first().trim()
        if (clientId.isEmpty()) {
            return@withContext OAuthResult(success = false, message = "缺少 OAuth Client ID。")
        }

        val form = buildFormBody(
            mapOf(
                "client_id" to clientId,
                "code" to code,
                "code_verifier" to verifier,
                "grant_type" to "authorization_code",
                "redirect_uri" to REDIRECT_URI
            )
        )

        val tokenResp = postForm(TOKEN_ENDPOINT, form)
            ?: return@withContext OAuthResult(success = false, message = "换取令牌失败，请检查 Client ID 与网络。")

        val accessToken = tokenResp.optString("access_token")
        if (accessToken.isBlank()) {
            val detail = tokenResp.optString("error_description").ifBlank { tokenResp.optString("error") }
            return@withContext OAuthResult(success = false, message = "获取令牌失败：$detail")
        }

        val expiresInSec = tokenResp.optLong("expires_in", 3600L)
        val refreshToken = tokenResp.optString("refresh_token").takeIf { it.isNotBlank() }
        val email = fetchUserEmail(accessToken)
        preferences.saveOAuthSession(
            accessToken = accessToken,
            refreshToken = refreshToken,
            expiresAtMillis = System.currentTimeMillis() + (expiresInSec - 60L).coerceAtLeast(60L) * 1000L,
            userEmail = email
        )
        OAuthResult(
            success = true,
            message = if (!email.isNullOrBlank()) "已连接：$email" else "已连接 Google Drive",
            email = email
        )
    }

    suspend fun forceRefreshAccessToken(): String? = withContext(Dispatchers.IO) {
        val refreshToken = preferences.driveOAuthRefreshToken.first().trim()
        val clientId = preferences.driveOAuthClientId.first().trim()
        if (refreshToken.isEmpty() || clientId.isEmpty()) return@withContext null

        val form = buildFormBody(
            mapOf(
                "client_id" to clientId,
                "refresh_token" to refreshToken,
                "grant_type" to "refresh_token"
            )
        )
        val refreshed = postForm(TOKEN_ENDPOINT, form)
        val newAccessToken = refreshed?.optString("access_token").orEmpty()
        if (newAccessToken.isNotBlank()) {
            val expiresInSec = refreshed?.optLong("expires_in", 3600L) ?: 3600L
            preferences.saveOAuthSession(
                accessToken = newAccessToken,
                refreshToken = null,
                expiresAtMillis = System.currentTimeMillis() + (expiresInSec - 60L).coerceAtLeast(60L) * 1000L,
                userEmail = null
            )
            return@withContext newAccessToken
        }
        null
    }

    /**
     * 获取可用的 Access Token（若已过期且存在 `refresh_token`，自动静默刷新）。
     */
    suspend fun getValidAccessToken(): String? = withContext(Dispatchers.IO) {
        val currentToken = preferences.driveOAuthToken.first().trim()
        val expiresAt = preferences.driveOAuthExpiresAt.first()

        if (currentToken.isNotEmpty() && (expiresAt == 0L || System.currentTimeMillis() < expiresAt)) {
            return@withContext currentToken
        }
        forceRefreshAccessToken() ?: currentToken.takeIf { it.isNotEmpty() }
    }

    private fun fetchUserEmail(accessToken: String): String? {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(ABOUT_ENDPOINT).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Authorization", "Bearer $accessToken")
            }
            if (conn.responseCode !in 200..299) return null
            val body = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            JSONObject(body).optJSONObject("user")?.optString("emailAddress")?.takeIf { it.isNotBlank() }
        } catch (_: Exception) {
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun postForm(urlString: String, formBody: String): JSONObject? {
        var conn: HttpURLConnection? = null
        return try {
            val bytes = formBody.toByteArray(Charsets.UTF_8)
            conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
                setRequestProperty("Accept", "application/json")
                setFixedLengthStreamingMode(bytes.size)
            }
            conn.outputStream.use { it.write(bytes) }
            val stream = if (conn.responseCode in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() } ?: return null
            JSONObject(text)
        } catch (_: Exception) {
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun buildFormBody(params: Map<String, String>): String {
        return params.entries.joinToString("&") { (k, v) ->
            "${URLEncoder.encode(k, "UTF-8")}=${URLEncoder.encode(v, "UTF-8")}"
        }
    }

    private fun generateRandomUrlSafe(byteCount: Int): String {
        val bytes = ByteArray(byteCount)
        SecureRandom().nextBytes(bytes)
        return Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
    }

    private fun sha256Base64Url(value: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.US_ASCII))
        return Base64.encodeToString(digest, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
    }
}
