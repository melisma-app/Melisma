<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">
    <img src="docs/assets/promo/melisma-readme-hero.png" alt="Melisma — macOS 菜单栏环境色无缝融合与圆角缝隙消除" width="100%" />
  </a>
</p>

<h1 align="center">Melisma</h1>

<p align="center">
  <strong>让 macOS 菜单栏与圆角窗口无缝融为一体的原生环境色工具。</strong><br />
  64 阶 Display P3 渐变 · 画布色锚定 · 上下 28pt/32pt 圆角补全 · 零遥测 · 免费 GPL-3.0
</p>

<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">官网与交互预览</a> ·
  <a href="https://github.com/melisma-app/Melisma/releases/latest">下载 v1.2.0</a> ·
  <a href="#安装方式">Homebrew</a> ·
  <a href="#隐私说明">隐私说明</a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.ja.md">日本語</a> ·
  <strong>简体中文</strong> ·
  <a href="README.zh-Hant.md">繁體中文</a>
</p>

Melisma 会在显示器原生色域下采样当前活动窗口的顶部边缘，并在 macOS 菜单栏与窗口圆角后方绘制一层可穿透点击的 64 阶水平渐变——抹平应用标题栏与顶部边框之间的生硬割裂感，让画面自然连成一体。

---

## 效果预览

<p align="center">
  <img src="docs/assets/promo/melisma-before-after.png" alt="前后对比：默认半透明菜单栏与圆角壁纸漏光 vs Melisma 64 阶无缝融合" width="100%" />
</p>

<p align="center">
  <img src="docs/assets/promo/melisma-spectrum-strip.png" alt="四种 Display P3 模式：明暗分屏、Display P3 渐变波、双深色工作室、OLED 纯黑" width="100%" />
</p>

---

## 核心特性

- **64 阶两段式高斯轮廓**：窗口交界处保留细腻的横向色彩走向，菜单栏文字区则更柔和均匀，兼顾自然过渡与清晰可读性。
- **画布色锚定（Canvas Anchor）**：低频采样整个窗口（`64×40`），通过平坦度加权提取应用真实底色。即使网页放大或大图缩略图顶到窗口上沿，菜单栏亮度也依然稳固，仅以液态玻璃质感轻柔叠加实时色调，同时完整保留侧边栏与分屏（Split View）边界。
- **保彩对比度保护**：自动识别菜单栏文字极性（白色文字 / 黑色文字），压暗过亮的标题栏时不把彩色压成发灰的脏色。
- **壁纸漏光抑制**：实时检测菜单栏后方壁纸亮度（按列 p85），动态提升顶部不透明度，防止亮色壁纸从深色应用上方透出。
- **圆角缝隙补全（顶部 28pt / 底部 32pt）**：无需关闭 SIP，也不修改前台窗口本身，即可消除刘海屏与 OLED 屏幕上圆角外侧露出的壁纸小三角。
- **单层 Metal OKLab 弹簧辉光与纯色锁定**：在单个 Display P3 SDR `CAMetalLayer` 上通过 OKLab 临界阻尼弹簧与 1-LSB 抖动平滑过渡，收敛后 GPU/CPU 降至 0%；纯色标题栏零壁纸漏光。
- **智能突发（默认·空闲零截图）与实时串流**：
  - **智能突发（默认）**：事件驱动的单次整合 `SCScreenshotManager` 引擎，空闲时每秒 0 次截图、几乎不唤醒系统守护进程，且**不会触发 macOS 录屏指示器**。
  - **实时串流**：可选的 24fps 连续 `SCStream` 超低延迟引擎（开启期间 macOS 菜单栏会显示紫色录屏指示器）。
- **平滑主题淡入淡出**：切换浅色 / 深色外观时，菜单栏色彩平滑过渡无闪烁。
- **多显示器适配**：遵循“显示器具有单独的空间”设置，不会误涂无菜单栏的副屏。
- **纯原生、可审计**：零第三方依赖，仅 7 个纯 Swift 文件（AppKit / CoreGraphics / Metal / ScreenCaptureKit / CryptoKit）；零后台网络请求（仅在您手动点击“检查更新”时连接 GitHub）、零统计 SDK、Release 构建零 `/tmp` 写入。
- **多语言界面**：内置英语（默认）、简体中文、繁体中文、韩语、日语（`en` / `zh-Hans` / `zh-Hant` / `ko` / `ja`）。

---

## 系统要求

- **Apple Silicon** Mac（`arm64`）
- **macOS 15.0** 及以上
- **录屏权限**（仅在本地内存中读取活动窗口顶部色带，绝不上传或落盘）

---

## 安装方式

### 方式一：Homebrew Tap（推荐）

直接安装，无 Gatekeeper 隔离弹窗：

```bash
brew install --cask --no-quarantine melisma-app/tap/melisma
```

### 方式二：GitHub Releases（DMG）

> [!IMPORTANT]
> **为什么免费 DMG 会触发 Gatekeeper 提示**：Apple 公证（Notarization）需要每年 $99 的付费开发者账号，因此免费 GPL-3.0 版本采用 ad-hoc 签名发布。全部 7 个 Swift 源文件零依赖、零后台联网，可随时源码审计或直接 `./build.sh` 本地编译。

1. 前往 [Releases](https://github.com/melisma-app/Melisma/releases) 下载 `Melisma-1.2.0-arm64.dmg`。
2. 将 **Melisma.app** 拖入 `/Applications`。
3. 首次打开前清除一次隔离属性（在 Apple Silicon 上，ad-hoc 签名的下载应用可能会误报*“已损坏”*且不显示“仍要打开”按钮）：
   ```bash
   xattr -cr /Applications/Melisma.app
   ```
4. 启动 Melisma，在 **系统设置 → 隐私与安全性 → 录屏与系统录音** 中开启权限，然后点击弹窗中的 **重启**。

### 方式三：从源码编译

只需安装 Xcode Command Line Tools（`swiftc`），无需 Xcode 工程或 SwiftPM 依赖。

```bash
git clone https://github.com/melisma-app/Melisma.git
cd Melisma

# 本地编译并安装运行到 /Applications/Melisma.app
./build.sh

# 生成纯净 Release DMG 与 SHA-256（输出至 dist/）
./scripts/release.sh oss
```

如果你拥有自己的 Apple Developer ID，也可以直接构建已公证版本：

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="MelismaNotary" \
./scripts/release.sh notarize
```

*（如本机安装了完整版 Xcode，`./scripts/build-icon.sh` 还会一并生成适配明暗外观的 `Assets.car` 与回退图标 `AppIcon.icns`。）*

---

## 隐私说明

- **本地运行 &amp; 零后台联网**：所有取色计算均在本地完成，不含任何埋点、统计或崩溃上报 SDK；零后台网络请求，仅在您手动点击**检查更新**时连接 GitHub 并执行严格的 SHA-256 校验。
- **极小内存占用**：仅在内存中读取降采样后的顶部 `6pt` 色带与 `64×40` 低分辨率画布用于计算色彩，用完即弃，不写入磁盘。
- **自动排除系统 HUD**：通过 `SCContentFilter` 排除控制中心、通知中心、聚焦搜索与音量/亮度浮层，避免系统弹窗干扰取色。

---

## 架构与文档

- [`docs/sdk-and-architecture.md`](docs/sdk-and-architecture.md) — 核心层级架构与 ScreenCaptureKit 设计
- [`docs/liquid-glass-internals.md`](docs/liquid-glass-internals.md) — macOS Tahoe 液态玻璃行为与 SDR 锁定说明
- [`docs/release-pipeline.md`](docs/release-pipeline.md) — OSS 与公证分发流程
- [`docs/performance-optimization.md`](docs/performance-optimization.md) — 自适应轮询、弹窗渲染防护与空闲 CPU 优化

---

## 开源协议

Melisma 采用 **GNU General Public License v3.0**（`GPL-3.0`）开源协议发布，完整条款见 [`LICENSE`](LICENSE)。
