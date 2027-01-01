package com.studyos.reader.data

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.studyos.reader.model.DriveSyncConfig
import com.studyos.reader.model.ReaderPaperTheme
import com.studyos.reader.model.ReaderScrollMode
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

private val Context.studyDataStore: DataStore<Preferences> by preferencesDataStore(name = "studyos_reader_prefs")

data class ReaderProgress(
    val lastPageIndex: Int,
    val lastReadAtMillis: Long,
    val totalPages: Int
)

class ReadingPreferences(private val context: Context) {

    private object Keys {
        val PAPER_THEME = stringPreferencesKey("paper_theme")
        val SCROLL_MODE = stringPreferencesKey("scroll_mode")
        val DRIVE_ROOT_FOLDER_ID = stringPreferencesKey("drive_root_folder_id")
        val DRIVE_LAST_SYNC_AT = longPreferencesKey("drive_last_sync_at")
        val DRIVE_CACHE_MANIFEST = stringPreferencesKey("drive_cache_manifest_json")
        val DRIVE_OAUTH_CLIENT_ID = stringPreferencesKey("drive_oauth_client_id")
        val DRIVE_OAUTH_TOKEN = stringPreferencesKey("drive_oauth_access_token")
        val DRIVE_OAUTH_REFRESH_TOKEN = stringPreferencesKey("drive_oauth_refresh_token")
        val DRIVE_OAUTH_EXPIRES_AT = longPreferencesKey("drive_oauth_expires_at")
        val DRIVE_USER_EMAIL = stringPreferencesKey("drive_user_email")
        val DRIVE_PKCE_VERIFIER = stringPreferencesKey("drive_pkce_verifier")
        val DRIVE_PKCE_STATE = stringPreferencesKey("drive_pkce_state")
        val QUEUE_BASE_URL = stringPreferencesKey("queue_base_url")
        val QUEUE_ACCESS_TOKEN = stringPreferencesKey("queue_access_token")
        val QUEUE_CACHED_HEAD = stringPreferencesKey("queue_cached_head_json")
        val QUEUE_OUTBOX = stringPreferencesKey("queue_outbox_json")
    }

    private fun pageKey(logicalKey: String) = intPreferencesKey("page_${logicalKey.hashCode()}")
    private fun timeKey(logicalKey: String) = longPreferencesKey("time_${logicalKey.hashCode()}")
    private fun totalKey(logicalKey: String) = intPreferencesKey("total_${logicalKey.hashCode()}")

    val paperTheme: Flow<ReaderPaperTheme> = context.studyDataStore.data.map { prefs ->
        val raw = prefs[Keys.PAPER_THEME] ?: ReaderPaperTheme.PAPER_LIGHT.name
        runCatching { ReaderPaperTheme.valueOf(raw) }.getOrDefault(ReaderPaperTheme.PAPER_LIGHT)
    }

    val scrollMode: Flow<ReaderScrollMode> = context.studyDataStore.data.map { prefs ->
        val raw = prefs[Keys.SCROLL_MODE] ?: ReaderScrollMode.VERTICAL.name
        runCatching { ReaderScrollMode.valueOf(raw) }.getOrDefault(ReaderScrollMode.VERTICAL)
    }

    val driveRootFolderId: Flow<String> = context.studyDataStore.data.map { prefs ->
        prefs[Keys.DRIVE_ROOT_FOLDER_ID]?.takeIf { it.isNotBlank() }
            ?: DriveSyncConfig.DEFAULT_ROOT_FOLDER_ID
    }

    val driveLastSyncAt: Flow<Long> = context.studyDataStore.data.map { prefs ->
        prefs[Keys.DRIVE_LAST_SYNC_AT] ?: 0L
    }

    val driveOAuthClientId: Flow<String> = context.studyDataStore.data.map { prefs ->
        prefs[Keys.DRIVE_OAUTH_CLIENT_ID].orEmpty()
    }

    val driveOAuthToken: Flow<String> = context.studyDataStore.data.map { prefs ->
        prefs[Keys.DRIVE_OAUTH_TOKEN].orEmpty()
    }

    val driveOAuthRefreshToken: Flow<String> = context.studyDataStore.data.map { prefs ->
        prefs[Keys.DRIVE_OAUTH_REFRESH_TOKEN].orEmpty()
    }

    val driveOAuthExpiresAt: Flow<Long> = context.studyDataStore.data.map { prefs ->
        prefs[Keys.DRIVE_OAUTH_EXPIRES_AT] ?: 0L
    }

    val driveUserEmail: Flow<String> = context.studyDataStore.data.map { prefs ->
        prefs[Keys.DRIVE_USER_EMAIL].orEmpty()
    }

    val queueBaseUrl: Flow<String> = context.studyDataStore.data.map { prefs ->
        prefs[Keys.QUEUE_BASE_URL]?.takeIf { it.isNotBlank() }
            ?: DriveSyncConfig.DEFAULT_QUEUE_BASE_URL
    }

    val queueAccessToken: Flow<String> = context.studyDataStore.data.map { prefs ->
        prefs[Keys.QUEUE_ACCESS_TOKEN].orEmpty()
    }

    suspend fun setQueueBaseUrl(url: String) {
        val cleaned = url.trim().trimEnd('/')
        context.studyDataStore.edit {
            it[Keys.QUEUE_BASE_URL] = cleaned.ifEmpty { DriveSyncConfig.DEFAULT_QUEUE_BASE_URL }
        }
    }

    suspend fun setQueueAccessToken(token: String) {
        context.studyDataStore.edit {
            val trimmed = token.trim()
            if (trimmed.isEmpty()) it.remove(Keys.QUEUE_ACCESS_TOKEN)
            else it[Keys.QUEUE_ACCESS_TOKEN] = trimmed
        }
    }

    suspend fun readQueueCachedHeadJson(): String {
        return context.studyDataStore.data.first()[Keys.QUEUE_CACHED_HEAD] ?: ""
    }

    suspend fun writeQueueCachedHeadJson(json: String) {
        context.studyDataStore.edit { it[Keys.QUEUE_CACHED_HEAD] = json }
    }

    suspend fun readQueueOutboxJson(): String {
        return context.studyDataStore.data.first()[Keys.QUEUE_OUTBOX] ?: "[]"
    }

    suspend fun writeQueueOutboxJson(json: String) {
        context.studyDataStore.edit { it[Keys.QUEUE_OUTBOX] = json }
    }

    suspend fun setPaperTheme(theme: ReaderPaperTheme) {
        context.studyDataStore.edit { it[Keys.PAPER_THEME] = theme.name }
    }

    suspend fun setScrollMode(mode: ReaderScrollMode) {
        context.studyDataStore.edit { it[Keys.SCROLL_MODE] = mode.name }
    }

    suspend fun setDriveRootFolderId(folderId: String) {
        context.studyDataStore.edit {
            it[Keys.DRIVE_ROOT_FOLDER_ID] = folderId.trim()
                .ifEmpty { DriveSyncConfig.DEFAULT_ROOT_FOLDER_ID }
        }
    }

    suspend fun setDriveOAuthClientId(clientId: String) {
        context.studyDataStore.edit { it[Keys.DRIVE_OAUTH_CLIENT_ID] = clientId.trim() }
    }

    suspend fun setDriveOAuthToken(token: String) {
        context.studyDataStore.edit { it[Keys.DRIVE_OAUTH_TOKEN] = token.trim() }
    }

    suspend fun saveOAuthSession(
        accessToken: String,
        refreshToken: String?,
        expiresAtMillis: Long,
        userEmail: String?
    ) {
        context.studyDataStore.edit { prefs ->
            prefs[Keys.DRIVE_OAUTH_TOKEN] = accessToken.trim()
            if (!refreshToken.isNullOrBlank()) {
                prefs[Keys.DRIVE_OAUTH_REFRESH_TOKEN] = refreshToken.trim()
            }
            prefs[Keys.DRIVE_OAUTH_EXPIRES_AT] = expiresAtMillis
            if (!userEmail.isNullOrBlank()) {
                prefs[Keys.DRIVE_USER_EMAIL] = userEmail.trim()
            }
        }
    }

    suspend fun savePkceSession(verifier: String, state: String) {
        context.studyDataStore.edit { prefs ->
            prefs[Keys.DRIVE_PKCE_VERIFIER] = verifier
            prefs[Keys.DRIVE_PKCE_STATE] = state
        }
    }

    suspend fun consumePkceSession(): Pair<String, String>? {
        val prefs = context.studyDataStore.data.first()
        val verifier = prefs[Keys.DRIVE_PKCE_VERIFIER] ?: return null
        val state = prefs[Keys.DRIVE_PKCE_STATE] ?: return null
        context.studyDataStore.edit {
            it.remove(Keys.DRIVE_PKCE_VERIFIER)
            it.remove(Keys.DRIVE_PKCE_STATE)
        }
        return verifier to state
    }

    suspend fun clearDriveOAuthSession() {
        context.studyDataStore.edit {
            it.remove(Keys.DRIVE_OAUTH_TOKEN)
            it.remove(Keys.DRIVE_OAUTH_REFRESH_TOKEN)
            it.remove(Keys.DRIVE_OAUTH_EXPIRES_AT)
            it.remove(Keys.DRIVE_USER_EMAIL)
            it.remove(Keys.DRIVE_PKCE_VERIFIER)
            it.remove(Keys.DRIVE_PKCE_STATE)
        }
    }

    suspend fun setDriveLastSyncAt(timestampMillis: Long) {
        context.studyDataStore.edit { it[Keys.DRIVE_LAST_SYNC_AT] = timestampMillis }
    }

    suspend fun readCacheManifestJson(): String {
        return context.studyDataStore.data.first()[Keys.DRIVE_CACHE_MANIFEST] ?: "{}"
    }

    suspend fun writeCacheManifestJson(json: String) {
        context.studyDataStore.edit { it[Keys.DRIVE_CACHE_MANIFEST] = json }
    }

    suspend fun saveReadingProgress(logicalKey: String, pageIndex: Int, totalPages: Int) {
        val now = System.currentTimeMillis()
        context.studyDataStore.edit { prefs ->
            prefs[pageKey(logicalKey)] = pageIndex.coerceAtLeast(0)
            prefs[timeKey(logicalKey)] = now
            if (totalPages > 0) {
                prefs[totalKey(logicalKey)] = totalPages
            }
        }
    }

    suspend fun getProgressMap(logicalKeys: Collection<String>): Map<String, ReaderProgress> {
        val prefs = context.studyDataStore.data.first()
        return buildMap {
            for (key in logicalKeys) {
                val lastRead = prefs[timeKey(key)] ?: 0L
                val page = prefs[pageKey(key)] ?: 0
                val total = prefs[totalKey(key)] ?: 0
                if (lastRead > 0L || page > 0 || total > 0) {
                    put(key, ReaderProgress(lastPageIndex = page, lastReadAtMillis = lastRead, totalPages = total))
                }
            }
        }
    }
}
