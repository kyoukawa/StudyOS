package com.studyos.reader.util

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast

/**
 * 与 iOS 端 `MainSplitView.copyCurrentPageReference` 严格对齐的 AI 定位符生成器。
 *
 * 标准格式（1-indexed 页码，无手写/草稿后缀）：
 * `<relativePath> 第 X/Y 页`
 * 可选包含上一页：
 * `<relativePath> 第 (X-1)–X/Y 页`
 */
object AiLocatorHelper {
    private const val GEMINI_PACKAGE = "com.google.android.apps.bard"
    private const val GEMINI_WEB_URL = "https://gemini.google.com/app"

    fun buildLocator(
        relativePath: String,
        pageIndex: Int,
        totalPages: Int,
        includePreviousPage: Boolean = false
    ): String {
        val page = (pageIndex + 1).coerceAtLeast(1)
        val total = totalPages.coerceAtLeast(1)
        return if (includePreviousPage && page > 1) {
            "$relativePath 第 ${page - 1}–$page/$total 页"
        } else {
            "$relativePath 第 $page/$total 页"
        }
    }

    fun copyToClipboard(context: Context, locator: String, showToast: Boolean = false) {
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(ClipData.newPlainText("StudyOS AI Locator", locator))
        if (showToast) {
            Toast.makeText(context, "已复制：$locator", Toast.LENGTH_SHORT).show()
        }
    }

    /**
     * 可选快速跳转 Gemini App；若未安装则回退至浏览器打开 Gemini 网页版。
     */
    fun openGeminiApp(context: Context): Boolean {
        val launchIntent = context.packageManager.getLaunchIntentForPackage(GEMINI_PACKAGE)
        if (launchIntent != null) {
            launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(launchIntent)
            return true
        }
        return runCatching {
            val webIntent = Intent(Intent.ACTION_VIEW, Uri.parse(GEMINI_WEB_URL)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(webIntent)
            true
        }.getOrDefault(false)
    }
}
