# StudyOS（iPadOS 本地优先学习与手写批注工作台）

基于 **SwiftUI + PDFKit + PencilKit** 构建的原生 iPadOS 文档中心学习工作台，采用 **XcodeGen (`project.yml`)** 工程定义、零外部 SPM 依赖，配合 GitHub Actions `macos-15-intel` Runner 自动编译未签名 `.ipa` 并运行 iPadOS 模拟器测试套件。

## 核心亮点

- **双层矢量渲染（绕开 `PDFAnnotation`）**：采用 `CATiledLayer` 已提交笔迹层 + 实时 `PKCanvasView` 双层架构，在 1x / 2x / 4x 任意放大倍率下保持印刷字与笔迹刀锋清晰，完整兼容原生 `.drawing` 格式。
- **Highlight Behind Ink**：荧光笔（`.marker`）即使在笔迹数组中后于黑笔（`.pen`）写入，双通道渲染依然强制将其压在黑笔与印刷字底层，阅读和批注互不遮挡。
- **Draw-and-Hold 笔迹转形状**：支持直线（0° / 45° / 90° 自动吸附）、箭头、矩形/正方形、三角形、圆/椭圆拟合，输出规整矢量 `PKStroke`。
- **套索工具（Lasso）**：支持圈选命中 `PKDrawing.strokes`，执行移动、复制、改色与删除。
- **双模橡皮 + 撤销/重做**：支持整笔擦（`.vector`）与局部像素擦（`.bitmap`）切换、双指撤销 / 三指重做，以及局部脏瓦片（Dirty Rect）刷新。
- **手势零抢占 & Liquid Glass 原生 UI**：支持「仅 Apple Pencil 书写」模式（手指平滑滚动缩放、Pencil 直接书写），界面遵循 **X iOS 极简圆角美学**（60-30-10 低饱和配色、细线分隔、胶囊按钮、高对比度与 ≥44×44pt 触控热区）。
- **`.studyui.json` SDUI v1 热更新引擎**：无需重装 IPA 即可通过 JSON 驱动课堂双栏、折叠答案、交互式学习卡片与点阵 PencilKit 笔迹区，支持页面级 `state` 持久化、`when` 条件显隐、`actions` 组合动作与未知节点优雅降级（`schemaVersion` 兼容）。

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
