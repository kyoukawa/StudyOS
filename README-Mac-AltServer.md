# StudyOS 免费构建与侧载指南（2019 Intel Mac + iPad，无需 Xcode）

本指南专为 **2019 款 Intel MacBook Pro（i5 / 8GB / 128GB，不装 Xcode）** 定制：所有编译工作全部交给 **GitHub Actions 云端 `macos-15` Runner**，Mac 只负责轻量的 **AltServer** 签名与局域网自动续签，占用磁盘不到 100MB。

---

## 第一步：推送代码到私有 GitHub 仓库并下载 `.ipa`

1. 解压 `StudyOS-iPad-SwiftUI-v2.zip`，进入 `StudyOS` 文件夹。
2. **Windows 11 快捷推送**：在目录内打开 PowerShell，运行：
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\push-to-github.ps1
   ```
   **macOS / Linux 快捷推送**：在终端运行：
   ```bash
   chmod +x scripts/push-to-github.sh && ./scripts/push-to-github.sh
   ```
   > 若尚未登录 GitHub CLI，脚本会提示你先运行 `gh auth login`，再重新执行推送命令。
3. 打开 GitHub 私有仓库 → **Actions** → 等待 `Build Unsigned IPA` 运行完成（约 2–4 分钟）。
4. 在页面底部 **Artifacts** 下载 `StudyOS-unsigned-ipa`，解压得到 `StudyOS-unsigned.ipa`。

---

## 第二步：在 2019 Mac 上用 AltServer 安装 AltStore 与 StudyOS

1. 前往 [altstore.io](https://altstore.io/) 下载 macOS 版 **AltServer**，拖入「应用程序」并打开（顶部菜单栏会出现菱形图标）。
2. 用数据线将 **iPad** 连上 Mac，并在 iPad 上点击「信任此电脑」。
3. 点击 Mac 顶部菜单栏 **AltServer 图标 → Install AltStore → 选择你的 iPad**，输入你的 Apple ID 完成首次安装。
4. 在 iPad 上打开 **设置 → 通用 → VPN 与设备管理**，信任你的 Apple ID 开发者证书。
5. （iPadOS 16+）前往 **设置 → 隐私与安全性 → 开发者模式** 开启并重启 iPad。
6. 将下载好的 `StudyOS-unsigned.ipa` 通过 AirDrop 或 iCloud/文件 App 传到 iPad。
7. 在 iPad 上打开 **AltStore → My Apps → 左上角 `+`**，选择 `StudyOS-unsigned.ipa` 完成侧载安装。

---

## 第三步：开启 Wi-Fi 无线自动续签（告别 7 天手动重装）

- 免费个人 Apple ID 侧载的应用有效期为 **7 天**。
- 在 Mac 保持打开 **Finder**（勾选 iPad 的「连接到 Wi-Fi 时显示此 iPad」）且菜单栏常驻 **AltServer**，当 iPad 与 Mac 处于同一局域网时，AltStore 会后台自动续签 **StudyOS**，**本地 PencilKit 手写批注不会丢失**（只要不卸载 App 且 Bundle ID 保持 `com.studyos.app`）。

---

## 第四步：在 StudyOS 中开始学习

1. 打开 **StudyOS**，点击左侧栏顶部 **「挂载」**，选择 iPad 本地「文件」中的 `StudyOS_Library`。
2. 如需使用文档锚定 AI 助教，点击左侧栏右上角 **齿轮图标（设置）**，填写：
   - API Base URL：`https://api.deepseek.com/v1`（或任意 OpenAI 兼容接口）
   - 模型名：`deepseek-chat`
   - API Key：保存在 iPad 系统 Keychain，源码不含任何硬编码密钥。

---

## 常见问题（FAQ）

- **AltServer 提示找不到 Mail 插件？**
  新版 macOS（Sonoma/Sequoia）上的 AltServer 已无需旧版 Mail Plug-in；请确保使用官网最新版本，并确认 Mac 菜单栏已登录且 iPad 在 Finder 中开启 Wi-Fi 同步。
- **提示「需要开发者模式」？**
  仅在首次安装自签 App 时出现：iPad **设置 → 隐私与安全性 → 开发者模式 → 开启并重启**。
- **AltStore 遇到兼容问题想换备用方案？**
  可以直接在 Mac（或 Windows 11）下载 [Sideloadly](https://sideloadly.io/)，拖入 `StudyOS-unsigned.ipa` 连接 USB 一键安装；每 7 天插线点一次刷新即可，同样保留全部本地批注。
- **未来想免 7 天续签改用 TestFlight？**
  仓库内已预留 `.github/workflows/build-testflight.yml.example`（当前未启用），未来若开通 \$99/年 Apple Developer 账号，按文件顶部注释填入 6 个 GitHub Secrets 并去掉 `.example` 后缀即可自动打包上传 TestFlight。
