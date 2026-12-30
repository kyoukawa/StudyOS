# StudyOS v2.0（iPadOS 本地优先学习与自研 240Hz 手写批注工作台）

基于 **SwiftUI + PDFKit + 自研 InkEngine（Pure CoreGraphics / CATiledLayer）** 构建的原生 iPadOS 文档中心学习工作台，采用 **XcodeGen (`project.yml`)** 工程定义、零外部 SPM 依赖，配合 GitHub Actions `macos-15-intel` Runner 自动编译未签名 `.ipa` 并运行 iPadOS 模拟器测试套件。

## v2.0 核心升级

- **自研 240Hz 矢量笔迹引擎（视图层零 `PKCanvasView` / `PKToolPicker`）**：新增 `StudyInkModel`、`StudyInkCodec`（`SINK` v2 二进制 + 旧版 `.pkdrawing` 无损双向兼容）、`StudyInkRenderer` 与 `StudyInkCanvasView`，支持 One-Euro 平滑滤波、变宽丝带笔锋、空间哈希 + `CATiledLayer` 纯 CoreGraphics 后台直绘、向量拆分局部橡皮、交互式套索（拖拽/缩放/改色/复制/摘录）以及 0.28s Draw-and-Hold 图形吸附（直线 15° 吸附、箭头、双向箭头、坐标轴、矩形、三角形、圆/椭圆）。
- **Highlight Behind Ink**：荧光笔（`.marker`）即使在笔迹数组中后于黑笔写入，双通道渲染依然强制压在黑笔与印刷字底层，阅读与批注互不遮挡。
- **极简统一顶栏 + 禅模式（Zen Focus）**：废除原 11 图标双模式栏与官方浮动工具盘，合并为单条自适应 Liquid Glass 顶栏（`UnifiedReaderTopBar` + 居中 `StudyFloatingInkBar`），支持一键收起至左上角禅模式胶囊；全站统一 `StudyDesign` tokens、`0.75pt` 细线与 `>=44×44pt` 触控热区。
- **双栏工作区 2.0（4 模式磁吸分屏）**：支持 `学案`（StudyUI 伴读）、`对照`（同 PDF 双页对照 / 跨 PDF 并排对比）、`演算`（点阵/方格/横线/空白 4 纸底草稿纸 + 套索摘录实时刷新条）与 `助教`（AI 对话）四种模式；分隔条支持 `38% / 50% / 62%` 磁吸停靠、轻触震动、双击 50:50 复位与左右互换。
- **Google Drive v3 无感增量同步 + CRDT 合并**：改用 `changes.list` 增量拉取并自动同步 `*.studyui.json`；引入 `lastUploadedMD5` 基准比对与 `StudyInkMerger` UUID 级 LWW CRDT 合并，根除误报 `_conflict_` 副本；配单飞上传合并队列、`remoteFileID` 单次 `PATCH` 缓存与 `NWPathMonitor` 静默补传。
- **StudyUI v2 热更新与一键生成**：新增 `targetDocumentKey` / `targetPage` / `revision` / `jumpToPage`（完全兼容 v1），支持规范化标题匹配、热更新保留作答状态、`StudyUIGeneratorService`（离线 `<50ms` + AI 生成）、局域网仅放行复合后缀 `*.studyui.json`，以及零依赖 Python CLI `tools/studyui_gen.py`（`.md` / `.tex` → `.studyui.json`）。

## 实测截图

> 以下截图均来自 GitHub Actions `macos-15-intel` iPadOS 模拟器真实运行与渲染断言。

### 1. 启动与空状态工作台
![启动与空状态](docs/screenshots/01-empty-launch.png)

### 2. CATiledLayer 双层渲染 1x / 2x / 4x 清晰度与 Highlight Behind Ink 对比
![1x / 2x / 4x 缩放清晰度对比](docs/screenshots/04-zoom-1x-2x-4x-comparison.png)

### 3. Draw-and-Hold 笔迹转形状拟合
![Draw-and-Hold 笔迹转形状](docs/screenshots/05-shape-recognition.png)

### 4. 套索工具（命中、移动、复制、改色、删除）
![套索工具前后对比](docs/screenshots/06-lasso-before-after.png)

### 5. 双模橡皮与 Undo/Redo 栈（局部脏瓦片刷新）
![双模橡皮与撤销重做](docs/screenshots/07-eraser-undo-redo.png)

## SDUI v1 热更新协议（`.studyui.json`）

完整的节点字段、样式 Token、状态机、条件渲染、动作管线及可直接复制的最小/完整示例，见：

- **[StudyUI JSON Schema v1 文档](docs/STUDYUI_JSON_SCHEMA.md)**

支持的组件概览：
- **布局与基础容器**：`vstack` / `hstack` / `zstack` / `grid` / `scroll` / `split`（左右独立滚动 + 可拖拽分割线）/ `card` / `divider` / `spacer` / `badge`
- **经典学习组件**：`quote` / `highlight` / `collapse` / `quiz` / `noteArea`（点阵 PencilKit 画布）
- **新增通用学习组件**：`tabs` / `segmented`、`callout`（`tip` / `warning` / `keyPoint`）、`checklist`、`flashcard`、`fillBlank` / `cloze`、`table`、`kvList`、`progressBar`、`stepper` / `counter`、`steps` / `timeline`、`formula`、`image`、`button` / `actionRow`
- **向后兼容**：所有既有 `.studyui.json`（含双栏讲义格式）均可无缝解码与渲染；未来新增但旧版 IPA 未识别的 `type` 会自动降级为 `.unknown`，避免闪退。

## Google Drive 直连与根目录选择

StudyOS 内置公共 iOS OAuth Client ID（PKCE `S256` 授权，**无 `client_secret`**），安装 IPA 后即可一键连接 Google Drive：

1. **一键登录**：打开 **设置 → 同步 → 登录 Google Drive**，无需手动填写 Client ID 或密钥。
2. **自定义根目录**：首次登录成功后会自动弹出 **Google Drive 文件夹选择器**，可浏览并选择云端任意文件夹作为资料库根目录，或点击右上角新建文件夹（默认建议 `StudyOS_Library`）；源码中不含任何硬编码的个人文件夹 ID 或名称。
3. **最小必要权限 Scope**：仅申请 `drive.readonly`（读取资料库 PDF / Markdown / HTML / StudyUI）与 `drive.file`（回传 StudyOS 创建或管理的 `.drawing` 笔迹包）。
4. **Fork / 自建 GCP 项目说明**：如二次开发或面向公开用户分发，建议在 [Google Cloud Console](https://console.cloud.google.com/) 自建 iOS OAuth 客户端，配置 OAuth 同意屏幕（测试阶段将用户加入 **Test users**，或发布为 **In production** 以免受测试人数限制），并同步更新 `StudyOS/Sources/Services/GoogleDriveAuthService.swift` 中的 `clientID` / `callbackScheme` 与 `StudyOS/Info.plist` 中的 `CFBundleURLSchemes`。

## 构建、测试与侧载

### 1. GitHub Actions 编译与模拟器测试
推送到 `main` 后，`.github/workflows/build-ipa.yml` 会在 `macos-15-intel` Runner 上并行执行：
1. `build-unsigned-ipa`：生成未签名包 `StudyOS-unsigned.ipa`（位于 run **Artifacts → `StudyOS-unsigned-ipa`**）。
2. `simulator-smoke-test`：使用预编译 `xcodegen` 生成工程，预启动 iPadOS 模拟器并运行 `StudyOSTests` 功能测试与截图导出（**Artifacts → `StudyOS-sim-screenshots`**）。

### 2. 在 iPad 上侧载安装
1. **Sideloadly**（推荐首次上手）：在电脑安装官网版 iTunes / iCloud 与 [Sideloadly](https://sideloadly.io/)，连接 iPad，拖入 `StudyOS-unsigned.ipa`，输入 Apple ID 点击 **Start** 完成签名安装。
2. **AltStore**（支持局域网自动续签）：在 AltStore 中点击 `+` 导入 `StudyOS-unsigned.ipa`。
3. 首次打开前，前往 iPad **设置 → 通用 → VPN 与设备管理** 信任开发者证书；iPadOS 16+ 需在 **设置 → 隐私与安全性 → 开发者模式** 开启开发者模式。

### 3. Android 阅读器（配套端）
仓库同时保留了轻量 Android 端源码目录（`android/`），用于非 Apple Pencil 设备上的资料查阅与阅读同步，核心 240Hz 手写批注与双层矢量引擎以 iPadOS 原生端为准。

## 重要说明

- **7 天续签限制**：使用免费个人 Apple ID 侧载的应用每 7 天需要重新签名续签；只要 Bundle ID 不变且不卸载 App，本地笔迹与页面状态不会丢失。
- **隐私与密钥安全**：AI 助教支持任意 OpenAI 兼容接口，API Key 仅保存在设备系统 Keychain，仓库源码不含任何硬编码密钥、个人身份信息或私有云端路径。
