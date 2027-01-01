package com.studyos.reader.viewmodel

import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.studyos.reader.StudyOSReaderApp
import com.studyos.reader.data.QueueCreatePayload
import com.studyos.reader.data.QueueItem
import com.studyos.reader.data.QueueOutboxEntry
import com.studyos.reader.model.StudyDocument
import com.studyos.reader.model.SubjectTag
import com.studyos.reader.ui.bookshelf.BookshelfSort
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class ReaderUiState(
    val documents: List<StudyDocument> = emptyList(),
    val selectedSubject: SubjectTag = SubjectTag.ALL,
    val searchQuery: String = "",
    val sortOrder: BookshelfSort = BookshelfSort.RECENT,
    val activeDocument: StudyDocument? = null,
    val showSyncSheet: Boolean = false,
    val isSyncing: Boolean = false,
    val syncStatusText: String? = null,
    val queueHead: QueueItem? = null,
    val queuePendingCount: Int = 0,
    val queueLoading: Boolean = false,
    val queueError: String? = null,
    val queueOutboxCount: Int = 0,
    val showCaptureSheet: Boolean = false,
    val draftPhotoUri: Uri? = null,
    val draftSharedText: String = "",
    val isSubmittingQueue: Boolean = false
)

class ReaderViewModel(application: Application) : AndroidViewModel(application) {
    private val app = application as StudyOSReaderApp

    private val _uiState = MutableStateFlow(ReaderUiState())
    val uiState: StateFlow<ReaderUiState> = _uiState.asStateFlow()

    private val _toastMessages = MutableSharedFlow<String>(extraBufferCapacity = 8)
    val toastMessages: SharedFlow<String> = _toastMessages.asSharedFlow()

    private var saveProgressJob: Job? = null

    init {
        reloadLibrary()
        loadInitialQueueState()
    }

    private fun loadInitialQueueState() {
        viewModelScope.launch {
            val cached = app.queueClient.loadCachedHead()
            val outbox = app.queueClient.readOutbox()
            _uiState.update {
                it.copy(
                    queueHead = cached?.item,
                    queuePendingCount = cached?.pendingCount ?: 0,
                    queueOutboxCount = outbox.size
                )
            }
            refreshQueueHead()
        }
    }

    fun refreshQueueHead() {
        if (_uiState.value.queueLoading) return
        viewModelScope.launch {
            _uiState.update { it.copy(queueLoading = true, queueError = null) }
            val resp = app.queueClient.fetchHead()
            val outbox = app.queueClient.readOutbox()
            if (resp.ok) {
                _uiState.update {
                    it.copy(
                        queueHead = resp.item,
                        queuePendingCount = resp.pendingCount,
                        queueLoading = false,
                        queueError = null,
                        queueOutboxCount = outbox.size
                    )
                }
            } else {
                _uiState.update {
                    it.copy(
                        queueLoading = false,
                        queueError = resp.errorMessage,
                        queueOutboxCount = outbox.size
                    )
                }
            }
        }
    }

    fun openCaptureSheet(photoUri: Uri? = null, sharedText: String = "") {
        _uiState.update {
            it.copy(
                showCaptureSheet = true,
                draftPhotoUri = photoUri ?: it.draftPhotoUri,
                draftSharedText = if (sharedText.isNotBlank()) sharedText else it.draftSharedText
            )
        }
    }

    fun setDraftPhotoUri(uri: Uri?) {
        _uiState.update { it.copy(draftPhotoUri = uri) }
    }

    fun closeCaptureSheet() {
        _uiState.update {
            it.copy(
                showCaptureSheet = false,
                draftPhotoUri = null,
                draftSharedText = "",
                isSubmittingQueue = false
            )
        }
    }

    fun submitQueueEntry(
        rawTitle: String,
        subject: String,
        kind: String,
        note: String,
        sourceUrl: String
    ) {
        if (_uiState.value.isSubmittingQueue) return
        val photoUri = _uiState.value.draftPhotoUri
        val fallbackTitle = if (photoUri != null) {
            val stamp = SimpleDateFormat("MM-dd HH:mm", Locale.getDefault()).format(Date())
            "$stamp ${subject}拍照"
        } else {
            ""
        }
        val title = rawTitle.trim().ifEmpty { fallbackTitle }
        if (title.isEmpty()) {
            _toastMessages.tryEmit("请填写标题或先拍摄照片。")
            return
        }

        viewModelScope.launch {
            _uiState.update { it.copy(isSubmittingQueue = true) }

            var localPhotoPath: String? = null
            var drivePath = ""
            var driveFileId = ""
            var finalUrl = sourceUrl.trim()

            if (photoUri != null) {
                val outboxFile = File(app.queueClient.outboxDirectory(), "cap_${UUID.randomUUID()}.jpg")
                val okCompress = app.queueClient.compressImageToJpeg(photoUri, outboxFile)
                if (!okCompress) {
                    _uiState.update { it.copy(isSubmittingQueue = false) }
                    _toastMessages.emit("图片读取或压缩失败，请重试。")
                    return@launch
                }
                localPhotoPath = outboxFile.absolutePath

                val upload = app.driveSyncRepository.uploadQueuePhoto(
                    photoFile = outboxFile,
                    subject = subject,
                    title = title
                )
                if (!upload.success) {
                    val outbox = app.queueClient.readOutbox() + QueueOutboxEntry(
                        title = title,
                        subject = subject,
                        kind = kind,
                        note = note.trim(),
                        sourceUrl = finalUrl,
                        localPhotoPath = localPhotoPath
                    )
                    app.queueClient.writeOutbox(outbox)
                    _uiState.update {
                        it.copy(
                            isSubmittingQueue = false,
                            showCaptureSheet = false,
                            draftPhotoUri = null,
                            draftSharedText = "",
                            queueOutboxCount = outbox.size
                        )
                    }
                    _toastMessages.emit("照片已本地暂存待传：${upload.message}")
                    return@launch
                }
                drivePath = upload.drivePath
                driveFileId = upload.fileId
                if (finalUrl.isEmpty()) finalUrl = upload.webViewLink
            }

            val result = app.queueClient.enqueueItem(
                QueueCreatePayload(
                    title = title,
                    subject = subject,
                    kind = kind,
                    note = note.trim(),
                    sourceUrl = finalUrl,
                    drivePath = drivePath,
                    driveFileId = driveFileId,
                    studyMode = "blank_page"
                )
            )

            if (result.ok) {
                if (localPhotoPath != null) File(localPhotoPath).delete()
                _uiState.update {
                    it.copy(
                        isSubmittingQueue = false,
                        showCaptureSheet = false,
                        draftPhotoUri = null,
                        draftSharedText = "",
                        queueHead = it.queueHead ?: result.item,
                        queuePendingCount = result.pendingCount
                    )
                }
                refreshQueueHead()
                _toastMessages.emit(
                    if (drivePath.isNotEmpty()) "已上传 Drive 并入队：$title" else "已加入学习队列：$title"
                )
            } else {
                val outbox = app.queueClient.readOutbox() + QueueOutboxEntry(
                    title = title,
                    subject = subject,
                    kind = kind,
                    note = note.trim(),
                    sourceUrl = finalUrl,
                    localPhotoPath = if (driveFileId.isNotEmpty()) null else localPhotoPath,
                    drivePath = drivePath,
                    driveFileId = driveFileId
                )
                app.queueClient.writeOutbox(outbox)
                if (driveFileId.isNotEmpty() && localPhotoPath != null) File(localPhotoPath).delete()
                _uiState.update {
                    it.copy(
                        isSubmittingQueue = false,
                        showCaptureSheet = false,
                        draftPhotoUri = null,
                        draftSharedText = "",
                        queueOutboxCount = outbox.size
                    )
                }
                _toastMessages.emit("已暂存待补发：${result.errorMessage ?: "网络异常"}")
            }
        }
    }

    fun retryQueueOutbox() {
        viewModelScope.launch {
            val entries = app.queueClient.readOutbox()
            if (entries.isEmpty()) return@launch
            val remaining = mutableListOf<QueueOutboxEntry>()
            var successCount = 0
            for (entry in entries) {
                var drivePath = entry.drivePath
                var driveFileId = entry.driveFileId
                var finalUrl = entry.sourceUrl
                val localFile = entry.localPhotoPath?.let { File(it) }
                if (driveFileId.isEmpty() && localFile != null && localFile.exists()) {
                    val upload = app.driveSyncRepository.uploadQueuePhoto(localFile, entry.subject, entry.title)
                    if (!upload.success) {
                        remaining += entry
                        continue
                    }
                    drivePath = upload.drivePath
                    driveFileId = upload.fileId
                    if (finalUrl.isEmpty()) finalUrl = upload.webViewLink
                }
                val res = app.queueClient.enqueueItem(
                    QueueCreatePayload(
                        title = entry.title,
                        subject = entry.subject,
                        kind = entry.kind,
                        note = entry.note,
                        sourceUrl = finalUrl,
                        drivePath = drivePath,
                        driveFileId = driveFileId,
                        studyMode = "blank_page"
                    )
                )
                if (res.ok) {
                    localFile?.delete()
                    successCount++
                } else {
                    remaining += entry.copy(drivePath = drivePath, driveFileId = driveFileId, sourceUrl = finalUrl)
                }
            }
            app.queueClient.writeOutbox(remaining)
            _uiState.update { it.copy(queueOutboxCount = remaining.size) }
            if (successCount > 0) refreshQueueHead()
            _toastMessages.emit("补发完成：成功 $successCount，剩余 ${remaining.size}")
        }
    }

    fun markQueueHeadDone() {
        val current = _uiState.value.queueHead ?: return
        viewModelScope.launch {
            val res = app.queueClient.markDone(current.id)
            if (res.ok) {
                _uiState.update {
                    it.copy(
                        queueHead = res.nextItem,
                        queuePendingCount = res.pendingCount
                    )
                }
                _toastMessages.emit(
                    if (res.nextItem != null) "已完成，下一项：${res.nextItem.title}" else "已完成，队列已清空"
                )
            } else {
                _toastMessages.emit(res.errorMessage ?: "操作失败")
            }
        }
    }

    fun saveQueueConfig(baseUrl: String, token: String) {
        viewModelScope.launch {
            app.preferences.setQueueBaseUrl(baseUrl)
            app.preferences.setQueueAccessToken(token)
            _toastMessages.emit("已保存队列设置")
            refreshQueueHead()
        }
    }

    fun reloadLibrary() {
        viewModelScope.launch {
            val docs = app.libraryStore.scanAllDocuments(app.preferences)
            _uiState.update { it.copy(documents = docs) }
        }
    }

    fun selectSubject(subject: SubjectTag) {
        _uiState.update { it.copy(selectedSubject = subject) }
    }

    fun updateSearchQuery(query: String) {
        _uiState.update { it.copy(searchQuery = query) }
    }

    fun updateSortOrder(order: BookshelfSort) {
        _uiState.update { it.copy(sortOrder = order) }
    }

    fun openDocument(document: StudyDocument) {
        _uiState.update { it.copy(activeDocument = document) }
    }

    fun closeDocument() {
        _uiState.update { it.copy(activeDocument = null) }
        reloadLibrary()
    }

    fun setShowSyncSheet(visible: Boolean) {
        _uiState.update { it.copy(showSyncSheet = visible) }
    }

    fun saveReadingProgressDebounced(logicalKey: String, pageIndex: Int, totalPages: Int) {
        saveProgressJob?.cancel()
        saveProgressJob = viewModelScope.launch {
            delay(350L)
            app.preferences.saveReadingProgress(
                logicalKey = logicalKey,
                pageIndex = pageIndex,
                totalPages = totalPages
            )
        }
    }

    fun runDriveSync() {
        if (_uiState.value.isSyncing) return
        viewModelScope.launch {
            _uiState.update { it.copy(isSyncing = true, syncStatusText = "正在连接 Google Drive…") }
            val result = app.driveSyncRepository.syncReadOnly { progress ->
                _uiState.update { it.copy(syncStatusText = progress) }
            }
            _uiState.update { it.copy(isSyncing = false, syncStatusText = result.message) }
            reloadLibrary()
            _toastMessages.emit(result.message)
        }
    }

    fun importLocalPdf(uri: Uri) {
        viewModelScope.launch {
            val selected = _uiState.value.selectedSubject
            val target = if (selected == SubjectTag.ALL) SubjectTag.READING else selected
            val imported = app.libraryStore.importLocalPdf(uri = uri, targetSubject = target)
            if (imported != null) {
                reloadLibrary()
                _toastMessages.emit("已导入：${imported.displayTitle}")
            } else {
                _toastMessages.emit("导入失败，请确认所选文件为有效 PDF。")
            }
        }
    }

    fun deleteDocument(doc: StudyDocument) {
        viewModelScope.launch {
            val deleted = app.libraryStore.deleteDocument(doc)
            reloadLibrary()
            _toastMessages.emit(if (deleted) "已移除：${doc.displayTitle}" else "移除失败")
        }
    }

    fun updateSyncStatus(message: String) {
        _uiState.update { it.copy(syncStatusText = message) }
        _toastMessages.tryEmit(message)
    }

    fun handleGmsToken(accessToken: String) {
        viewModelScope.launch {
            val saved = app.authManager.persistGoogleAccessToken(accessToken)
            updateSyncStatus(saved.message)
            if (saved.success) runDriveSync()
        }
    }

    fun handleOAuthCallback(uri: Uri) {
        viewModelScope.launch {
            _uiState.update { it.copy(syncStatusText = "正在完成 Google Drive 授权…") }
            val result = app.authManager.handleOAuthCallback(uri)
            updateSyncStatus(result.message)
            if (result.success) runDriveSync()
        }
    }

    fun startBrowserOAuth(clientId: String) {
        viewModelScope.launch {
            val result = app.authManager.startOAuthFlow(clientId)
            updateSyncStatus(result.message)
        }
    }

    fun saveAdvancedConfig(folderId: String, clientId: String) {
        viewModelScope.launch {
            app.preferences.setDriveRootFolderId(folderId)
            app.preferences.setDriveOAuthClientId(clientId)
            _toastMessages.emit("已保存设置")
        }
    }

    fun signOut() {
        viewModelScope.launch {
            app.preferences.clearDriveOAuthSession()
            updateSyncStatus("已退出 Google 账号")
        }
    }
}
