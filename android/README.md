# StudyOS 阅读版（Android）

极简纯阅读版 Android 工程，**零手写、无绘图画布依赖**，基于 Kotlin + Jetpack Compose + Material 3（黑白灰/纸感中性色板）+ Android 原生 `PdfRenderer`。

## 与 iOS 端对齐的规范

- Google Drive 根目录：`StudyOS_Library`（默认 ID：`YOUR_GOOGLE_DRIVE_ROOT_FOLDER_ID`）
- 扁平科目分类：`01_语文`–`06_地理`、`00_月考与复盘`、`08_阅读收藏`
- 自动忽略目录：`99_待清理旧版`、`GoodNotes`、`00_StudyOS笔迹回传`、`tex源码`
- AI 页码定位符：`<relativePath> 第 X/Y 页`（无手写/草稿后缀；菜单内可选复制上一页+本页）
- 逻辑键归一化（`StableKeyBuilder`）：剥离日期前缀与版本/页数后缀，资料更新后保留阅读进度

## 回到电脑后的收尾步骤

1. **配置 Google Drive OAuth（可选）**：
   - 在 Google Cloud Console 创建 **Android** OAuth 2.0 Client ID（包名 `com.studyos.reader.debug` / `com.studyos.reader` + 你的 SHA-1 签名指纹）。
   - 权限仅需只读：`https://www.googleapis.com/auth/drive.readonly`。
   - 目前同步骨架支持在 App 内设置页粘贴临时 access token 测试；正式登录可接入 Google Credential Manager / AppAuth。
   - 若暂不配置 OAuth，可直接使用书架右上角 `+` 导入本地 PDF 离线阅读。
2. **本地验证构建（可选）**：在 `android/` 目录执行 `gradle :app:assembleDebug`（JDK 17）。
3. **推送出包**：`git push` 到 `main` 后，独立的 GitHub Actions 工作流 `.github/workflows/build-android-apk.yml` 会自动编译并上传 `StudyOS-reader-debug-apk`（不会影响现有 iOS `build-ipa.yml`）。
