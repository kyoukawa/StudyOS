package com.studyos.reader

import android.content.Intent
import android.net.Uri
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
import androidx.lifecycle.viewmodel.compose.viewModel
import com.studyos.reader.model.DriveSyncConfig
import com.studyos.reader.model.ReaderPaperTheme
import com.studyos.reader.model.ReaderScrollMode
import com.studyos.reader.ui.bookshelf.BookshelfScreen
import com.studyos.reader.ui.reader.PdfReaderScreen
import com.studyos.reader.ui.settings.SyncSettingsSheet
import com.studyos.reader.ui.theme.StudyOSReaderTheme
import com.studyos.reader.viewmodel.ReaderViewModel
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val pendingOAuthUri = mutableStateOf<Uri?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureOAuthUri(intent)

        val app = application as StudyOSReaderApp
        val hasPlayServices = app.authManager.isPlayServicesAvailable()

        setContent {
            val vm: ReaderViewModel = viewModel()
            val uiState by vm.uiState.collectAsState()
            val scope = rememberCoroutineScope()
            val snackbarHostState = remember { SnackbarHostState() }

            val paperTheme by app.preferences.paperTheme.collectAsState(initial = ReaderPaperTheme.PAPER_LIGHT)
            val scrollMode by app.preferences.scrollMode.collectAsState(initial = ReaderScrollMode.VERTICAL)
            val rootFolderId by app.preferences.driveRootFolderId.collectAsState(initial = DriveSyncConfig.DEFAULT_ROOT_FOLDER_ID)
            val oauthClientId by app.preferences.driveOAuthClientId.collectAsState(initial = "")
            val oauthToken by app.preferences.driveOAuthToken.collectAsState(initial = "")
            val userEmail by app.preferences.driveUserEmail.collectAsState(initial = "")
            val lastSyncAt by app.preferences.driveLastSyncAt.collectAsState(initial = 0L)

            LaunchedEffect(vm) {
                vm.toastMessages.collect { msg ->
                    snackbarHostState.showSnackbar(msg)
                }
            }

            val gmsAuthLauncher = rememberLauncherForActivityResult(
                contract = ActivityResultContracts.StartIntentSenderForResult()
            ) { activityResult ->
                scope.launch {
                    val result = app.authManager.handleGoogleSignInIntent(this@MainActivity, activityResult.data)
                    vm.updateSyncStatus(result.message)
                    if (result.success) vm.runDriveSync()
                }
            }

            val callbackUri by pendingOAuthUri
            LaunchedEffect(callbackUri) {
                val uri = callbackUri ?: return@LaunchedEffect
                pendingOAuthUri.value = null
                vm.handleOAuthCallback(uri)
            }

            val pdfPickerLauncher = rememberLauncherForActivityResult(
                contract = ActivityResultContracts.OpenDocument()
            ) { uri ->
                if (uri != null) vm.importLocalPdf(uri)
            }

            StudyOSReaderTheme(darkTheme = paperTheme == ReaderPaperTheme.NIGHT) {
                val openedDoc = uiState.activeDocument
                if (openedDoc != null) {
                    BackHandler { vm.closeDocument() }
                    PdfReaderScreen(
                        document = openedDoc,
                        scrollMode = scrollMode,
                        paperTheme = paperTheme,
                        onBack = { vm.closeDocument() },
                        onScrollModeChange = { mode -> scope.launch { app.preferences.setScrollMode(mode) } },
                        onPaperThemeChange = { theme -> scope.launch { app.preferences.setPaperTheme(theme) } },
                        onSaveProgress = { pageIndex, totalPages ->
                            vm.saveReadingProgressDebounced(openedDoc.logicalKey, pageIndex, totalPages)
                        }
                    )
                } else {
                    BookshelfScreen(
                        documents = uiState.documents,
                        selectedSubject = uiState.selectedSubject,
                        searchQuery = uiState.searchQuery,
                        sortOrder = uiState.sortOrder,
                        isSyncing = uiState.isSyncing,
                        syncStatusText = uiState.syncStatusText,
                        snackbarHostState = snackbarHostState,
                        onSelectSubject = vm::selectSubject,
                        onSearchChange = vm::updateSearchQuery,
                        onSortChange = vm::updateSortOrder,
                        onOpenDocument = vm::openDocument,
                        onImportLocalPdf = { pdfPickerLauncher.launch(arrayOf("application/pdf")) },
                        onOpenSyncSheet = { vm.setShowSyncSheet(true) },
                        onDeleteDocument = vm::deleteDocument
                    )

                    if (uiState.showSyncSheet) {
                        SyncSettingsSheet(
                            rootFolderId = rootFolderId,
                            oauthClientId = oauthClientId,
                            isConnected = oauthToken.isNotBlank(),
                            userEmail = userEmail,
                            hasPlayServices = hasPlayServices,
                            lastSyncAtMillis = lastSyncAt,
                            isSyncing = uiState.isSyncing,
                            syncStatusText = uiState.syncStatusText,
                            onGoogleSignIn = { fallbackClientId ->
                                if (hasPlayServices) {
                                    app.authManager.startGoogleSignIn(
                                        activity = this@MainActivity,
                                        onNeedsResolution = { request -> gmsAuthLauncher.launch(request) },
                                        onResult = { result, accessToken ->
                                            if (accessToken != null) vm.handleGmsToken(accessToken)
                                            else vm.updateSyncStatus(result.message)
                                        }
                                    )
                                } else {
                                    vm.startBrowserOAuth(fallbackClientId)
                                }
                            },
                            onSaveAdvancedConfig = vm::saveAdvancedConfig,
                            onSignOut = vm::signOut,
                            onTriggerSync = vm::runDriveSync,
                            onDismiss = { vm.setShowSyncSheet(false) }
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
