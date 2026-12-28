package com.studyos.reader.data

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import com.studyos.reader.model.DocumentSource
import com.studyos.reader.model.DriveSyncConfig
import com.studyos.reader.model.StableKeyBuilder
import com.studyos.reader.model.StudyDocument
import com.studyos.reader.model.SubjectTag
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.text.Normalizer

/**
 * 本地离线 PDF 缓存与 SAF 手动导入存储。
 * 目录结构：
 * - `filesDir/library/drive/`  Google Drive 只读缓存（保留科目相对路径）
 * - `filesDir/library/local/`  无登录兜底手动导入的本地 PDF
 */
class LocalLibraryStore(private val context: Context) {

    val driveCacheRoot: File
        get() = File(context.filesDir, "library/drive").apply { mkdirs() }

    val localImportRoot: File
        get() = File(context.filesDir, "library/local").apply { mkdirs() }

    suspend fun scanAllDocuments(preferences: ReadingPreferences): List<StudyDocument> =
        withContext(Dispatchers.IO) {
            val rawDocs = mutableListOf<StudyDocument>()
            rawDocs += scanDirectory(driveCacheRoot, DocumentSource.DRIVE_CACHE)
            rawDocs += scanDirectory(localImportRoot, DocumentSource.LOCAL_IMPORT)

            val progressMap = preferences.getProgressMap(rawDocs.map { it.logicalKey })
            rawDocs.map { doc ->
                val progress = progressMap[doc.logicalKey]
                if (progress != null) {
                    doc.copy(
                        lastReadPageIndex = progress.lastPageIndex,
                        lastReadAtMillis = progress.lastReadAtMillis,
                        totalPages = progress.totalPages
                    )
                } else {
                    doc
                }
            }.sortedWith(
                compareByDescending<StudyDocument> { it.lastReadAtMillis }
                    .thenBy { it.subject.sortOrder }
                    .thenByDescending { it.modifiedAtMillis }
                    .thenBy { it.name.lowercase() }
            )
        }

    private fun scanDirectory(root: File, source: DocumentSource): List<StudyDocument> {
        if (!root.exists()) return emptyList()
        val canonicalRoot = root.canonicalFile
        val results = mutableListOf<StudyDocument>()

        canonicalRoot.walkTopDown()
            .onEnter { dir ->
                val normalized = Normalizer.normalize(dir.name, Normalizer.Form.NFC)
                dir == canonicalRoot || normalized !in DriveSyncConfig.EXCLUDED_FOLDER_NAMES
            }
            .filter { it.isFile && it.extension.equals("pdf", ignoreCase = true) }
            .forEach { file ->
                val relativePath = file.relativeTo(canonicalRoot).path.replace(File.separatorChar, '/')
                val logicalKey = StableKeyBuilder.logicalKey(relativePath)
                results += StudyDocument(
                    id = "${source.name}:$relativePath",
                    name = file.name,
                    relativePath = relativePath,
                    logicalKey = logicalKey,
                    localPath = file.absolutePath,
                    subject = SubjectTag.infer(relativePath),
                    fileSizeBytes = file.length(),
                    modifiedAtMillis = file.lastModified(),
                    source = source
                )
            }
        return results
    }

    /**
     * 通过系统 SAF 文件选择器导入单个本地 PDF（无需登录 Google Drive）。
     */
    suspend fun importLocalPdf(
        uri: Uri,
        targetSubject: SubjectTag = SubjectTag.READING
    ): StudyDocument? = withContext(Dispatchers.IO) {
        val rawName = resolveDisplayName(uri) ?: "imported_${System.currentTimeMillis()}.pdf"
        val safeName = sanitizeFileName(
            if (rawName.endsWith(".pdf", ignoreCase = true)) rawName else "$rawName.pdf"
        )
        val subFolder = if (targetSubject == SubjectTag.ALL || targetSubject == SubjectTag.OTHER) {
            localImportRoot
        } else {
            File(localImportRoot, targetSubject.rawValue)
        }
        subFolder.mkdirs()

        val destination = File(subFolder, safeName)
        context.contentResolver.openInputStream(uri)?.use { input ->
            FileOutputStream(destination).use { output ->
                input.copyTo(output)
            }
        } ?: return@withContext null

        val relativePath = destination.relativeTo(localImportRoot).path.replace(File.separatorChar, '/')
        StudyDocument(
            id = "${DocumentSource.LOCAL_IMPORT.name}:$relativePath",
            name = destination.name,
            relativePath = relativePath,
            logicalKey = StableKeyBuilder.logicalKey(relativePath),
            localPath = destination.absolutePath,
            subject = SubjectTag.infer(relativePath),
            fileSizeBytes = destination.length(),
            modifiedAtMillis = destination.lastModified(),
            source = DocumentSource.LOCAL_IMPORT
        )
    }

    suspend fun deleteDocument(document: StudyDocument): Boolean = withContext(Dispatchers.IO) {
        val file = File(document.localPath)
        if (!file.exists()) return@withContext false
        val root = when (document.source) {
            DocumentSource.DRIVE_CACHE -> driveCacheRoot.canonicalFile
            DocumentSource.LOCAL_IMPORT -> localImportRoot.canonicalFile
        }
        val canonicalFile = file.canonicalFile
        if (!canonicalFile.path.startsWith(root.path + File.separator)) {
            return@withContext false
        }
        canonicalFile.delete()
    }

    /**
     * 安全解析 Drive 同步目标路径，防止路径穿越。
     */
    fun resolveSafeDriveCacheFile(relativePath: String): File? {
        val normalized = Normalizer.normalize(relativePath.replace('\\', '/'), Normalizer.Form.NFC)
        val segments = normalized.split('/').filter { it.isNotBlank() }
        if (segments.isEmpty() || segments.any { it == "." || it == ".." || it.contains('\u0000') }) {
            return null
        }
        val canonicalRoot = driveCacheRoot.canonicalFile
        val target = segments.fold(canonicalRoot) { acc, seg -> File(acc, seg) }.canonicalFile
        if (!target.path.startsWith(canonicalRoot.path + File.separator)) {
            return null
        }
        return target
    }

    private fun resolveDisplayName(uri: Uri): String? {
        return runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) cursor.getString(idx) else null
                    } else null
                }
        }.getOrNull()
    }

    private fun sanitizeFileName(name: String): String {
        return name.replace(Regex("""[\\/:*?"<>|]"""), "_").trim().ifEmpty { "document.pdf" }
    }
}
