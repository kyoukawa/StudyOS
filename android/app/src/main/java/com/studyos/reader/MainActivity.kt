package com.studyos.reader

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.lifecycle.lifecycleScope
import com.studyos.reader.model.DriveSyncConfig
import com.studyos.reader.model.ReaderPaperTheme
import com.studyos.reader.model.ReaderScrollMode
import com.studyos.reader.model.StudyDocument
import com.studyos.reader.model.SubjectTag
import com.studyos.reader.ui.bookshelf.BookshelfScreen
import com.studyos.reader.ui.bookshelf.BookshelfSort
import com.studyos.reader.ui.reader.PdfReaderScreen
import com.studyos.reader.ui.settings.SyncSettingsSheet
import com.studyos.reader.ui.theme.StudyOSReaderTheme
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {

    private val pendingOAuthUri = mutableStateOf<android.net.Uri?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureOAuthUri(intent)

        val app = application as StudyOSReaderApp
        val hasPlayServices = app.authManager.isPlayServicesAvailable()

        setContent {
            val scope = rememberCoroutineScope()
            val snackbarHostState = remember { SnackbarHostState() }

            val paperTheme by app.preferences.paperTheme.collectAsState(initial = ReaderPaperTheme.PAPER_LIGHT)
            val scrollMode by app.preferences.scrollMode.collectAsState(initial = ReaderScrollMode.VERTICAL)
            val rootFolderId by app.preferences.driveRootFolderId.collectAsState(
                initial = DriveSyncConfig.DEFAULT_ROOT_FOLDER_ID
            )
            val oauthClientId by app.preferences.driveOAuthClientId.collectAsState(initial = "")
            val oauthToken by app.preferences.driveOAuthToken.collectAsState(initial = "")
            val userEmail by app.preferences.driveUserEmail.collectAsState(initial = "")
            val lastSyncAt by app.preferences.driveLastSyncAt.collectAsState(initial = 0L)

            var documents by remember { mutableStateOf<List<StudyDocument>>(emptyList()) }
            var selectedSubject by remember { mutableStateOf(SubjectTag.ALL) }
            var searchQuery by remember { mutableStateOf("") }
            var sortOrder by remember { mutableStateOf(BookshelfSort.RECENT) }
            var activeDocument by remember { mutableStateOf<StudyDocument?>(null) }

            var showSyncSheet by remember { mutableStateOf(false) }
            var isSyncing by remember { mutableStateOf(false) }
            var syncStatusText by remember { mutableStateOf<String?>(null) }

            suspend fun reloadLibrary() {
                documents = app.libraryStore.scanAllDocuments(app.preferences)
            }

            suspend fun runDriveSync() {
                if (isSyncing) return
                isSyncing = true
                syncStatusText = "正在连接 Google Drive…"
                val result = app.driveSyncRepository.syncReadOnly { progress ->
                    syncStatusText = progress
                }
                isSyncing = false
                syncStatusText = result.message
                reloadLibrary()
                snackbarHostState.showSnackbar(result.message)
            }

            LaunchedEffect(Unit) {
                reloadLibrary()
            }

            // Native GMS AuthorizationClient launcher (one-tap Google account picker & consent)
            val gmsAuthLauncher = rememberLauncherForActivityResult(
                contract = ActivityResultContracts.StartIntentSenderForResult()
            ) { activityResult ->
                scope.launch {
                    val result = app.authManager.handleGoogleSignInIntent(
                        activity = this@MainActivity,
                        data = activityResult.data
                    )
                    syncStatusText = result.message
                    snackbarHostState.showSnackbar(result.message)
                    if (result.success) {
                        runDriveSync()
                    }
                }
            }

            // Browser OAuth PKCE callback (fallback for non-GMS devices)
            val callbackUri by pendingOAuthUri
            LaunchedEffect(callbackUri) {
                val uri = callbackUri ?: return@LaunchedEffect
                pendingOAuthUri.value = null
                syncStatusText = "正在完成 Google Drive 授权…"
                val authResult = app.authManager.handleOAuthCallback(uri)
                syncStatusText = authResult.message
                snackbarHostState.showSnackbar(authResult.message)
                if (authResult.success) {
                    runDriveSync()
                }
            }

            val pdfPickerLauncher = rememberLauncherForActivityResult(
                contract = ActivityResultContracts.OpenDocument()
            ) { uri ->
                if (uri != null) {
                    scope.launch {
                        val imported = app.libraryStore.importLocalPdf(
                            uri = uri,
                            targetSubject = if (selectedSubject == SubjectTag.ALL) {
                                SubjectTag.READING
                            } else {
                                selectedSubject
                            }
                        )
                        if (imported != null) {
                            reloadLibrary()
                            snackbarHostState.showSnackbar("已导入：${imported.displayTitle}")
                        } else {
                            snackbarHostState.showSnackbar("导入失败，请确认所选文件为有效 PDF。")
                        }
                    }
                }
            }

            StudyOSReaderTheme(darkTheme = paperTheme == ReaderPaperTheme.NIGHT) {
                val openedDoc = activeDocument
                if (openedDoc != null) {
                    BackHandler {
                        activeDocument = null
                        scope.launch { reloadLibrary() }
                    }
                    PdfReaderScreen(
                        document = openedDoc,
                        scrollMode = scrollMode,
                        paperTheme = paperTheme,
                        onBack = {
                            activeDocument = null
                            scope.launch { reloadLibrary() }
                        },
                        onScrollModeChange = { mode ->
                            scope.launch { app.preferences.setScrollMode(mode) }
                        },
                        onPaperThemeChange = { theme ->
                            scope.launch { app.preferences.setPaperTheme(theme) }
                        },
                        onSaveProgress = { pageIndex, totalPages ->
                            scope.launch {
                                app.preferences.saveReadingProgress(
                                    logicalKey = openedDoc.logicalKey,
                                    pageIndex = pageIndex,
                                    totalPages = totalPages
                                )
                            }
                        }
                    )
                } else {
                    BookshelfScreen(
                        documents = documents,
                        selectedSubject = selectedSubject,
                        searchQuery = searchQuery,
                        sortOrder = sortOrder,
                        isSyncing = isSyncing,
                        syncStatusText = syncStatusText,
                        snackbarHostState = snackbarHostState,
                        onSelectSubject = { selectedSubject = it },
                        onSearchChange = { searchQuery = it },
                        onSortChange = { sortOrder = it },
                        onOpenDocument = { activeDocument = it },
                        onImportLocalPdf = { pdfPickerLauncher.launch(arrayOf("application/pdf")) },
                        onOpenSyncSheet = { showSyncSheet = true },
                        onDeleteDocument = { doc ->
                            scope.launch {
                                val deleted = app.libraryStore.deleteDocument(doc)
                                reloadLibrary()
                                snackbarHostState.showSnackbar(
                                    if (deleted) "已移除：${doc.displayTitle}" else "移除失败"
                                )
                            }
                        }
                    )

                    if (showSyncSheet) {
                        SyncSettingsSheet(
                            rootFolderId = rootFolderId,
                            oauthClientId = oauthClientId,
                            isConnected = oauthToken.isNotBlank(),
                            userEmail = userEmail,
                            hasPlayServices = hasPlayServices,
                            lastSyncAtMillis = lastSyncAt,
                            isSyncing = isSyncing,
                            syncStatusText = syncStatusText,
                            onGoogleSignIn = { fallbackClientId ->
                                if (hasPlayServices) {
                                    app.authManager.startGoogleSignIn(
                                        activity = this@MainActivity,
                                        onNeedsResolution = { request ->
                                            gmsAuthLauncher.launch(request)
                                        },
                                        onResult = { result, accessToken ->
                                            lifecycleScope.launch {
                                                if (accessToken != null) {
                                                    val saved = app.authManager.persistGoogleAccessToken(accessToken)
                                                    syncStatusText = saved.message
                                                    snackbarHostState.showSnackbar(saved.message)
                                                    if (saved.success) {
                                                        runDriveSync()
                                                    }
                                                } else {
                                                    syncStatusText = result.message
                                                    snackbarHostState.showSnackbar(result.message)
                                                }
                                            }
                                        }
                                    )
                                } else {
                                    lifecycleScope.launch {
                                        val result = app.authManager.startOAuthFlow(fallbackClientId)
                                        syncStatusText = result.message
                                        snackbarHostState.showSnackbar(result.message)
                                    }
                                }
                            },
                            onSaveAdvancedConfig = { folderId, clientId ->
                                scope.launch {
                                    app.preferences.setDriveRootFolderId(folderId)
                                    app.preferences.setDriveOAuthClientId(clientId)
                                    snackbarHostState.showSnackbar("已保存设置")
                                }
                            },
                            onSignOut = {
                                scope.launch {
                                    app.preferences.clearDriveOAuthSession()
                                    syncStatusText = "已退出 Google 账号"
                                    snackbarHostState.showSnackbar("已退出 Google 账号")
                                }
                            },
                            onTriggerSync = {
                                scope.launch { runDriveSync() }
                            },
                            onDismiss = { showSyncSheet = false }
                        )
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        captureOAuthUri(intent)
    }

    private fun captureOAuthUri(intent: Intent?) {
        val uri = intent?.data ?: return
        if (uri.scheme == "com.studyos.reader" && uri.path?.startsWith("/oauth2redirect/google") == true) {
            pendingOAuthUri.value = uri
        }
    }
}
