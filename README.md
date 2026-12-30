# StudyOS v2.3.1（iPadOS / iOS 通用学习与自研 240Hz 手写批注工作台 + Android 阅读端）

基于 **SwiftUI + PDFKit + 自研 InkEngine（Pure CoreGraphics / CATiledLayer）+ WidgetKit / ActivityKit / AppIntents** 构建的原生 iPadOS 与 iOS 通用学习工作台，采用 **XcodeGen (`project.yml`)** 工程定义、零外部 SPM 依赖，配合 GitHub Actions `macos-15-intel` Runner 自动编译未签名 `.ipa` 并运行自动化测试套件。

## v2.3.1 核心特性

- **iPadOS 与 iOS 通用架构（`TARGETED_DEVICE_FAMILY: "1,2"`）+ 极简菜单栏**：
  - 单文稿阅读状态下自动隐藏第二层多标签条，仅保留单条 `48pt` 自适应顶栏（左侧静默同步状态仅在同步中、待补传或异常时显形；中间无阴影扁平内嵌画笔条；右侧精简为 `双开 / 比例`、单击复制定位并快传笔迹的 `AI 定位` 及单层平铺 `...` 菜单）。
  - iPhone 紧凑屏幕自动切换为底部悬浮画笔坞与专注单窗阅读布局，单手触控更顺手。
- **多开文件平等双窗工作台 + `<1ms` 同卷双窗实时协同批注**：
  - 左/右双文稿窗口完全对称，各自拥有独立的 `34pt` 多文稿标签条与页码记忆；支持任意关闭其中一窗并保留另一窗作为主工作窗，右侧栏极简聚焦纯演算草稿纸（无冗余切换栏），并自动绑定当前焦点窗。
  - 支持一键 **`2:3 (40:60)` 同卷双开（左读原文 P · 右写阅读题 P+1）**、`25%–75%` 连续拖拽比例分配及 iPadOS 原生多窗口（Split View / Stage Manager）。
  - 两窗同开同一页时通过 `DrawingStore.publishLiveInkUpdate` + `StudyInkMerger` CRDT 在内存层毫秒级合并刷新，零丢笔、零互相抢页。
- **离线矢量 PDF 导出与 Vision 离线 OCR 检索**：
  - 支持将手写笔迹无损合成为离线矢量 PDF 导出分享，保持放大清晰度。
  - 内置基于系统 `Vision` 框架的离线 OCR 检索能力，无需联网即可检索扫描版讲义与 PDF 中的文本内容。
- **Scene 级状态恢复**：
  - 基于 Scene 生命周期自动持久化与恢复各窗口打开的标签页、分栏比例与阅读页码，切换多任务或重启后无缝续读。
- **灵动岛与锁屏实时活动（`ActivityKit`）**：
  - 内置 `StudyFocusLiveActivityWidget`，支持 25 分钟番茄专注、45 分钟套卷限时与正计时；灵动岛紧凑态实时展示当前页码 `P.x` 与零耗电原生计时器，展开态与锁屏横幅同步显示讲义标题、翻页进度条，并支持一键结束或深链跳回当前页。
- **桌面、锁屏与待机模式小组件（`WidgetKit`）**：
  - **继续上次学习**：支持桌面小号/中号、锁屏矩形/行内小组件及 iPhone 横屏待机（StandBy），一键回到上次阅读页或直接开启专注计时。
  - **收藏错题与书签**：支持桌面中号/大号小组件，逐行深链直达重点错题页。
- **系统级原生集成（`AppIntents` / `CoreSpotlight` / 桌面长按快捷菜单）**：
  - 自动向「快捷指令」暴露「继续上次学习」「开启灵动岛刷题专注」「打开收藏错题」，可直接绑定至 iPhone 操作按钮（Action Button）、控制中心或 Siri。
  - 自动将挂载讲义与书签错题写入系统 `CoreSpotlight` 索引，主屏下拉搜索关键词即可直达对应讲义页。
- **零闪烁矢量手写渲染 + 离线交互助教卡片（IUI）**：
  - 视图层零 `PKCanvasView` / `PKToolPicker`，采用零淡入 `CATiledLayer` + 增量矢量暂存层与湿墨→成笔单事务原子交接，根治写字笔画闪烁；支持 One-Euro 滤波、Highlight Behind Ink 荧光笔底层渲染、局部矢量拆分橡皮、多边形套索、0.28s 停顿图形拟合，以及 Google Drive v3 `changes.list` 增量同步与 AI 助教离线 `<intelligent-ui>` 交互卡片持久化回放。

## 实测截图

> 以下截图均来自 GitHub Actions `macos-15-intel` 模拟器真实运行与渲染断言。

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

## 构建与侧载说明

推送到 `main` 后，`.github/workflows/build-ipa.yml` 会自动产出两份通用安装包（位于 Actions Run **Artifacts -> `StudyOS-unsigned-ipa`**）：
1. `StudyOS-unsigned.ipa`：完整通用版（含 iPhone/iPad 主应用 + `StudyOSWidgets.appex` 小组件与灵动岛扩展）。
2. `StudyOS-lite-no-extensions-unsigned.ipa`：无扩展精简版（供免费个人 Apple ID 每周 10 个 App ID 配额用满时侧载使用）。

仓库同时包含轻量 Android 阅读端目录（`android/`）。源码中不含任何硬编码密钥、个人身份信息或私有本地路径。
