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
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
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
import kotlin.math.roundToInt

/**
 * 极简纯净 PDF 阅读器（零手写 / 无绘图画布依赖）。
 * 基于 Android 原生 `PdfRenderer`：
 * - 支持竖向连续滚动 / 单页左右翻页
 * - 双指缩放 + 双击切换 1x / 2x
 * - 记忆上次阅读页码（通过 `logicalKey`）
 * - 纯白 / 纸感浅色 / 夜间反色阅读模式
 * - 单击屏幕中央一键切换全屏沉浸阅读
 * - 极简「AI 按钮」一键复制 `<relativePath> 第 X/Y 页`（可选跳转 Gemini App）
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

    // Pinch/double-tap zoom state shared across the viewport
    var zoomScale by remember { mutableFloatStateOf(1f) }
    var panOffset by remember { mutableStateOf(Offset.Zero) }

    val rendererHolder = remember(document.localPath) { PdfRendererHolder(File(document.localPath)) }

    DisposableEffect(rendererHolder) {
        onDispose { rendererHolder.close() }
    }

    // Toggle system bars for immersive fullscreen reading
    DisposableEffect(isFullscreen) {
        val window = (context as? Activity)?.window
        val controller = window?.let { WindowCompat.getInsetsController(it, it.decorView) }
        if (controller != null) {
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            if (isFullscreen) {
                controller.hide(WindowInsetsCompat.Type.systemBars())
            } else {
                controller.show(WindowInsetsCompat.Type.systemBars())
            }
        }
        onDispose {
            controller?.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    LaunchedEffect(rendererHolder) {
        try {
            val count = rendererHolder.open()
            pageCount = count
            if (count > 0) {
                currentPageIndex = document.lastReadPageIndex.coerceIn(0, count - 1)
            }
        } catch (e: Exception) {
            loadError = "无法打开 PDF：${e.message ?: "文件可能已损坏"}"
        }
    }

    // Persist reading progress whenever current page changes
    LaunchedEffect(currentPageIndex, pageCount) {
        if (pageCount > 0) {
            onSaveProgress(currentPageIndex, pageCount)
        }
    }

    val canvasBackground = when (paperTheme) {
        ReaderPaperTheme.PURE_LIGHT -> StudyPalette.PureWhite
        ReaderPaperTheme.PAPER_LIGHT -> StudyPalette.PaperBackground
        ReaderPaperTheme.NIGHT -> StudyPalette.Charcoal
    }

    val chromeContainer = when (paperTheme) {
        ReaderPaperTheme.PURE_LIGHT -> StudyPalette.PureWhite.copy(alpha = 0.96f)
        ReaderPaperTheme.PAPER_LIGHT -> StudyPalette.PaperBackground.copy(alpha = 0.96f)
        ReaderPaperTheme.NIGHT -> Color(0xFF181818).copy(alpha = 0.96f)
    }

    val chromeContent = if (paperTheme == ReaderPaperTheme.NIGHT) {
        Color(0xFFEAEAEA)
    } else {
        StudyPalette.Ink
    }

    val chromeMuted = if (paperTheme == ReaderPaperTheme.NIGHT) {
        StudyPalette.MutedDark
    } else {
        StudyPalette.MutedLight
    }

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
            if (result == SnackbarResult.ActionPerformed) {
                AiLocatorHelper.openGeminiApp(context)
            }
        }
    }

    val listState = rememberLazyListState(
        initialFirstVisibleItemIndex = document.lastReadPageIndex.coerceAtLeast(0)
    )
    val pagerState = rememberPagerState(
        initialPage = currentPageIndex.coerceIn(0, (pageCount - 1).coerceAtLeast(0)),
        pageCount = { pageCount.coerceAtLeast(1) }
    )

    // Sync visible page index back to state
    val visibleVerticalIndex by remember {
        derivedStateOf { listState.firstVisibleItemIndex }
    }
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

    // Jump when switching modes so user stays on the exact same page
    LaunchedEffect(scrollMode, pageCount) {
        if (pageCount > 0) {
            val target = currentPageIndex.coerceIn(0, pageCount - 1)
            if (scrollMode == ReaderScrollMode.VERTICAL) {
                listState.scrollToItem(target)
            } else {
                pagerState.scrollToPage(target)
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(canvasBackground)
    ) {
        when {
            loadError != null -> {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(32.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Text(text = loadError.orEmpty(), color = chromeContent)
                        TextButton(onClick = onBack) { Text("返回书架") }
                    }
                }
            }
            pageCount == 0 -> {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(color = chromeContent, strokeWidth = 2.dp)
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
                        .pointerInput(Unit) {
                            detectTransformGestures { _, pan, zoom, _ ->
                                val nextScale = (zoomScale * zoom).coerceIn(1f, 3.5f)
                                if (nextScale <= 1.02f) {
                                    zoomScale = 1f
                                    panOffset = Offset.Zero
                                } else {
                                    zoomScale = nextScale
                                    val maxOffsetX = (nextScale - 1f) * 520f
                                    val maxOffsetY = (nextScale - 1f) * 760f
                                    panOffset = Offset(
                                        x = (panOffset.x + pan.x).coerceIn(-maxOffsetX, maxOffsetX),
                                        y = (panOffset.y + pan.y).coerceIn(-maxOffsetY, maxOffsetY)
                                    )
                                }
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
                            userScrollEnabled = zoomScale <= 1.05f,
                            contentPadding = PaddingValues(vertical = if (isFullscreen) 12.dp else 72.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier.fillMaxSize()
                        ) {
                            items(count = pageCount, key = { it }) { pageIndex ->
                                PdfPageCard(
                                    rendererHolder = rendererHolder,
                                    pageIndex = pageIndex,
                                    colorFilter = pageColorFilter,
                                    placeholderColor = if (paperTheme == ReaderPaperTheme.NIGHT) {
                                        Color(0xFF1F1F1F)
                                    } else {
                                        StudyPalette.SoftGray
                                    },
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 8.dp)
                                )
                            }
                        }
                    } else {
                        HorizontalPager(
                            state = pagerState,
                            userScrollEnabled = zoomScale <= 1.05f,
                            modifier = Modifier.fillMaxSize()
                        ) { pageIndex ->
                            Box(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .padding(horizontal = 8.dp, vertical = if (isFullscreen) 8.dp else 64.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                PdfPageCard(
                                    rendererHolder = rendererHolder,
                                    pageIndex = pageIndex,
                                    colorFilter = pageColorFilter,
                                    placeholderColor = if (paperTheme == ReaderPaperTheme.NIGHT) {
                                        Color(0xFF1F1F1F)
                                    } else {
                                        StudyPalette.SoftGray
                                    },
                                    modifier = Modifier.fillMaxWidth()
                                )
                            }
                        }
                    }
                }
            }
        }

        // Top minimal chrome
        AnimatedVisibility(
            visible = !isFullscreen,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.TopCenter)
        ) {
            Surface(
                color = chromeContainer,
                contentColor = chromeContent,
                shadowElevation = 0.dp
            ) {
                Column {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .statusBarsPadding()
                            .height(52.dp)
                            .padding(horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        IconButton(onClick = onBack) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                                contentDescription = "返回书架"
                            )
                        }
                        Text(
                            text = document.displayTitle,
                            style = MaterialTheme.typography.titleMedium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        // One-tap minimal AI locator button
                        TextButton(
                            onClick = { copyAiLocator(includePreviousPage = false) }
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.AutoAwesome,
                                contentDescription = "复制 AI 页码定位符",
                                tint = chromeContent,
                                modifier = Modifier.size(16.dp)
                            )
                            Spacer(modifier = Modifier.width(4.dp))
                            Text(text = "AI", color = chromeContent)
                        }
                        IconButton(onClick = { isFullscreen = true }) {
                            Icon(
                                imageVector = Icons.Outlined.Fullscreen,
                                contentDescription = "全屏沉浸阅读"
                            )
                        }
                        Box {
                            IconButton(onClick = { showOverflowMenu = true }) {
                                Icon(
                                    imageVector = Icons.Outlined.MoreVert,
                                    contentDescription = "更多阅读选项"
                                )
                            }
                            DropdownMenu(
                                expanded = showOverflowMenu,
                                onDismissRequest = { showOverflowMenu = false }
                            ) {
                                DropdownMenuItem(
                                    text = { Text("复制本页及上页定位符") },
                                    onClick = {
                                        showOverflowMenu = false
                                        copyAiLocator(includePreviousPage = true)
                                    }
                                )
                                DropdownMenuItem(
                                    text = { Text("打开 Gemini App") },
                                    onClick = {
                                        showOverflowMenu = false
                                        AiLocatorHelper.openGeminiApp(context)
                                    }
                                )
                                HorizontalDivider()
                                ReaderScrollMode.entries.forEach { mode ->
                                    DropdownMenuItem(
                                        text = {
                                            val prefix = if (mode == scrollMode) "✓ " else "   "
                                            Text("$prefix${mode.label}")
                                        },
                                        onClick = {
                                            showOverflowMenu = false
                                            onScrollModeChange(mode)
                                        }
                                    )
                                }
                                HorizontalDivider()
                                ReaderPaperTheme.entries.forEach { theme ->
                                    DropdownMenuItem(
                                        text = {
                                            val prefix = if (theme == paperTheme) "✓ " else "   "
                                            Text("$prefix${theme.label}背景")
                                        },
                                        onClick = {
                                            showOverflowMenu = false
                                            onPaperThemeChange(theme)
                                        }
                                    )
                                }
                            }
                        }
                    }
                    HorizontalDivider(
                        color = if (paperTheme == ReaderPaperTheme.NIGHT) {
                            StudyPalette.HairlineDark
                        } else {
                            StudyPalette.HairlineLight
                        }
                    )
                }
            }
        }

        // Bottom minimal page scrubber
        AnimatedVisibility(
            visible = !isFullscreen && pageCount > 0,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.BottomCenter)
        ) {
            Surface(
                color = chromeContainer,
                contentColor = chromeContent,
                shadowElevation = 0.dp
            ) {
                Column {
                    HorizontalDivider(
                        color = if (paperTheme == ReaderPaperTheme.NIGHT) {
                            StudyPalette.HairlineDark
                        } else {
                            StudyPalette.HairlineLight
                        }
                    )
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 20.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Text(
                            text = "${currentPageIndex + 1} / $pageCount",
                            style = MaterialTheme.typography.bodySmall,
                            color = chromeMuted
                        )
                        if (pageCount > 1) {
                            Slider(
                                value = currentPageIndex.toFloat(),
                                onValueChange = { value ->
                                    val target = value.roundToInt().coerceIn(0, pageCount - 1)
                                    if (target != currentPageIndex) {
                                        currentPageIndex = target
                                        scope.launch {
                                            if (scrollMode == ReaderScrollMode.VERTICAL) {
                                                listState.scrollToItem(target)
                                            } else {
                                                pagerState.scrollToPage(target)
                                            }
                                        }
                                    }
                                },
                                valueRange = 0f..(pageCount - 1).toFloat(),
                                modifier = Modifier.weight(1f)
                            )
                        } else {
                            Spacer(modifier = Modifier.weight(1f))
                        }
                        Text(
                            text = paperTheme.label,
                            style = MaterialTheme.typography.bodySmall,
                            color = chromeMuted
                        )
                    }
                }
            }
        }

        // Quiet floating exit button in fullscreen mode (top-right corner)
        AnimatedVisibility(
            visible = isFullscreen,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.TopEnd)
                .statusBarsPadding()
                .padding(12.dp)
        ) {
            Surface(
                color = chromeContainer.copy(alpha = 0.72f),
                contentColor = chromeContent,
                shape = RoundedCornerShape(20.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { copyAiLocator(includePreviousPage = false) }) {
                        Icon(
                            imageVector = Icons.Outlined.AutoAwesome,
                            contentDescription = "复制 AI 定位符",
                            modifier = Modifier.size(18.dp)
                        )
                    }
                    IconButton(onClick = { isFullscreen = false }) {
                        Icon(
                            imageVector = Icons.Outlined.FullscreenExit,
                            contentDescription = "退出全屏",
                            modifier = Modifier.size(18.dp)
                        )
                    }
                }
            }
        }

        SnackbarHost(
            hostState = snackbarHostState,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(bottom = if (isFullscreen) 16.dp else 68.dp)
        )
    }
}

@Composable
private fun PdfPageCard(
    rendererHolder: PdfRendererHolder,
    pageIndex: Int,
    colorFilter: ColorFilter?,
    placeholderColor: Color,
    modifier: Modifier = Modifier
) {
    var bitmap by remember(rendererHolder, pageIndex) {
        mutableStateOf(rendererHolder.getCachedBitmap(pageIndex))
    }
    var ratio by remember(rendererHolder, pageIndex) {
        mutableFloatStateOf(rendererHolder.getCachedAspectRatio(pageIndex) ?: (1f / 1.414f))
    }

    LaunchedEffect(rendererHolder, pageIndex) {
        if (bitmap == null) {
            val rendered = rendererHolder.renderPage(pageIndex, targetWidthPx = 1440)
            if (rendered != null) {
                bitmap = rendered.bitmap
                ratio = rendered.aspectRatio
            }
        }
    }

    val currentBitmap = bitmap
    Box(
        modifier = modifier
            .aspectRatio(ratio.coerceIn(0.4f, 2.5f))
            .background(if (currentBitmap == null) placeholderColor else Color.Transparent),
        contentAlignment = Alignment.Center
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

private data class RenderedPage(
    val bitmap: Bitmap,
    val aspectRatio: Float
)

/**
 * 线程安全的 `PdfRenderer` 封装：串行化打开/渲染页面并使用 LRU 内存缓存。
 */
private class PdfRendererHolder(private val file: File) {
    private val mutex = Mutex()
    private var pfd: ParcelFileDescriptor? = null
    private var renderer: PdfRenderer? = null
    private val ratios = mutableMapOf<Int, Float>()

    // Cache up to ~32 MB of rendered page bitmaps
    private val bitmapCache = object : LruCache<Int, Bitmap>(32 * 1024) {
        override fun sizeOf(key: Int, value: Bitmap): Int = value.byteCount / 1024
    }

    suspend fun open(): Int = withContext(Dispatchers.IO) {
        mutex.withLock {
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

    suspend fun renderPage(pageIndex: Int, targetWidthPx: Int): RenderedPage? =
        withContext(Dispatchers.IO) {
            mutex.withLock {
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
        runCatching {
            bitmapCache.evictAll()
            renderer?.close()
            pfd?.close()
        }
        renderer = null
        pfd = null
    }
}
