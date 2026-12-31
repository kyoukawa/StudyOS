# StudyOS v2.5（iPadOS / iOS 通用 240Hz 矢量手写学习工作台 + Android 阅读端）

基于 **SwiftUI + PDFKit + 自研 InkEngine（Pure CoreGraphics / CATiledLayer）+ Vision + WidgetKit / ActivityKit / AppIntents** 构建的本地优先（Local-First）原生 iPadOS 与 iOS 通用学习工作台，配套轻量零手写 Android PDF 阅读端。iOS 工程采用 **XcodeGen（`project.yml`）** 声明式维护，**零第三方 SPM 依赖**，由 GitHub Actions 自动编译未签名 `.ipa` / `.apk` 并执行模拟器渲染断言与单元测试。

## v2.5 核心架构与特性

### 1. 纸感极简顶栏与 iPadOS / iOS 自适应交互（`TARGETED_DEVICE_FAMILY: "1,2"`）
- **单层 `48pt` 纯纸感顶栏**：单文稿未分屏状态下自动隐藏次级标签栏，去除常驻灰底与工具条嵌套框线，仅保留底部单像素发丝分割线；左侧同步状态圆点默认静默，仅在后台同步中、存在待补传笔迹或同步异常时显形。
- **直觉化高频入口**：内嵌扁平画笔条以圆点尺寸直接映射笔刷线宽；顶栏右侧直出**收藏本页（错题书签）**、**演算草稿纸**一键开关、`双开 / 比例` 菜单、一键 **`AI 定位`**（本页含离线交互卡片时自动亮起暖琥珀微标）以及去重后的单层平铺 `...` 更多菜单；双窗并排时自动收起顶栏重复页码胶囊，交由各窗 `36pt` 标签栏独立承载。
- **一键 AI 定位与导出菜单**：单击 `sparkles` 按钮即刻复制 `<relativePath> 第 X/Y 页` 页码定位符并触发当前页增量笔迹回传；长按可复制带批注高清页图、呼出离线 `<intelligent-ui>` 交互卡片、流式导出纯矢量批注 PDF 或调用系统分享。
- **阅读控制与防误操作**：`...` 菜单集成**缩放锁定**（联动 `autoScales` 与 `lockedScaleFactor`，分屏切换时自动重贴 PDF 栏宽）、连续滚动 / 单页翻页切换、仅 Apple Pencil 书写开关、同名 `.tex` 源码对照、批注页码整体平移（`±1` 页）以及**清空本页批注 + `.trash` 软删除一键恢复**。
- **iPhone 紧凑窄屏适配**：屏幕宽度 `< 580pt` 时自动切换为底部悬浮画笔坞与单窗专注阅读布局。

### 2. 对等多开双窗工作台与 `< 1ms` 同卷 CRDT 实时协同
- **左右完全对等双窗（`MultiDocumentWorkbench`）**：左窗（`leftPane`）与右窗（`rightPane`）地位完全对称，各自拥有独立的 `36pt` 多文稿标签条与页码记忆，适配 `280–429pt` 窄分屏；可任意关闭其中一窗保留另一窗继续阅读，焦点窗高亮显示、非焦点窗视觉自动降档。
- **阅读与做题黄金分屏**：支持一键 **`2:3 (40:60)` 同卷双开（左读原文 P · 右写阅读题 P+1）**，分割条采用 `8pt` 视觉宽度与 `24pt` 触控热区，支持 `25%–75%` 连续无级拖拽比例分配、iPadOS 原生多窗口（Split View / Stage Manager）及 `@SceneStorage` 窗口级快照自动恢复（无缝兼容旧版快照迁移）。
- **同页毫秒级合并与增量撤销**：双窗同时批注同一页 PDF 时，通过 `DrawingStore.publishLiveInkUpdate` 与 `StudyInkMerger`（基于时间戳与墓碑集合的 LWW-Element-Set CRDT）在内存层实时合并笔迹，不打断正在书写的湿墨；配合基于笔迹 UUID 的增量 `InkUndoCommand`，双窗并发 Undo / Redo 互不误删另一窗口的笔画。

### 3. 纯粹右侧四模板矢量演算草稿纸
- **零干扰纯演算侧栏**：彻底移除双栏伴学 JSON 耦合，右侧辅助栏纯粹聚焦手写演算（`DotGridScratchView`）；草稿顶栏对齐至 `36pt`，单文稿开启草稿模式时自动隐藏冗余左侧标签条，底部采用实底细描边分页条。
- **四模板双模式**：单次矢量批处理绘制**点阵、横线、方格、空白**四种学术纸张背景，同时支持可自由增页的独立演算本（`notebook_pN`）与自动绑定当前 PDF 页码的随页草稿（`margin_pN`），并支持套索选区跨栏摘录。

### 4. 自研 240Hz 零闪烁三层矢量笔迹引擎（`InkEngine`）
- **纯原生零空闲显存画布**：视图层零 `PKCanvasView`、零 `PKToolPicker`；顶层 `StudyInkCanvasView` 采用复用 `CAShapeLayer` 承载活动湿墨与橡皮光标（不实现 `draw(_:)`，零整页 `CABackingStore` 空闲显存占用，收到系统内存警告时自动驱逐冷页缓存）。
- **三层原子交接渲染（`StudyOSPageOverlayView`）**：
  - **底层（荧光笔衬底）**：`markerUnderlayView` 将半透明荧光笔统一压在墨水与印刷文字底层（Highlight Behind Ink），彻底杜绝荧光笔发灰遮字。
  - **中层（零淡入瓦片 + 增量矢量暂存）**：`StudyOSZeroFadeTiledLayer`（`512×512` 动态倍率瓦片，`fadeDuration = 0`）结合严格互斥的增量矢量暂存层，实现湿墨到成笔的单事务原子交接，落笔零瓦片失效、零笔画闪烁，1x / 2x / 4x 任意缩放刀锋清晰。
  - **顶层（240Hz 采样与防误触）**：采集 Coalesced + Predicted 触控点并经 One-Euro 滤波平滑；仅 Pencil 模式下手指平移、双指捏合缩放零拦截直达底层 `PDFView`，并内置 `0.55s` 笔间防误触迟滞。
- **解析几何橡皮、多边形套索与图形拟合**：
  - **双模橡皮**：支持整笔擦除与基于胶囊扫掠线段解析求交的**局部矢量拆分橡皮**（精准裁剪交叉线段并生成带收尖的新 UUID 残段，仅局部刷新脏瓦片）。
  - **多边形套索**：支持自由圈选、平移、缩放、复制、改色、删除，悬浮操作胶囊原生适配深色模式。
  - **Draw-and-Hold 图形拟合（`0.28s` 停顿）**：`StudyOSShapeRecognizer` 原生识别直线（`0°/15°/30°/45°/60°/90°` 角度吸附）、单箭头、双箭头、平面直角坐标系、矩形、三角形与圆/椭圆，并支持**两步分级 Undo**（第一步退回原始手绘笔画，第二步撤销整笔）。
- **`SINK` v2 编码与批注自愈**：`StudyInkCodec` 采用紧凑小端二进制格式持久化笔画与删除墓碑，自动无损迁移旧版 `PKDrawing` `.drawing` 文件；当 PDF 重新编译导致页码偏移时，支持基于页面文本 Trigram 相似度的批注自动重对齐。

### 5. 流式纯矢量 PDF 导出与离线混合 Vision OCR 检索
- **纯矢量批注 PDF 导出（`StudyVectorPDFExporter`）**：逐页流式保留原 PDF 矢量文字、图形与页面旋转 / CropBox，将手写笔画合成为原生 CoreGraphics 矢量路径，荧光笔独立包裹 `.multiply` 透明混合层，放大任意倍数均不失真。
- **离线混合全文检索（`StudyOCRIndexService`）**：在独立低优先级串行队列与 `autoreleasepool` 中融合 PDF 原生文本层、设备端 `Vision` 扫描件离线 OCR 与手写识别索引（4 秒防抖），统一驱动三合一导航面板（**目录大纲 / 页面缩略图 / 页内搜题**）与系统级 `CoreSpotlight` 搜索。

### 6. 双后端增量同步（Google Drive v3 & 局域网自托管）
- **Google Drive 增量同步**：基于系统原生 OAuth PKCE 登录与 Drive API v3 `changes.list` 增量拉取资料变更（自动过滤 `99_待清理旧版`、`GoodNotes`、`00_StudyOS笔迹回传`、`tex源码` 等非阅读目录，通过 `StableKeyBuilder` 归一化文件名以跨版本继承阅读进度与笔迹）。手写数据通过按文档单飞合并队列（Single-Flight Coalescing Queue）与 `OfflineUploadQueue` 断网补传队列分层回传至 `00_StudyOS笔迹回传`（`.drawing`、`.meta.json`、透明 `_ink.png`），内置远端 `md5Checksum` 基线比对，严防覆盖冲突。
- **局域网双向同步服务（`tools/kb_sync_server.py`）**：纯 Python 3 标准库实现的多线程 HTTP 同步服务端，支持 Bearer Token 鉴权、SHA-256 增量清单校验与分层笔迹上传。

### 7. Apple 原生系统生态集成（`WidgetKit` / `ActivityKit` / `AppIntents`）
- **灵动岛与锁屏实时活动（`ActivityKit`）**：内置 `StudyFocusLiveActivityWidget`，支持 25 分钟番茄专注、45 分钟套卷限时与正计时；灵动岛紧凑态实时展示当前页码 `P.x` 与系统低功耗计时器，展开态与锁屏横幅同步显示讲义标题与翻页进度条，支持一键结束或深链跳回当前页。
- **桌面、锁屏与待机小组件（`WidgetKit`）**：提供「继续上次学习」（支持桌面小/中号、锁屏矩形/行内及 iPhone 横屏 StandBy）与「收藏错题与书签」（桌面中/大号）小组件。
- **快捷指令、操作按钮与 Spotlight**：通过 `AppIntents` / `AppShortcutsProvider` 自动向系统快捷指令暴露「继续上次学习」「开启灵动岛刷题专注」「打开收藏错题」，可绑定至 iPhone 操作按钮（Action Button）、控制中心或 Siri；配合主屏图标长按快捷菜单与 `studyos://` 深链路由直达目标页。
- **iPadOS 18+ 全外观图标与五端 60-30-10 统一设计语言**：提供 100% 像素级同轮廓的 `1024×1024` 浅色满铺（`AppIcon.png`）、深色原生透明通道（`AppIcon-Dark.png`，`luminosity: dark`）与纯黑底灰度浮雕着色（`AppIcon-Tinted.png`，`luminosity: tinted`）三态图标；由 `StudySharedPalette` 统一驱动主应用、`AccentColor`、小组件、离线 `<intelligent-ui>` 卡片（`14px` 圆角与低眩光纸感底色）及 Android 阅读端的牛津岩蓝（`#255480` / `#64A2DC`）与暖纸/深岩灰（`#FAF9F5` / `#15171B`）Token。

## 仓库目录结构

| 目录 / 文件 | 模块职责 |
| :--- | :--- |
| `project.yml` | XcodeGen 工程声明（`StudyOS` 主应用、`StudyOSWidgets` 扩展、`StudyOSTests` 测试套件，iOS 17.0+ 通用目标） |
| `StudyOS/Sources/InkEngine/` | 自研 240Hz 矢量笔迹引擎：数据模型与解析几何橡皮（`StudyInkModel`）、CRDT 合并器（`StudyInkMerger`）、`SINK` v2 编解码（`StudyInkCodec`）、画布与套索交互（`StudyInkCanvasView`）、CoreGraphics 矢量渲染（`StudyInkRenderer`） |
| `StudyOS/Sources/Views/Workspace/` | 多文稿对等双窗工作台（`MultiDocumentWorkbench`）、`48pt` 纸感顶栏（`ReaderChromeOverlay`）、内嵌/悬浮画笔条（`StudyFloatingInkBar`）、悬浮玻璃资料侧栏（`FloatingSidebarView`）、AI 定位与操作菜单（`ReaderActionMenus`） |
| `StudyOS/Sources/Views/` | 三层零闪烁瓦片叠加层（`StudyOSInkTiledLayer`）、PDF 批注容器（`PDFAnnotatorView`）、四模板矢量演算草稿纸（`DotGridScratchView`）、0.28s 图形拟合器（`StudyOSShapeRecognizer`）、三合一目录/缩略图/OCR 搜题面板（`PDFNavigationViews`）、离线 IUI 交互卡片容器（`InteractiveCardWebView`） |
| `StudyOS/Sources/Services/` | 分层笔迹存储与缓存（`DrawingStore`）、流式矢量 PDF 导出（`StudyVectorPDFExporter`）、离线混合 Vision OCR 索引（`StudyOCRIndexService`）、Google Drive OAuth & 增量同步（`GoogleDriveAuthService` / `GoogleDriveSyncService`）、局域网同步（`KBSyncService`）、离线补传队列（`OfflineUploadQueue`）、灵动岛/Spotlight/快捷指令（`StudyOSPlatformFeatures`） |
| `StudyOS/Resources/Assets.xcassets/` | iPadOS 18+ 浅色 / 深色透明底 / 桌面灰度着色三态应用图标（`AppIcon.appiconset`）、统一全局强调色（`AccentColor.colorset`）及离线 `WebRuntime` 主题层 |
| `StudyOSWidgets/` & `StudySharedBridge/` | 跨端统一 60-30-10 共享色板（`StudySharedPalette`）、App Group 快照与深链桥接、桌面/锁屏/StandBy 小组件及灵动岛 Live Activity 扩展 |
| `StudyOSTests/` | 21 项 XCTest 自动化功能与离屏像素级渲染断言（覆盖多倍缩放清晰度、荧光笔衬底、图形拟合、套索、局部橡皮、CRDT 并发撤销、矢量导出、离线 OCR、快照迁移与软删除恢复） |
| `android/` | 轻量纯阅读版 Android 客户端（Kotlin + Jetpack Compose + Material 3 + 原生 `PdfRenderer`，`minSdk 26`，共享 Drive 目录规范与 AI 页码定位符） |
| `tools/kb_sync_server.py` & `tests/` | 纯 Python 标准库局域网双向同步服务端及 12 项自动化单元测试（`tests/test_kb_sync_server.py`） |
| `.github/workflows/` | 云端自动化工作流：未签名通用 `.ipa` 构建与 iPad 模拟器测试截图（`build-ipa.yml`）、Android Debug `.apk` 构建（`build-android-apk.yml`）及 TestFlight 预留模板 |

## 实测截图

> 以下截图均由 GitHub Actions `macos-15-intel` iPadOS 模拟器自动化运行与渲染断言生成。

### 1. 启动与空状态工作台
![启动与空状态](docs/screenshots/01-empty-launch.png)

### 2. 资料库悬浮侧边栏与科目筛选
![资料库侧边栏](docs/screenshots/02-sidebar-open.png)

### 3. 单层纸感顶栏与 PDF 手写阅读工作区
![PDF 阅读与顶栏](docs/screenshots/03-pdf-reader-toolbar.png)

### 4. CATiledLayer 1x / 2x / 4x 缩放清晰度与荧光笔底层渲染对比
![1x / 2x / 4x 缩放清晰度对比](docs/screenshots/04-zoom-1x-2x-4x-comparison.png)

### 5. Draw-and-Hold 0.28s 笔迹转几何形状拟合
![Draw-and-Hold 笔迹转形状](docs/screenshots/05-shape-recognition.png)

### 6. 多边形套索工具（命中、移动、缩放、复制、改色、删除）
![套索工具前后对比](docs/screenshots/06-lasso-before-after.png)

### 7. 双模矢量橡皮与增量 Undo / Redo 栈（局部脏瓦片刷新）
![双模橡皮与撤销重做](docs/screenshots/07-eraser-undo-redo.png)

## 云端构建、侧载安装与本地开发

### 1. GitHub Actions 自动构建产物
无需本地 Mac 或安装 Xcode，推送至 `main` 分支（或手动触发 `workflow_dispatch`）后：
- **iPadOS / iOS 通用安装包（`.github/workflows/build-ipa.yml`）**：自动在 `macos-15-intel` Runner 生成 Xcode 工程、编译 Release 未签名包并上传至 Actions Artifacts **`StudyOS-unsigned-ipa`**（内含 `StudyOS-unsigned.ipa`，集成 iPhone / iPad 主应用与 `StudyOSWidgets.appex` 小组件及灵动岛扩展），同时并行执行 iPad 模拟器 `StudyOSTests` 测试套件与实机场景截图回归（产物 `StudyOS-sim-screenshots` 与 `StudyOS-xcresult`）。
- **Android 阅读端安装包（`.github/workflows/build-android-apk.yml`）**：当 `android/` 目录变更时，在 `ubuntu-latest`（JDK 21 + Gradle 8.14.3）自动编译并上传 **`StudyOS-reader-debug-apk`**。

### 2. 免越狱免费侧载与跨端指南
- **Windows 11 免费侧载（Sideloadly + 7 天 Wi-Fi 自动续签）**：详见 [README-Windows-Sideloadly.md](README-Windows-Sideloadly.md)
- **macOS 轻量侧载（AltServer 局域网无线续签，无需 Xcode）**：详见 [README-Mac-AltServer.md](README-Mac-AltServer.md)
- **Android 纯阅读端配置与构建说明**：详见 [android/README.md](android/README.md)

### 3. 本地开发与自动化验证
```bash
# 1. 在 macOS 上由 project.yml 生成 StudyOS.xcodeproj
xcodegen generate

# 2. 运行局域网同步服务端 Python 单元测试（12 项）
python3 -m unittest discover -s tests -v

# 3. 启动本地局域网双向同步服务（可选）
STUDYOS_SYNC_TOKEN="your-secret-token" python3 tools/kb_sync_server.py \
  --root ~/StudyOS_Library \
  --host 0.0.0.0 \
  --port 8765
```

## 隐私安全与开源协议

- **严格脱敏（Zero PII & Zero Hardcoded Secrets）**：公开仓库源码不含任何硬编码 API Key、OAuth 客户端密钥、个人身份信息或私有本地绝对路径；运行期所有 Token 与密钥均仅存储于设备系统级 `Keychain`。只要侧载覆盖续签时不卸载应用且保持 Bundle ID `com.studyos.app` 不变，本地资料库、书签与手写批注均完整保留。
- **开源协议**：本项目采用 **MIT License (with No-Claude Addendum)** 许可协议，详见 [LICENSE](LICENSE)。
