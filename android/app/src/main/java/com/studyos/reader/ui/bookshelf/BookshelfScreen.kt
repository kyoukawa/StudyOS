package com.studyos.reader.ui.bookshelf

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.CloudSync
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.PhotoCamera
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.studyos.reader.data.QueueItem
import com.studyos.reader.model.DocumentSource
import com.studyos.reader.model.StudyDocument
import com.studyos.reader.model.SubjectTag

enum class BookshelfSort(val label: String) {
    RECENT("最近阅读"),
    SUBJECT("按科目"),
    NAME("按名称")
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BookshelfScreen(
    documents: List<StudyDocument>,
    selectedSubject: SubjectTag,
    searchQuery: String,
    sortOrder: BookshelfSort,
    isSyncing: Boolean,
    syncStatusText: String?,
    queueHead: QueueItem?,
    queuePendingCount: Int,
    queueLoading: Boolean,
    queueError: String?,
    queueOutboxCount: Int,
    snackbarHostState: SnackbarHostState,
    onSelectSubject: (SubjectTag) -> Unit,
    onSearchChange: (String) -> Unit,
    onSortChange: (BookshelfSort) -> Unit,
    onOpenDocument: (StudyDocument) -> Unit,
    onImportLocalPdf: () -> Unit,
    onOpenSyncSheet: () -> Unit,
    onDeleteDocument: (StudyDocument) -> Unit,
    onQuickCameraCapture: () -> Unit,
    onOpenQueueCapture: () -> Unit,
    onRefreshQueue: () -> Unit,
    onMarkQueueDone: () -> Unit,
    onRetryQueueOutbox: () -> Unit
) {
    var pendingDelete by remember { mutableStateOf<StudyDocument?>(null) }

    val filteredDocuments = remember(documents, selectedSubject, searchQuery, sortOrder) {
        val query = searchQuery.trim().lowercase()
        val matched = documents.filter { doc ->
            val subjectOk = selectedSubject == SubjectTag.ALL || doc.subject == selectedSubject
            val queryOk = query.isEmpty() ||
                doc.name.lowercase().contains(query) ||
                doc.relativePath.lowercase().contains(query) ||
                doc.subject.shortName.contains(query)
            subjectOk && queryOk
        }
        when (sortOrder) {
            BookshelfSort.RECENT -> matched.sortedWith(
                compareByDescending<StudyDocument> { it.lastReadAtMillis }
                    .thenByDescending { it.modifiedAtMillis }
            )
            BookshelfSort.SUBJECT -> matched.sortedWith(
                compareBy<StudyDocument> { it.subject.sortOrder }
                    .thenBy { it.name.lowercase() }
            )
            BookshelfSort.NAME -> matched.sortedBy { it.name.lowercase() }
        }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(hostState = snackbarHostState) },
        containerColor = MaterialTheme.colorScheme.background,
        floatingActionButton = {
            ExtendedFloatingActionButton(
                onClick = onQuickCameraCapture,
                icon = { Icon(Icons.Outlined.PhotoCamera, contentDescription = null) },
                text = { Text("拍照入队") },
                containerColor = MaterialTheme.colorScheme.primary,
                contentColor = MaterialTheme.colorScheme.onPrimary,
                shape = CircleShape
            )
        },
        topBar = {
            TopAppBar(
                title = {
                    Text(text = "StudyOS", style = MaterialTheme.typography.headlineSmall)
                },
                actions = {
                    Surface(
                        shape = CircleShape,
                        color = MaterialTheme.colorScheme.surface,
                        border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant)
                    ) {
                        Row(modifier = Modifier.padding(horizontal = 4.dp)) {
                            IconButton(onClick = onImportLocalPdf) {
                                Icon(Icons.Outlined.Add, contentDescription = "导入本地 PDF")
                            }
                            IconButton(onClick = onOpenSyncSheet) {
                                Icon(Icons.Outlined.CloudSync, contentDescription = "Google Drive 同步设置")
                            }
                        }
                    }
                    Spacer(modifier = Modifier.width(12.dp))
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background,
                    titleContentColor = MaterialTheme.colorScheme.onBackground
                )
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
        ) {
            if (isSyncing) {
                LinearProgressIndicator(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp).clip(CircleShape),
                    color = MaterialTheme.colorScheme.primary,
                    trackColor = MaterialTheme.colorScheme.surfaceVariant
                )
            }
            if (isSyncing && !syncStatusText.isNullOrBlank()) {
                Text(
                    text = syncStatusText,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 6.dp)
                )
            }

            QueueHeadBannerCard(
                headItem = queueHead,
                pendingCount = queuePendingCount,
                isLoading = queueLoading,
                errorText = queueError,
                outboxCount = queueOutboxCount,
                onRefresh = onRefreshQueue,
                onMarkDone = onMarkQueueDone,
                onOpenCapture = onOpenQueueCapture,
                onRetryOutbox = onRetryQueueOutbox
            )

            OutlinedTextField(
                value = searchQuery,
                onValueChange = onSearchChange,
                placeholder = { Text("搜索讲义、专题或科目") },
                leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null, modifier = Modifier.size(18.dp)) },
                trailingIcon = {
                    if (searchQuery.isNotEmpty()) {
                        IconButton(onClick = { onSearchChange("") }) {
                            Icon(Icons.Outlined.Close, contentDescription = "清除搜索", modifier = Modifier.size(18.dp))
                        }
                    }
                },
                singleLine = true,
                shape = RoundedCornerShape(16.dp),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedBorderColor = MaterialTheme.colorScheme.primary,
                    unfocusedBorderColor = MaterialTheme.colorScheme.outlineVariant,
                    focusedContainerColor = MaterialTheme.colorScheme.surface,
                    unfocusedContainerColor = MaterialTheme.colorScheme.surface
                ),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .padding(top = 6.dp, bottom = 10.dp)
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                SubjectTag.shelfFilters.forEach { tag ->
                    val selected = selectedSubject == tag
                    FilterChip(
                        selected = selected,
                        onClick = { onSelectSubject(tag) },
                        shape = CircleShape,
                        label = { Text(text = tag.shortName, style = MaterialTheme.typography.labelMedium) },
                        colors = FilterChipDefaults.filterChipColors(
                            selectedContainerColor = MaterialTheme.colorScheme.primary,
                            selectedLabelColor = MaterialTheme.colorScheme.onPrimary,
                            containerColor = MaterialTheme.colorScheme.surface,
                            labelColor = MaterialTheme.colorScheme.onSurfaceVariant
                        ),
                        border = FilterChipDefaults.filterChipBorder(
                            enabled = true,
                            selected = selected,
                            borderColor = MaterialTheme.colorScheme.outlineVariant,
                            selectedBorderColor = MaterialTheme.colorScheme.primary
                        )
                    )
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 22.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "${filteredDocuments.size} 份资料",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    BookshelfSort.entries.forEach { option ->
                        val active = sortOrder == option
                        Text(
                            text = option.label,
                            style = MaterialTheme.typography.bodySmall,
                            color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.clickable { onSortChange(option) }
                        )
                    }
                }
            }

            if (filteredDocuments.isEmpty()) {
                EmptyBookshelfState(
                    hasQuery = searchQuery.isNotBlank() || selectedSubject != SubjectTag.ALL,
                    onImportLocalPdf = onImportLocalPdf,
                    onOpenSyncSheet = onOpenSyncSheet
                )
            } else {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    items(items = filteredDocuments, key = { it.id }) { doc ->
                        DocumentCard(
                            document = doc,
                            onClick = { onOpenDocument(doc) },
                            onDeleteClick = { pendingDelete = doc }
                        )
                    }
                }
            }
        }
    }

    pendingDelete?.let { doc ->
        AlertDialog(
            onDismissRequest = { pendingDelete = null },
            title = { Text("移除本地缓存") },
            text = { Text("将从本机移除「${doc.displayTitle}」。云端原文件不受影响。") },
            confirmButton = {
                TextButton(onClick = { onDeleteDocument(doc); pendingDelete = null }) { Text("移除") }
            },
            dismissButton = {
                TextButton(onClick = { pendingDelete = null }) { Text("取消") }
            }
        )
    }
}

@Composable
private fun DocumentCard(
    document: StudyDocument,
    onClick: () -> Unit,
    onDeleteClick: () -> Unit
) {
    val progress = if (document.totalPages > 0) {
        ((document.lastReadPageIndex + 1).toFloat() / document.totalPages.toFloat()).coerceIn(0f, 1f)
    } else 0f

    val metaParts = buildList {
        add(document.subject.shortName)
        if (document.totalPages > 0) add("P.${document.lastReadPageIndex + 1}/${document.totalPages}")
        else if (document.lastReadPageIndex > 0) add("P.${document.lastReadPageIndex + 1}")
        if (document.formattedSize.isNotEmpty()) add(document.formattedSize)
        add(if (document.source == DocumentSource.LOCAL_IMPORT) "本地" else "离线")
    }

    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .clickable(onClick = onClick)
    ) {
        Column(modifier = Modifier.padding(horizontal = 16.dp, vertical = 14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    modifier = Modifier
                        .size(38.dp)
                        .clip(RoundedCornerShape(11.dp))
                        .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.10f)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Description,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(20.dp)
                    )
                }
                Spacer(modifier = Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = document.displayTitle,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        color = MaterialTheme.colorScheme.onSurface
                    )
                    Spacer(modifier = Modifier.height(3.dp))
                    Text(
                        text = metaParts.joinToString(" · "),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                IconButton(onClick = onDeleteClick) {
                    Icon(
                        imageVector = Icons.Outlined.DeleteOutline,
                        contentDescription = "移除本地文件",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }
            if (progress > 0f) {
                Spacer(modifier = Modifier.height(10.dp))
                LinearProgressIndicator(
                    progress = { progress },
                    modifier = Modifier.fillMaxWidth().height(3.dp).clip(CircleShape),
                    color = MaterialTheme.colorScheme.primary,
                    trackColor = MaterialTheme.colorScheme.surfaceVariant
                )
            }
        }
    }
}

@Composable
private fun EmptyBookshelfState(
    hasQuery: Boolean,
    onImportLocalPdf: () -> Unit,
    onOpenSyncSheet: () -> Unit
) {
    Box(
        modifier = Modifier.fillMaxSize().padding(horizontal = 32.dp),
        contentAlignment = Alignment.Center
    ) {
        Surface(
            shape = RoundedCornerShape(22.dp),
            color = MaterialTheme.colorScheme.surface,
            border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant)
        ) {
            Column(
                modifier = Modifier.padding(28.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Text(
                    text = if (hasQuery) "没有匹配的资料" else "书架还是空的",
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.onSurface
                )
                Text(
                    text = if (hasQuery) "试试更换科目筛选或清空搜索词。" else "可直接导入手机里的 PDF，或配置 Google Drive 只读同步。",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                if (!hasQuery) {
                    Spacer(modifier = Modifier.height(4.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        OutlinedButton(onClick = onImportLocalPdf, shape = CircleShape) { Text("导入本地 PDF") }
                        OutlinedButton(onClick = onOpenSyncSheet, shape = CircleShape) { Text("配置云端同步") }
                    }
                }
            }
        }
    }
}

@Composable
private fun QueueHeadBannerCard(
    headItem: QueueItem?,
    pendingCount: Int,
    isLoading: Boolean,
    errorText: String?,
    outboxCount: Int,
    onRefresh: () -> Unit,
    onMarkDone: () -> Unit,
    onOpenCapture: () -> Unit,
    onRetryOutbox: () -> Unit
) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp)
            .padding(top = 6.dp, bottom = 4.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (headItem != null) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Surface(
                            shape = CircleShape,
                            color = MaterialTheme.colorScheme.primary.copy(alpha = 0.12f)
                        ) {
                            Text(
                                text = "#1 队列",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                            )
                        }
                        Text(
                            text = "${headItem.subject} · ${headItem.kind}",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    Text(
                        text = "余 $pendingCount",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }

                Text(
                    text = headItem.title,
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    OutlinedButton(
                        onClick = onMarkDone,
                        shape = CircleShape
                    ) {
                        Text("已完成", style = MaterialTheme.typography.labelMedium)
                    }
                    TextButton(onClick = onOpenCapture) {
                        Text("+ 手动入队", style = MaterialTheme.typography.labelMedium)
                    }
                    Spacer(modifier = Modifier.weight(1f))
                    IconButton(onClick = onRefresh) {
                        Icon(
                            Icons.Outlined.Refresh,
                            contentDescription = "刷新学习队列",
                            modifier = Modifier.size(18.dp)
                        )
                    }
                }
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = if (isLoading) "正在同步学习队列…" else "学习队列已清空 · 点右下角拍照入队",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f)
                    )
                    IconButton(onClick = onRefresh) {
                        Icon(
                            Icons.Outlined.Refresh,
                            contentDescription = "刷新学习队列",
                            modifier = Modifier.size(18.dp)
                        )
                    }
                }
            }

            if (outboxCount > 0) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "有 $outboxCount 项待上传/补发",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.primary
                    )
                    TextButton(onClick = onRetryOutbox) {
                        Text("立即重试", style = MaterialTheme.typography.labelSmall)
                    }
                }
            } else if (!errorText.isNullOrBlank()) {
                Text(
                    text = errorText,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.error,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}
