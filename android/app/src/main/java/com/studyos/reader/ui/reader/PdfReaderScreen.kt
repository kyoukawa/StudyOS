package com.studyos.reader.ui.reader

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color as AndroidColor
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.util.LruCache
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Fullscreen
import androidx.compose.material.icons.outlined.FullscreenExit
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.studyos.reader.model.ReaderPaperTheme
import com.studyos.reader.model.ReaderScrollMode
import com.studyos.reader.model.StudyDocument
import com.studyos.reader.ui.theme.StudyPalette
import com.studyos.reader.util.AiLocatorHelper
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

/**
 * 现代悬浮胶囊风格 PDF 阅读器：
 * - 非缩放态 100% 放行单指竖向滚动/水平翻页，仅双指缩放或已放大拖移时消费手势
 * - 真实视口边界钳制 + 双击 1x/2x 切换
 * - 线程安全 `PdfRendererHolder`（AtomicBoolean + Mutex）与相邻页预渲染
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun PdfReaderScreen(
    document: StudyDocument,
    scrollMode: ReaderScrollMode,
    paperTheme: ReaderPaperTheme,
    onBack: () -> Unit,
    onScrollModeChange: (ReaderScrollMode) -> Unit,
    onPaperThemeChange: (ReaderPaperTheme) -> Unit,
    onSaveProgress: (pageIndex: Int, totalPages: Int) -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }

    var isFullscreen by remember { mutableStateOf(false) }
    var showOverflowMenu by remember { mutableStateOf(false) }

    var pageCount by remember(document.localPath) { mutableIntStateOf(0) }
    var loadError by remember(document.localPath) { mutableStateOf<String?>(null) }
    var currentPageIndex by remember(document.localPath) {
        mutableIntStateOf(document.lastReadPageIndex.coerceAtLeast(0))
    }

    var zoomScale by remember { mutableFloatStateOf(1f) }
    var panOffset by remember { mutableStateOf(Offset.Zero) }
    var viewportSize by remember { mutableStateOf(IntSize.Zero) }

    val targetRenderWidthPx = remember(context) {
        (context.resources.displayMetrics.widthPixels * 1.4f).roundToInt().coerceIn(1080, 2000)
    }

    val rendererHolder = remember(document.localPath) { PdfRendererHolder(File(document.localPath)) }
    DisposableEffect(rendererHolder) { onDispose { rendererHolder.close() } }

    DisposableEffect(isFullscreen) {
        val window = (context as? Activity)?.window
        val controller = window?.let { WindowCompat.getInsetsController(it, it.decorView) }
        if (controller != null) {
            controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            if (isFullscreen) controller.hide(WindowInsetsCompat.Type.systemBars())
            else controller.show(WindowInsetsCompat.Type.systemBars())
        }
        onDispose { controller?.show(WindowInsetsCompat.Type.systemBars()) }
    }

    LaunchedEffect(rendererHolder) {
        try {
            val count = rendererHolder.open()
            pageCount = count
            if (count > 0) currentPageIndex = document.lastReadPageIndex.coerceIn(0, count - 1)
        } catch (e: Exception) {
            loadError = "无法打开 PDF：${e.message ?: "文件可能已损坏"}"
        }
    }

    // Persist progress + prefetch adjacent pages for instant page turns
    LaunchedEffect(currentPageIndex, pageCount) {
        if (pageCount > 0) {
            onSaveProgress(currentPageIndex, pageCount)
            rendererHolder.prefetchNeighbors(currentPageIndex, targetRenderWidthPx)
        }
    }

    val canvasBackground = when (paperTheme) {
        ReaderPaperTheme.PURE_LIGHT -> StudyPalette.PureWhite
        ReaderPaperTheme.PAPER_LIGHT -> StudyPalette.PaperBackground
        ReaderPaperTheme.NIGHT -> StudyPalette.Charcoal
    }
    val chromeContainer = when (paperTheme) {
        ReaderPaperTheme.PURE_LIGHT -> StudyPalette.PureWhite.copy(alpha = 0.90f)
        ReaderPaperTheme.PAPER_LIGHT -> StudyPalette.PaperBackground.copy(alpha = 0.90f)
        ReaderPaperTheme.NIGHT -> Color(0xFF1A1D22).copy(alpha = 0.90f)
    }
    val chromeContent = if (paperTheme == ReaderPaperTheme.NIGHT) Color(0xFFECEEF2) else StudyPalette.Ink
    val chromeMuted = if (paperTheme == ReaderPaperTheme.NIGHT) StudyPalette.MutedDark else StudyPalette.MutedLight
    val chromeBorder = if (paperTheme == ReaderPaperTheme.NIGHT) StudyPalette.HairlineDark else StudyPalette.HairlineLight

    val pageColorFilter = remember(paperTheme) {
        when (paperTheme) {
            ReaderPaperTheme.PURE_LIGHT -> null
            ReaderPaperTheme.PAPER_LIGHT -> ColorFilter.colorMatrix(
                ColorMatrix(
                    floatArrayOf(
                        0.97f, 0f, 0f, 0f, 0f,
                        0f, 0.96f, 0f, 0f, 0f,
                        0f, 0f, 0.93f, 0f, 0f,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
            )
            ReaderPaperTheme.NIGHT -> ColorFilter.colorMatrix(
                ColorMatrix(
                    floatArrayOf(
                        -0.88f, 0f, 0f, 0f, 232f,
                        0f, -0.88f, 0f, 0f, 232f,
                        0f, 0f, -0.88f, 0f, 232f,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
            )
        }
    }

    fun copyAiLocator(includePreviousPage: Boolean = false) {
        val locator = AiLocatorHelper.buildLocator(
            relativePath = document.relativePath,
            pageIndex = currentPageIndex,
            totalPages = pageCount.coerceAtLeast(1),
            includePreviousPage = includePreviousPage
        )
        AiLocatorHelper.copyToClipboard(context, locator, showToast = false)
        scope.launch {
            snackbarHostState.currentSnackbarData?.dismiss()
            val result = snackbarHostState.showSnackbar(
                message = "已复制：$locator",
                actionLabel = "打开 Gemini",
                duration = SnackbarDuration.Short
            )
            if (result == SnackbarResult.ActionPerformed) AiLocatorHelper.openGeminiApp(context)
        }
    }

    val listState = rememberLazyListState(initialFirstVisibleItemIndex = document.lastReadPageIndex.coerceAtLeast(0))
    val pagerState = rememberPagerState(
        initialPage = currentPageIndex.coerceIn(0, (pageCount - 1).coerceAtLeast(0)),
        pageCount = { pageCount.coerceAtLeast(1) }
    )
    val visibleVerticalIndex by remember { derivedStateOf { listState.firstVisibleItemIndex } }

    LaunchedEffect(visibleVerticalIndex, scrollMode, pageCount) {
        if (scrollMode == ReaderScrollMode.VERTICAL && pageCount > 0) {
            currentPageIndex = visibleVerticalIndex.coerceIn(0, pageCount - 1)
        }
    }
    LaunchedEffect(pagerState.currentPage, scrollMode, pageCount) {
        if (scrollMode == ReaderScrollMode.PAGED && pageCount > 0) {
            currentPageIndex = pagerState.currentPage.coerceIn(0, pageCount - 1)
        }
    }
    LaunchedEffect(scrollMode, pageCount) {
        if (pageCount > 0) {
            val target = currentPageIndex.coerceIn(0, pageCount - 1)
            if (scrollMode == ReaderScrollMode.VERTICAL) listState.scrollToItem(target)
            else pagerState.scrollToPage(target)
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(canvasBackground)
            .onSizeChanged { viewportSize = it }
    ) {
        when {
            loadError != null -> {
                Box(modifier = Modifier.fillMaxSize().padding(32.dp), contentAlignment = Alignment.Center) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text(text = loadError.orEmpty(), color = chromeContent)
                        TextButton(onClick = onBack) { Text("返回书架") }
                    }
                }
            }
            pageCount == 0 -> {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(color = MaterialTheme.colorScheme.primary, strokeWidth = 2.dp)
                }
            }
            else -> {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .pointerInput(Unit) {
                            detectTapGestures(
                                onTap = { isFullscreen = !isFullscreen },
                                onDoubleTap = {
                                    if (zoomScale > 1.05f) {
                                        zoomScale = 1f
                                        panOffset = Offset.Zero
                                    } else {
                                        zoomScale = 2f
                                    }
                                }
                            )
                        }
                        .pointerInput(viewportSize) {
                            awaitEachGesture {
                                awaitFirstDown(requireUnconsumed = false)
                                do {
                                    val event = awaitPointerEvent()
                                    val pressedCount = event.changes.count { it.pressed }
                                    val zoomChange = event.calculateZoom()
                                    val panChange = event.calculatePan()
                                    val shouldHandle = pressedCount >= 2 || zoomScale > 1.02f
                                    if (shouldHandle && (zoomChange != 1f || panChange != Offset.Zero)) {
                                        val nextScale = (zoomScale * zoomChange).coerceIn(1f, 3.5f)
                                        if (nextScale <= 1.02f) {
                                            zoomScale = 1f
                                            panOffset = Offset.Zero
                                        } else {
                                            zoomScale = nextScale
                                            val maxX = ((nextScale - 1f) * viewportSize.width * 0.5f).coerceAtLeast(0f)
                                            val maxY = ((nextScale - 1f) * viewportSize.height * 0.5f).coerceAtLeast(0f)
                                            panOffset = Offset(
                                                x = (panOffset.x + panChange.x).coerceIn(-maxX, maxX),
                                                y = (panOffset.y + panChange.y).coerceIn(-maxY, maxY)
                                            )
                                        }
                                        event.changes.forEach { it.consume() }
                                    }
                                } while (event.changes.any { it.pressed })
                            }
                        }
                        .graphicsLayer {
                            scaleX = zoomScale
                            scaleY = zoomScale
                            translationX = panOffset.x
                            translationY = panOffset.y
                        }
                ) {
                    if (scrollMode == ReaderScrollMode.VERTICAL) {
                        LazyColumn(
                            state = listState,
                            userScrollEnabled = zoomScale <= 1.02f,
                            contentPadding = PaddingValues(vertical = if (isFullscreen) 12.dp else 76.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier.fillMaxSize()
                        ) {
                            items(count = pageCount, key = { it }) { pageIndex ->
                                PdfPageCard(
                                    rendererHolder = rendererHolder,
                                    pageIndex = pageIndex,
                                    targetWidthPx = targetRenderWidthPx,
                                    colorFilter = pageColorFilter,
                                    placeholderColor = if (paperTheme == ReaderPaperTheme.NIGHT) Color(0xFF1F2227) else StudyPalette.SoftGray,
                                    modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp)
                                )
                            }
                        }
                    } else {
                        HorizontalPager(
                            state = pagerState,
                            userScrollEnabled = zoomScale <= 1.02f,
                            modifier = Modifier.fillMaxSize()
                        ) { pageIndex ->
                            Box(
                                modifier = Modifier.fillMaxSize().padding(horizontal = 8.dp, vertical = if (isFullscreen) 8.dp else 72.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                PdfPageCard(
                                    rendererHolder = rendererHolder,
                                    pageIndex = pageIndex,
                                    targetWidthPx = targetRenderWidthPx,
                                    colorFilter = pageColorFilter,
                                    placeholderColor = if (paperTheme == ReaderPaperTheme.NIGHT) Color(0xFF1F2227) else StudyPalette.SoftGray,
                                    modifier = Modifier.fillMaxWidth()
                                )
                            }
                        }
                    }
                }
            }
        }

        // Modern floating capsule top bar
        AnimatedVisibility(
            visible = !isFullscreen,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .statusBarsPadding()
                .padding(horizontal = 12.dp, vertical = 8.dp)
        ) {
            Surface(
                color = chromeContainer,
                contentColor = chromeContent,
                shape = CircleShape,
                border = BorderStroke(0.75.dp, chromeBorder),
                shadowElevation = 3.dp
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().height(48.dp).padding(horizontal = 4.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "返回书架")
                    }
                    Text(
                        text = document.displayTitle,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    TextButton(onClick = { copyAiLocator(includePreviousPage = false) }) {
                        Icon(Icons.Outlined.AutoAwesome, contentDescription = "复制 AI 页码定位符", tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(16.dp))
                        Spacer(modifier = Modifier.width(4.dp))
                        Text(text = "AI", color = MaterialTheme.colorScheme.primary)
                    }
                    IconButton(onClick = { isFullscreen = true }) {
                        Icon(Icons.Outlined.Fullscreen, contentDescription = "全屏沉浸阅读")
                    }
                    Box {
                        IconButton(onClick = { showOverflowMenu = true }) {
                            Icon(Icons.Outlined.MoreVert, contentDescription = "更多阅读选项")
                        }
                        DropdownMenu(expanded = showOverflowMenu, onDismissRequest = { showOverflowMenu = false }) {
                            DropdownMenuItem(
                                text = { Text("复制本页及上页定位符") },
                                onClick = { showOverflowMenu = false; copyAiLocator(includePreviousPage = true) }
                            )
                            DropdownMenuItem(
                                text = { Text("打开 Gemini App") },
                                onClick = { showOverflowMenu = false; AiLocatorHelper.openGeminiApp(context) }
                            )
                            HorizontalDivider()
                            ReaderScrollMode.entries.forEach { mode ->
                                DropdownMenuItem(
                                    text = { Text((if (mode == scrollMode) "✓ " else "   ") + mode.label) },
                                    onClick = { showOverflowMenu = false; onScrollModeChange(mode) }
                                )
                            }
                            HorizontalDivider()
                            ReaderPaperTheme.entries.forEach { theme ->
                                DropdownMenuItem(
                                    text = { Text((if (theme == paperTheme) "✓ " else "   ") + "${theme.label}背景") },
                                    onClick = { showOverflowMenu = false; onPaperThemeChange(theme) }
                                )
                            }
                        }
                    }
                }
            }
        }

        // Modern floating capsule bottom page scrubber
        AnimatedVisibility(
            visible = !isFullscreen && pageCount > 0,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(horizontal = 16.dp, vertical = 14.dp)
        ) {
            Surface(
                color = chromeContainer,
                contentColor = chromeContent,
                shape = CircleShape,
                border = BorderStroke(0.75.dp, chromeBorder),
                shadowElevation = 3.dp
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text(text = "${currentPageIndex + 1} / $pageCount", style = MaterialTheme.typography.bodySmall, color = chromeMuted)
                    if (pageCount > 1) {
                        Slider(
                            value = currentPageIndex.toFloat(),
                            onValueChange = { value ->
                                val target = value.roundToInt().coerceIn(0, pageCount - 1)
                                if (target != currentPageIndex) {
                                    currentPageIndex = target
                                    scope.launch {
                                        if (scrollMode == ReaderScrollMode.VERTICAL) listState.scrollToItem(target)
                                        else pagerState.scrollToPage(target)
                                    }
                                }
                            },
                            valueRange = 0f..(pageCount - 1).toFloat(),
                            modifier = Modifier.weight(1f)
                        )
                    } else {
                        Spacer(modifier = Modifier.weight(1f))
                    }
                    Text(text = paperTheme.label, style = MaterialTheme.typography.bodySmall, color = chromeMuted)
                }
            }
        }

        AnimatedVisibility(
            visible = isFullscreen,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(12.dp)
        ) {
            Surface(
                color = chromeContainer.copy(alpha = 0.78f),
                contentColor = chromeContent,
                shape = CircleShape,
                border = BorderStroke(0.75.dp, chromeBorder)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { copyAiLocator(includePreviousPage = false) }) {
                        Icon(Icons.Outlined.AutoAwesome, contentDescription = "复制 AI 定位符", modifier = Modifier.size(18.dp))
                    }
                    IconButton(onClick = { isFullscreen = false }) {
                        Icon(Icons.Outlined.FullscreenExit, contentDescription = "退出全屏", modifier = Modifier.size(18.dp))
                    }
                }
            }
        }

        SnackbarHost(
            hostState = snackbarHostState,
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = if (isFullscreen) 18.dp else 76.dp)
        )
    }
}

@Composable
private fun PdfPageCard(
    rendererHolder: PdfRendererHolder,
    pageIndex: Int,
    targetWidthPx: Int,
    colorFilter: ColorFilter?,
    placeholderColor: Color,
    modifier: Modifier = Modifier
) {
    var bitmap by remember(rendererHolder, pageIndex) { mutableStateOf(rendererHolder.getCachedBitmap(pageIndex)) }
    var ratio by remember(rendererHolder, pageIndex) { mutableFloatStateOf(rendererHolder.getCachedAspectRatio(pageIndex) ?: (1f / 1.414f)) }

    LaunchedEffect(rendererHolder, pageIndex, targetWidthPx) {
        if (bitmap == null) {
            val rendered = rendererHolder.renderPage(pageIndex, targetWidthPx = targetWidthPx)
            if (rendered != null) {
                bitmap = rendered.bitmap
                ratio = rendered.aspectRatio
            }
        }
    }

    val currentBitmap = bitmap
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = if (currentBitmap == null) placeholderColor else Color.Transparent,
        shadowElevation = if (currentBitmap != null) 2.dp else 0.dp,
        modifier = modifier.aspectRatio(ratio.coerceIn(0.4f, 2.5f))
    ) {
        if (currentBitmap != null) {
            Image(
                bitmap = currentBitmap.asImageBitmap(),
                contentDescription = "第 ${pageIndex + 1} 页",
                contentScale = ContentScale.Fit,
                colorFilter = colorFilter,
                modifier = Modifier.fillMaxSize()
            )
        }
    }
}

private data class RenderedPage(val bitmap: Bitmap, val aspectRatio: Float)

private class PdfRendererHolder(private val file: File) {
    private val mutex = Mutex()
    private val isClosed = AtomicBoolean(false)
    private var pfd: ParcelFileDescriptor? = null
    private var renderer: PdfRenderer? = null
    private val ratios = mutableMapOf<Int, Float>()

    private val bitmapCache = object : LruCache<Int, Bitmap>(32 * 1024) {
        override fun sizeOf(key: Int, value: Bitmap): Int = value.byteCount / 1024
    }

    suspend fun open(): Int = withContext(Dispatchers.IO) {
        mutex.withLock {
            if (isClosed.get()) return@withLock 0
            if (renderer == null) {
                val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                pfd = descriptor
                renderer = PdfRenderer(descriptor)
            }
            renderer?.pageCount ?: 0
        }
    }

    fun getCachedBitmap(pageIndex: Int): Bitmap? = bitmapCache.get(pageIndex)
    fun getCachedAspectRatio(pageIndex: Int): Float? = ratios[pageIndex]

    suspend fun prefetchNeighbors(pageIndex: Int, targetWidthPx: Int) {
        for (neighbor in listOf(pageIndex + 1, pageIndex - 1)) {
            if (neighbor >= 0 && bitmapCache.get(neighbor) == null && !isClosed.get()) {
                renderPage(neighbor, targetWidthPx)
            }
        }
    }

    suspend fun renderPage(pageIndex: Int, targetWidthPx: Int): RenderedPage? =
        withContext(Dispatchers.IO) {
            mutex.withLock {
                if (isClosed.get()) return@withLock null
                val activeRenderer = renderer ?: return@withLock null
                if (pageIndex < 0 || pageIndex >= activeRenderer.pageCount) return@withLock null

                bitmapCache.get(pageIndex)?.let { cached ->
                    val ratio = ratios[pageIndex] ?: (cached.width.toFloat() / cached.height.toFloat())
                    return@withLock RenderedPage(cached, ratio)
                }

                activeRenderer.openPage(pageIndex).use { page ->
                    val scale = targetWidthPx.toFloat() / page.width.toFloat().coerceAtLeast(1f)
                    val bmpWidth = targetWidthPx.coerceIn(200, 2200)
                    val bmpHeight = (page.height * scale).roundToInt().coerceIn(200, 3200)
                    val ratio = page.width.toFloat() / page.height.toFloat().coerceAtLeast(1f)
                    ratios[pageIndex] = ratio

                    val bitmap = Bitmap.createBitmap(bmpWidth, bmpHeight, Bitmap.Config.ARGB_8888)
                    val canvas = Canvas(bitmap)
                    canvas.drawColor(AndroidColor.WHITE)
                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)

                    bitmapCache.put(pageIndex, bitmap)
                    RenderedPage(bitmap, ratio)
                }
            }
        }

    fun close() {
        if (!isClosed.compareAndSet(false, true)) return
        runCatching {
            bitmapCache.evictAll()
            renderer?.close()
            pfd?.close()
        }
        renderer = null
        pfd = null
    }
}
