# StudyOS Windows 11 免费侧载指南（Sideloadly）

所有编译工作继续交给 **GitHub Actions 云端 `macos-15` Runner** 生成未签名 `.ipa`，**Windows 11** 只负责用 **Sideloadly** 签名安装到 iPad（免费个人 Apple ID 即可，无需 Mac、无需 Xcode）。

---

## 1. 前置准备：安装官网版（非微软商店版）iTunes 与 iCloud

Sideloadly 依赖 Apple 传统桌面版驱动与 Anisette 验证组件，**微软商店版（Microsoft Store / UWP）采用沙盒打包，缺少 Sideloadly 所需的系统服务与 DLL，会导致识别不到设备或签名报错**。

1. 如果电脑上装过微软商店版 iTunes / iCloud，请先卸载。
2. 下载并安装 **Apple 官网独立 `.exe` 安装包**（直接从 [Sideloadly 官网](https://sideloadly.io/) 页面提供的官方直链下载最稳妥）：
   - **iTunes (64-bit .exe)**
   - **iCloud (非商店版 .exe)**
3. 安装完成后重启一次电脑，确保后台 Apple Mobile Device Service 正常运行。

---

## 2. 使用 Sideloadly 安装 `StudyOS-unsigned.ipa`

1. 前往 [sideloadly.io](https://sideloadly.io/) 下载并安装 Windows 版 **Sideloadly**。
2. 在 Windows 11 用 GitHub CLI（或网页 Actions → Artifacts）下载最新的 `StudyOS-unsigned-ipa`，解压得到 **`StudyOS-unsigned.ipa`**。
3. 用 USB 数据线连接 **iPad** 到电脑，解锁 iPad 并在弹窗上点击 **「信任此电脑」**（输入锁屏密码）。
4. 打开 **Sideloadly**：
   - 确认顶部设备栏已识别到你的 iPad。
   - 将 **`StudyOS-unsigned.ipa`** 直接拖入左侧的 **IPA** 图标框。
   - 在 **Apple ID** 栏填入你的免费个人 Apple ID（如开启双重认证，按提示输入 6 位验证码即可；也可勾选记住账号）。
   - 建议保持默认签名选项，点击 **Start** 等待约 20–60 秒完成签名与推送。

---

## 3. iPad 首次信任与开启开发者模式

1. 打开 **设置 → 通用 → VPN 与设备管理**，在「开发者 App」下找到你的 Apple ID 并点击 **「信任」**。
2. （iPadOS 16+）打开 **设置 → 隐私与安全性 → 开发者模式**，开启后按提示 **重启 iPad** 并确认启用。
3. 返回桌面即可打开 **StudyOS**，首次进入挂载 `StudyOS_Library`（`.studyos-ink/` 双向同步目录会自动维护）。

---

## 4. 7 天续签与 Wi-Fi 自动刷新

- 免费个人 Apple ID 签名的应用有效期为 **7 天**。
- **保留全部笔迹与数据**：只要**不要卸载 App** 且 Bundle ID 保持 `com.studyos.app`，每次覆盖续签后本地批注与设置都会完整保留。
- **可选 Wi-Fi 自动续签**：在 iTunes 中连线时勾选 iPad 的「通过 Wi-Fi 与此 iPad 同步」，并在 Sideloadly 开启 **Sideloadly Daemon**（系统托盘常驻）与 **Auto-refresh**。iPad 与 Windows 11 在同一局域网时即可自动续签；若长时间未连同网，重新插线点一次刷新即可。

---

## 5. 备用方案：AltServer for Windows

如果 Sideloadly 在你这台机器上偶发兼容性问题，也可以改用 [AltServer for Windows](https://altstore.io/)：同样要求**非微软商店版** iTunes 与 iCloud，安装后先给 iPad 装上 AltStore，再把 `StudyOS-unsigned.ipa` 传到 iPad 用 AltStore 打开安装。
