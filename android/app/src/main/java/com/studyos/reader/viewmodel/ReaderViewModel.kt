package com.studyos.reader.viewmodel

import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.studyos.reader.StudyOSReaderApp
import com.studyos.reader.model.StudyDocument
import com.studyos.reader.model.SubjectTag
import com.studyos.reader.ui.bookshelf.BookshelfSort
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
    val syncStatusText: String? = null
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
