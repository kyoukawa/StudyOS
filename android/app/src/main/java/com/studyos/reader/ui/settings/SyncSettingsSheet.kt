package com.studyos.reader.ui.settings

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.studyos.reader.data.GoogleDriveAuthManager
import com.studyos.reader.model.DriveSyncConfig
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SyncSettingsSheet(
    rootFolderId: String,
    oauthClientId: String,
    isConnected: Boolean,
    userEmail: String,
    hasPlayServices: Boolean,
    lastSyncAtMillis: Long,
    isSyncing: Boolean,
    syncStatusText: String?,
    queueBaseUrl: String,
    queueTokenConfigured: Boolean,
    onGoogleSignIn: (fallbackClientId: String) -> Unit,
    onSaveAdvancedConfig: (folderId: String, clientId: String) -> Unit,
    onSaveQueueConfig: (baseUrl: String, token: String) -> Unit,
    onSignOut: () -> Unit,
    onTriggerSync: () -> Unit,
    onDismiss: () -> Unit
) {
    var folderIdDraft by remember(rootFolderId) { mutableStateOf(rootFolderId) }
    var clientIdDraft by remember(oauthClientId) { mutableStateOf(oauthClientId) }
    var queueUrlDraft by remember(queueBaseUrl) { mutableStateOf(queueBaseUrl) }
    var queueTokenDraft by remember { mutableStateOf("") }
    var showAdvanced by remember { mutableStateOf(!hasPlayServices) }

    val formattedLastSync = remember(lastSyncAtMillis) {
        if (lastSyncAtMillis <= 0L) "尚未同步"
        else SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.getDefault()).format(Date(lastSyncAtMillis))
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = MaterialTheme.colorScheme.background,
        shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.padding(horizontal = 4.dp)) {
                Text(text = "Google Drive", style = MaterialTheme.typography.headlineSmall)
                Text(
                    text = "与 iOS StudyOS 共用「${DriveSyncConfig.ROOT_FOLDER_NAME}」：同步 PDF 并上传拍照原件。",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Surface(
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surface,
                border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant)
            ) {
                Column(
                    modifier = Modifier.fillMaxWidth().padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = when {
                                    userEmail.isNotBlank() -> userEmail
                                    isConnected -> "已登录 Google 账号"
                                    else -> "未登录 Google 账号"
                                },
                                style = MaterialTheme.typography.titleMedium
                            )
                            Text(
                                text = "上次同步：$formattedLastSync",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        if (isConnected) {
                            TextButton(onClick = onSignOut) { Text("退出登录") }
                        }
                    }

                    Button(
                        onClick = { onGoogleSignIn(clientIdDraft) },
                        enabled = !isSyncing,
                        shape = CircleShape,
                        modifier = Modifier.fillMaxWidth().height(46.dp)
                    ) {
                        Text(if (isConnected) "重新授权 / 切换账号" else "使用 Google 账号登录")
                    }

                    if (isConnected) {
                        OutlinedButton(
                            onClick = onTriggerSync,
                            enabled = !isSyncing,
                            shape = CircleShape,
                            modifier = Modifier.fillMaxWidth().height(46.dp)
                        ) {
                            Text(if (isSyncing) "同步中…" else "立即同步云盘资料")
                        }
                    }

                    if (!syncStatusText.isNullOrBlank()) {
                        Text(text = syncStatusText, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurface)
                    }
                }
            }

            Surface(
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surface,
                border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant)
            ) {
                Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
                    TextButton(onClick = { showAdvanced = !showAdvanced }) {
                        Text(if (showAdvanced) "收起高级设置" else "高级设置")
                    }
                    AnimatedVisibility(visible = showAdvanced) {
                        Column(
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                            modifier = Modifier.padding(bottom = 8.dp)
                        ) {
                            OutlinedTextField(
                                value = folderIdDraft,
                                onValueChange = { folderIdDraft = it },
                                label = { Text("根目录 Folder ID") },
                                supportingText = { Text("默认：${DriveSyncConfig.DEFAULT_ROOT_FOLDER_ID}") },
                                singleLine = true,
                                shape = RoundedCornerShape(12.dp),
                                modifier = Modifier.fillMaxWidth()
                            )
                            if (!hasPlayServices) {
                                OutlinedTextField(
                                    value = clientIdDraft,
                                    onValueChange = { clientIdDraft = it },
                                    label = { Text("无 GMS 备用 OAuth Client ID") },
                                    placeholder = { Text("xxx.apps.googleusercontent.com") },
                                    supportingText = { Text("浏览器 PKCE 回调：${GoogleDriveAuthManager.REDIRECT_URI}") },
                                    singleLine = true,
                                    shape = RoundedCornerShape(12.dp),
                                    modifier = Modifier.fillMaxWidth()
                                )
                            }
                            Text(
                                text = "自动忽略：${DriveSyncConfig.EXCLUDED_FOLDER_NAMES.joinToString("、")}",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            OutlinedButton(
                                onClick = { onSaveAdvancedConfig(folderIdDraft, clientIdDraft) },
                                shape = CircleShape,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("保存设置")
                            }
                        }
                    }
                }
            }

            Surface(
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surface,
                border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant)
            ) {
                Column(
                    modifier = Modifier.fillMaxWidth().padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text(text = "学习队列（VPS）", style = MaterialTheme.typography.titleMedium)
                    OutlinedTextField(
                        value = queueUrlDraft,
                        onValueChange = { queueUrlDraft = it },
                        label = { Text("队列地址 Base URL") },
                        placeholder = { Text(DriveSyncConfig.DEFAULT_QUEUE_BASE_URL) },
                        singleLine = true,
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.fillMaxWidth()
                    )
                    OutlinedTextField(
                        value = queueTokenDraft,
                        onValueChange = { queueTokenDraft = it },
                        label = { Text(if (queueTokenConfigured) "Access Token（已保存，留空保留）" else "Access Token（可选）") },
                        visualTransformation = PasswordVisualTransformation(),
                        singleLine = true,
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.fillMaxWidth()
                    )
                    OutlinedButton(
                        onClick = {
                            onSaveQueueConfig(queueUrlDraft, queueTokenDraft)
                            queueTokenDraft = ""
                        },
                        shape = CircleShape,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("保存队列设置")
                    }
                }
            }

            Spacer(modifier = Modifier.height(2.dp))
            Text(
                text = "也可直接使用书架右上角「+」导入手机里的本地 PDF 离线阅读。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 4.dp)
            )
        }
    }
}
