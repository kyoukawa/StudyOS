package com.studyos.reader.model

import java.text.Normalizer

/**
 * 与 iOS 端 `SubjectTag` 完全对齐的扁平科目目录枚举。
 */
enum class SubjectTag(val rawValue: String, val shortName: String, val sortOrder: Int) {
    ALL("全部", "全部", -1),
    CHINESE("01_语文", "语文", 1),
    MATH("02_数学", "数学", 2),
    ENGLISH("03_英语", "英语", 3),
    PHYSICS("04_物理", "物理", 4),
    CHEMISTRY("05_化学", "化学", 5),
    GEOGRAPHY("06_地理", "地理", 6),
    EXAM_ARCHIVE("00_月考与复盘", "复盘", 7),
    READING("08_阅读收藏", "阅读", 8),
    OTHER("未分类", "其他", 9);

    companion object {
        val shelfFilters: List<SubjectTag> = entries.filter { it != OTHER }

        fun infer(relativePath: String): SubjectTag {
            val lower = relativePath.lowercase()
            return when {
                relativePath.contains("01_语文") || lower.contains("语文") -> CHINESE
                relativePath.contains("02_数学") || lower.contains("数学") -> MATH
                relativePath.contains("03_英语") || lower.contains("英语") -> ENGLISH
                relativePath.contains("04_物理") || lower.contains("物理") -> PHYSICS
                relativePath.contains("05_化学") || lower.contains("化学") -> CHEMISTRY
                relativePath.contains("06_地理") || lower.contains("地理") -> GEOGRAPHY
                relativePath.contains("00_月考") || relativePath.contains("00_总览") || lower.contains("复盘") -> EXAM_ARCHIVE
                relativePath.contains("08_阅读") || lower.contains("阅读收藏") -> READING
                else -> OTHER
            }
        }
    }
}

/**
 * 与 iOS 端 `GoogleDriveSyncService` 完全对齐的云端同步常量与忽略规则。
 */
object DriveSyncConfig {
    const val ROOT_FOLDER_NAME = "StudyOS_Library"
    const val DEFAULT_ROOT_FOLDER_ID = "YOUR_GOOGLE_DRIVE_ROOT_FOLDER_ID"
    const val UPLOAD_FOLDER_NAME = "00_StudyOS笔迹回传"
    const val QUEUE_INBOX_FOLDER = "00_队列拍照"
    const val READING_COLLECTION_FOLDER = "08_阅读收藏"
    const val READ_ONLY_SCOPE = "https://www.googleapis.com/auth/drive.readonly"
    const val DRIVE_FILE_SCOPE = "https://www.googleapis.com/auth/drive.file"
    val SYNC_SCOPES: List<String> = listOf(READ_ONLY_SCOPE, DRIVE_FILE_SCOPE)

    /**
     * 占位符：请回到电脑后在 Google Cloud Console 创建 Android OAuth 2.0 Client ID 并填入。
     * 注意：切勿把密钥/真实 Client Secret 硬编码进仓库。
     */
    const val OAUTH_CLIENT_ID_PLACEHOLDER = "YOUR_ANDROID_OAUTH_CLIENT_ID.apps.googleusercontent.com"

    /**
     * 同步时跳过的目录（与 iOS 端保持一致，自动忽略 tex源码 等非阅读目录）。
     */
    val EXCLUDED_FOLDER_NAMES: Set<String> = setOf(
        "99_待清理旧版",
        "GoodNotes",
        "00_StudyOS笔迹回传",
        "tex源码"
    ).map { Normalizer.normalize(it, Normalizer.Form.NFC) }.toSet()

    const val MAX_RECURSION_DEPTH = 6
    const val FILES_API_BASE = "https://www.googleapis.com/drive/v3/files"
    const val UPLOAD_API_BASE = "https://www.googleapis.com/upload/drive/v3/files"
    const val DEFAULT_QUEUE_BASE_URL = "https://45.32.90.170.sslip.io/queue"
}

/**
 * 与 iOS 端 `StableKeyBuilder` 对齐：
 * 剥离日期前缀与版本/页数后缀，保证资料更新后阅读进度依然命中同一逻辑键。
 */
object StableKeyBuilder {
    private val datePrefixRegex = Regex("""^\d{4}[-_]?\d{2}[-_]?\d{2}[_\-\s]+""")
    private val suffixPatterns = listOf(
        Regex("""[_\-\s]+v\d+$""", RegexOption.IGNORE_CASE),
        Regex("""[_\-\s]+\d+页$"""),
        Regex("""[_\-\s]+纯电子版$"""),
        Regex("""[_\-\s]+修订版$"""),
        Regex("""[_\-\s]+最新版$"""),
        Regex("""[_\-\s]+旧版$""")
    )

    fun logicalKey(relativePath: String): String {
        val normalizedPath = Normalizer.normalize(relativePath.replace('\\', '/'), Normalizer.Form.NFC)
        val lastSlash = normalizedPath.lastIndexOf('/')
        val dir = if (lastSlash >= 0) normalizedPath.substring(0, lastSlash) else ""
        val fileName = if (lastSlash >= 0) normalizedPath.substring(lastSlash + 1) else normalizedPath
        val baseName = fileName.substringBeforeLast('.', missingDelimiterValue = fileName)
        val normalizedBase = normalizeTitle(baseName)
        return if (dir.isEmpty() || dir == ".") normalizedBase else "$dir/$normalizedBase"
    }

    fun normalizeTitle(rawBaseName: String): String {
        var name = datePrefixRegex.replace(rawBaseName, "")
        var changed = true
        while (changed) {
            changed = false
            for (pattern in suffixPatterns) {
                val updated = pattern.replace(name, "")
                if (updated != name && updated.trim().isNotEmpty()) {
                    name = updated
                    changed = true
                }
            }
        }
        return name.trim()
    }
}

enum class DocumentSource {
    DRIVE_CACHE,
    LOCAL_IMPORT
}

data class StudyDocument(
    val id: String,
    val name: String,
    val relativePath: String,
    val logicalKey: String,
    val localPath: String,
    val subject: SubjectTag,
    val fileSizeBytes: Long,
    val modifiedAtMillis: Long,
    val source: DocumentSource,
    val lastReadPageIndex: Int = 0,
    val lastReadAtMillis: Long = 0L,
    val totalPages: Int = 0
) {
    val displayTitle: String
        get() = name.substringBeforeLast('.', missingDelimiterValue = name)

    val formattedSize: String
        get() = when {
            fileSizeBytes <= 0L -> ""
            fileSizeBytes < 1024L * 1024L -> "${fileSizeBytes / 1024L} KB"
            else -> String.format("%.1f MB", fileSizeBytes / (1024.0 * 1024.0))
        }
}

enum class ReaderScrollMode(val label: String) {
    VERTICAL("竖向滚动"),
    PAGED("单页翻页")
}

enum class ReaderPaperTheme(val label: String) {
    PURE_LIGHT("纯白"),
    PAPER_LIGHT("纸感"),
    NIGHT("夜间")
}
