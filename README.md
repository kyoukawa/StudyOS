# StudyOS (Open Source Edition)

极简、本地优先、注意力优先的跨端学习资料工作台，包含 **iPadOS 手写批注端** 与 **Android 纯净阅读端**。

## 端与功能

### iPadOS 端（SwiftUI + PDFKit + PencilKit）
- **扁平科目资料库挂载**：直接挂载本地或同步的 `StudyOS_Library` 目录，支持科目筛选、搜索、最近打开与本地增量缓存。
- **PDFKit + PencilKit 原生批注**：120Hz 手写批注、`layer.sublayers` 递归高清倍率刷新、iOS 17.5+ `UIPencilInteraction`、双指轻点撤销、固定笔色条（黑/红/蓝/灰/荧光黄 + 笔宽记忆 + 一键橡皮）、仅 Apple Pencil 书写开关、多级 `PDFOutline` 目录跳转与后台线程序列化。
- **并发两阶段安全同步 & 离线队列**：Google Drive 上传/下载并发加速（4/6 通道 + 429/5xx 退避重试）、严格两阶段屏障（全部页面文件成功后才提交 `.meta.json`）、MD5/409/412 冲突另存副本不静默覆盖、持久化 `OfflineUploadQueue` 自动补传、书架与 AI 按钮 6pt 同步状态圆点。
- **StudyUI 声明式原生原型**：内置 `StudyUIDynamicCard.swift`（9 种原语、容错 JSON 解析、双栏锚点联动与选择题复盘 `#Preview`）。
- **AI 协作定位符**：一键复制 `<relativePath> 第 X/Y 页`，配合 Gemini / 任意 OpenAI 兼容接口进行文档锚定答疑（密钥仅存系统 Keychain）。
- **离线 HTML / Markdown / TeX 预览**：内置轻量 `WKWebView` 与源码预览。
- **零 `.pbxproj` 工程**：使用 XcodeGen（`project.yml`）配合 GitHub Actions `macos-15` 自动打包未签名 `.ipa`。

### Android 端（Kotlin + Jetpack Compose + Material 3 + PdfRenderer）
- **纯净阅读器（零手写依赖）**：竖向滚动 / 单页翻页、双指缩放与双击 1x/2x、记忆上次阅读页码、纯白 / 纸感（`#F6F4EE`）/ 夜间反色模式、单击全屏沉浸阅读。
- **扁平科目书架**：对齐 iOS 科目结构（`01_语文`–`06_地理`、`00_总览与复盘`、`00_月考与复盘`、`08_阅读收藏`），自动忽略 `tex源码`、`99_待清理旧版`、`GoodNotes`、`00_StudyOS笔迹回传`。
- **一键 Google 账号登录与只读同步**：优先使用 Google Play Services `Identity.getAuthorizationClient`（系统原生账号选择弹窗，权限仅 `drive.readonly`，无需手动填 Token），无 GMS 机型可回退浏览器 OAuth 2.0 + PKCE，并支持直接导入本地 PDF 离线阅读。
- **极简「AI 按钮」**：一键复制 `<relativePath> 第 X/Y 页`（菜单内可选包含上一页，支持快捷跳转 Gemini App）。

## Google Drive OAuth 自配置

仓库**不包含**任何真实 Google Drive 文件夹 ID、OAuth Client ID、密钥或签名文件。使用云端同步前请自行配置：

1. 在 [Google Cloud Console](https://console.cloud.google.com/) 启用 **Google Drive API**，创建 **OAuth 同意屏幕** 并添加只读 scope：`https://www.googleapis.com/auth/drive.readonly`。
2. **iPadOS 端**：创建 **iOS** OAuth 2.0 客户端 ID，将占位符 `YOUR_IOS_OAUTH_CLIENT_ID` 替换进 `StudyOS/Info.plist` 与 `StudyOS/Sources/Services/GoogleDriveAuthService.swift`。
3. **Android 端**：创建 **Android** OAuth 2.0 客户端 ID（填入你的包名 `com.studyos.reader.debug` / `com.studyos.reader` 与对应 keystore 的 SHA-1 指纹），并在 App 设置页的「高级设置」中填入你的根目录 Folder ID（默认示例 `StudyOS_Library`）。

## 本地构建

### iPadOS（macOS / GitHub Actions）
```bash
xcodegen generate
xcodebuild -project StudyOS.xcodeproj -scheme StudyOS -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
```
仓库内 `.github/workflows/build-ipa.yml` 可在 `macos-15` 上直接产出未签名 `StudyOS-unsigned.ipa`。

### Android（JDK 21 + Android SDK）
```bash
cd android
gradle :app:assembleDebug
```
或推送到 GitHub 触发 `.github/workflows/build-android-apk.yml` 获取 `StudyOS-reader-debug-apk`。

## License

本项目采用 **[MIT + No-Claude 自定义协议](LICENSE)**：在标准 MIT License 基础上附加 **No-Claude Addendum**，明确禁止将本项目用于 Claude / Anthropic 相关的模型训练、抓取、生成、集成或衍生用途。

> 说明：由于包含额外限制条款，本协议属于**自定义 MIT 修订版**，并非严格意义上的 OSI 标准 MIT 协议。
