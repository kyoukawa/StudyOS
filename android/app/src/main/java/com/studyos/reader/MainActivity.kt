package com.studyos.reader

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.core.content.FileProvider
import androidx.lifecycle.viewmodel.compose.viewModel
import com.studyos.reader.model.DriveSyncConfig
import com.studyos.reader.model.ReaderPaperTheme
import com.studyos.reader.model.ReaderScrollMode
import com.studyos.reader.ui.bookshelf.BookshelfScreen
import com.studyos.reader.ui.queue.QueueCaptureSheet
import com.studyos.reader.ui.reader.PdfReaderScreen
import com.studyos.reader.ui.settings.SyncSettingsSheet
import com.studyos.reader.ui.theme.StudyOSReaderTheme
import com.studyos.reader.viewmodel.ReaderViewModel
import kotlinx.coroutines.launch
import java.io.File

class MainActivity : ComponentActivity() {
    private val pendingOAuthUri = mutableStateOf<Uri?>(null)
    private val pendingSharedPhotoUri = mutableStateOf<Uri?>(null)
    private val pendingSharedText = mutableStateOf<String?>(null)
    private var activeCameraOutputUri: Uri? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureIncomingIntent(intent)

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
            val queueBaseUrl by app.preferences.queueBaseUrl.collectAsState(initial = DriveSyncConfig.DEFAULT_QUEUE_BASE_URL)
            val queueToken by app.preferences.queueAccessToken.collectAsState(initial = "")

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

            val takePictureLauncher = rememberLauncherForActivityResult(
                contract = ActivityResultContracts.TakePicture()
            ) { success ->
                val captured = activeCameraOutputUri
                activeCameraOutputUri = null
                if (success && captured != null) {
                    vm.openCaptureSheet(photoUri = captured)
                }
            }

            val pickPhotoLauncher = rememberLauncherForActivityResult(
                contract = ActivityResultContracts.PickVisualMedia()
            ) { uri ->
                if (uri != null) {
                    vm.openCaptureSheet(photoUri = uri)
                }
            }

            fun launchCameraCapture() {
                runCatching {
                    val dir = File(cacheDir, "camera_captures").apply { mkdirs() }
                    val file = File(dir, "capture_${System.currentTimeMillis()}.jpg")
                    val uri = FileProvider.getUriForFile(
                        this@MainActivity,
                        "${packageName}.fileprovider",
                        file
                    )
                    activeCameraOutputUri = uri
                    takePictureLauncher.launch(uri)
                }.onFailure {
                    vm.updateSyncStatus("无法拉起相机：${it.localizedMessage ?: "请检查相机权限"}")
                }
            }

            val sharedPhoto by pendingSharedPhotoUri
            val sharedText by pendingSharedText
            LaunchedEffect(sharedPhoto, sharedText) {
                val photo = sharedPhoto
                val text = sharedText
                if (photo != null || !text.isNullOrBlank()) {
                    pendingSharedPhotoUri.value = null
                    pendingSharedText.value = null
                    vm.closeDocument()
                    vm.openCaptureSheet(photoUri = photo, sharedText = text.orEmpty())
                }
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
                        queueHead = uiState.queueHead,
                        queuePendingCount = uiState.queuePendingCount,
                        queueLoading = uiState.queueLoading,
                        queueError = uiState.queueError,
                        queueOutboxCount = uiState.queueOutboxCount,
                        snackbarHostState = snackbarHostState,
                        onSelectSubject = vm::selectSubject,
                        onSearchChange = vm::updateSearchQuery,
                        onSortChange = vm::updateSortOrder,
                        onOpenDocument = vm::openDocument,
                        onImportLocalPdf = { pdfPickerLauncher.launch(arrayOf("application/pdf")) },
                        onOpenSyncSheet = { vm.setShowSyncSheet(true) },
                        onDeleteDocument = vm::deleteDocument,
                        onQuickCameraCapture = { launchCameraCapture() },
                        onOpenQueueCapture = { vm.openCaptureSheet() },
                        onRefreshQueue = vm::refreshQueueHead,
                        onMarkQueueDone = vm::markQueueHeadDone,
                        onRetryQueueOutbox = vm::retryQueueOutbox
                    )

                    if (uiState.showCaptureSheet) {
                        QueueCaptureSheet(
                            photoUri = uiState.draftPhotoUri,
                            initialSharedText = uiState.draftSharedText,
                            isSubmitting = uiState.isSubmittingQueue,
                            onTakePhoto = { launchCameraCapture() },
                            onPickPhoto = {
                                pickPhotoLauncher.launch(
                                    PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)
                                )
                            },
                            onClearPhoto = { vm.setDraftPhotoUri(null) },
                            onSubmit = { title, subject, kind, note, sourceUrl ->
                                vm.submitQueueEntry(title, subject, kind, note, sourceUrl)
                            },
                            onDismiss = vm::closeCaptureSheet
                        )
                    }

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
                            queueBaseUrl = queueBaseUrl,
                            queueTokenConfigured = queueToken.isNotBlank(),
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
                            onSaveQueueConfig = { url, token ->
                                val finalToken = if (token.isBlank()) queueToken else token
                                vm.saveQueueConfig(url, finalToken)
                            },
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
        captureIncomingIntent(intent)
    }

    private fun captureIncomingIntent(intent: Intent?) {
        if (intent == null) return
        val uri = intent.data
        if (uri != null && uri.scheme == "com.studyos.reader" && uri.path?.startsWith("/oauth2redirect/google") == true) {
            pendingOAuthUri.value = uri
            return
        }
        if (intent.action == Intent.ACTION_SEND) {
            val mime = intent.type.orEmpty()
            if (mime.startsWith("image/")) {
                val streamUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
                }
                if (streamUri != null) {
                    pendingSharedPhotoUri.value = streamUri
                }
            } else if (mime.startsWith("text/")) {
                val shared = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (!shared.isNullOrBlank()) {
                    pendingSharedText.value = shared
                }
            }
        }
    }
}
