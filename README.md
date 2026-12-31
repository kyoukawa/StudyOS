# StudyOS v2.5

专为 **iPad / iPhone** 打造的极简无干扰 PDF 手写学习工作台（同时提供轻量 **Android** 阅读端）。免费开源、本地优先、无广告，配合 Apple Pencil 随时刷题批注、同卷双开与云端同步。

> **快速导航**：[功能亮点](#功能亮点) · [界面预览](#v25-界面预览) · [安装教程](#安装教程) · [快速上手](#快速上手) · [常见问题](#常见问题) · [技术架构与开发文档 →](README-Technical.md)

---

## 功能亮点

- **纸感极简手写阅读**：单行清爽顶栏，打开讲义即刻书写；提供 3 支自定义笔刷、不遮字的底层荧光笔、局部/整笔双模橡皮与圈选套索；画完直线、箭头、矩形或圆后**停顿 0.3 秒**自动变规整。
- **同卷 2:3 双开 & 独立演算草稿纸**：一键把同一份试卷「左读题干 · 右写解答」并排打开，也可随时呼出右侧点阵 / 横线 / 方格 / 空白草稿纸演算，分屏比例支持自由拖动。
- **一键 AI 定位 & 离线交互卡片**：轻点顶部 ✨ 即可复制当前讲义页码定位并回传笔迹，直接发给 AI 助教问错题；长按还能复制带批注页图、打开离线交互卡片或导出高清批注 PDF。
- **错题收藏、离线搜题与专注计时**：顶栏一键收藏重点错题页；支持目录跳转、缩略图与扫描版 PDF 离线搜字；内置 25 分钟番茄 / 45 分钟套卷灵动岛专注计时与桌面小组件。
- **云端 & 局域网同步**：支持 Google Drive 自动增量同步，也支持局域网同步电脑本地资料库；全面适配 iPadOS 18 浅色 / 深色 / 着色桌面图标。
- **配套 Android 阅读端**：轻量纯阅读版 Android 客户端，支持本地导入或同步同一套资料库，方便手机随时翻阅。

---

## v2.5 界面预览

> 以下截图均来自 StudyOS v2.5 iPadOS 模拟器实拍。

### 1. 极简纸感顶栏与 PDF 手写批注
![PDF 阅读与手写批注](docs/screenshots/03-pdf-reader-toolbar.png)

### 2. 同卷 2:3 双窗阅读与做题
![同卷双窗阅读与做题](docs/screenshots/09-dual-window-same-pdf.png)

### 3. 资料库侧边栏与科目筛选
![资料库悬浮侧边栏](docs/screenshots/02-sidebar-open.png)

<details>
<summary>展开查看：手写清晰度、图形拟合、套索与双模橡皮实测图（v2.5）</summary>

#### 1x / 2x / 4x 矢量缩放清晰度与荧光笔不遮字
![缩放清晰度对比](docs/screenshots/04-zoom-1x-2x-4x-comparison.png)

#### 停顿 0.3 秒自动图形拟合（直线 / 箭头 / 矩形 / 三角形 / 椭圆）
![笔迹转形状拟合](docs/screenshots/05-shape-recognition.png)

#### 套索圈选（移动 / 改色 / 复制 / 删除）
![套索工具](docs/screenshots/06-lasso-before-after.png)

#### 局部擦 / 整笔擦与撤销重做
![双模橡皮与撤销重做](docs/screenshots/07-eraser-undo-redo.png)

</details>

---

## 安装教程

无需购买开发者账号，也无需安装 Xcode，直接使用本仓库云端自动打包好的安装包即可免费安装。

### iPad / iPhone 安装（3 步完成）

#### 第 1 步：下载最新 `.ipa` 安装包
1. 打开 [**Releases（最新版本）**](https://github.com/kyoukawa/StudyOS/releases/latest) 页面。
2. 直接下载附件中的 **`StudyOS-unsigned.ipa`**（免登录即可下载；如需体验未发布的最新开发构建，也可到 **Actions → `Build Unsigned IPA` → Artifacts** 获取）。

#### 第 2 步：用电脑免费侧载到 iPad / iPhone（任选一种）
- **Windows 电脑（推荐 Sideloadly）**：安装官网版 iTunes/iCloud 与 [Sideloadly](https://sideloadly.io/)，数据线连上 iPad，拖入 `StudyOS-unsigned.ipa` 输入个人 Apple ID 点击 Start 即可安装。
  👉 详细图文步骤：[Windows 11 Sideloadly 安装与自动续签指南](README-Windows-Sideloadly.md)
- **macOS 电脑（推荐 AltServer / AltStore）**：安装轻量 [AltServer](https://altstore.io/)（无需 Xcode），给 iPad 装好 AltStore 后打开 `StudyOS-unsigned.ipa` 完成安装。
  👉 详细图文步骤：[macOS AltServer 安装与无线续签指南](README-Mac-AltServer.md)

#### 第 3 步：首次打开开启信任与开发者模式
1. 在 iPad / iPhone 打开 **设置 → 通用 → VPN 与设备管理**，找到你的 Apple ID 并点击 **「信任」**。
2. 打开 **设置 → 隐私与安全性 → 开发者模式**，开启后按提示 **重启设备** 并确认。
3. 返回桌面点击 **StudyOS** 即可开始使用。

### Android 阅读端安装
1. 打开 [**Releases（最新版本）**](https://github.com/kyoukawa/StudyOS/releases/latest) 页面，直接下载 **`StudyOS-Reader-debug.apk`**。
2. 传到 Android 手机安装即可（详细配置见 [android/README.md](android/README.md)；最新开发构建也可在 **Actions → `Build Android Debug APK`** 下载）。

---

## 快速上手

1. **导入或同步资料**
   - 点击左上角侧边栏图标，可点 **`+`** 直接导入本地 PDF / Markdown / HTML 文件；
   - 或点右上角 **`...` → 设置** 登录 Google Drive（或连接局域网同步服务），自动拉取整个学习资料库。
2. **流畅手写批注**
   - 顶栏中间直接切换 3 支常用笔、荧光笔、橡皮与套索；**再次轻点或长按**已选中的工具即可调颜色、粗细与橡皮模式（局部擦 / 整笔擦）。
   - 画完直线、箭头、矩形、三角形或圆后**原地停顿 0.3 秒**，会自动规整为矢量图形；若想恢复原手绘笔画，点一次撤销即可。
3. **同卷双开 & 草稿演算**
   - 点击顶栏右侧 **双开图标**，一键开启 `2:3` 左读右写同卷双窗；长按可切换 `1:1`、`3:2` 等比例或拖动中间分割条微调。
   - 点击顶栏 **草稿纸图标**，随时展开右侧独立演算草稿纸，支持点阵、横线、方格、空白四种纸张。
4. **错题收藏 & 专注模式**
   - 点击顶栏 **书签图标** 一键收藏当前页（可在侧边栏「书签」或桌面小组件直达）。
   - 点击右上角 **`...`** 可开启 **25 分钟灵动岛专注**、进入 **专注全屏**、锁定页面缩放或切换连续滚动 / 单页翻页。
5. **联动 AI 助教问错题**
   - **单击 ✨**：一键复制当前页定位（`文件路径 第 X/Y 页`）并自动同步本页笔迹，粘贴给 AI 即可直接讲题。
   - **长按 ✨**：可复制带批注高清页图、打开离线交互学习卡片、导出高清批注 PDF 或系统分享（当本页存有离线交互卡片时，✨ 右上角会亮起暖琥珀小圆点）。

---

## 常见问题

- **免费 Apple ID 侧载 7 天到期后，手写笔记会丢吗？**
  不会。只要**不要卸载旧版 App**，每 7 天直接用 Sideloadly / AltStore 覆盖续签（开启 Wi-Fi 自动刷新后同局域网可自动续签），本地资料、书签与所有手写批注都会完整保留。
- **使用数据会上传到第三方服务器吗？**
  不会。StudyOS 为本地优先设计，所有手写批注保存在设备本地，仅在你主动启用 Google Drive 或自建局域网同步时与你的个人网盘/电脑同步；登录凭据全部存放在系统级 Keychain。
- **想了解底层笔迹引擎、架构设计或参与二次开发？**
  请查看完整技术文档：[README-Technical.md](README-Technical.md)。

---

## 开源协议

本项目采用 **MIT License (with No-Claude Addendum)** 许可协议，详见 [LICENSE](LICENSE)。
