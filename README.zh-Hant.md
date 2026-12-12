<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">
    <img src="docs/assets/promo/melisma-readme-hero.png" alt="Melisma — macOS 選單列環境色無縫融合與圓角縫隙消除" width="100%" />
  </a>
</p>

<h1 align="center">Melisma</h1>

<p align="center">
  <strong>讓 macOS 選單列與圓角視窗無縫融為一體的原生環境色工具。</strong><br />
  64 階 Display P3 漸層 · 畫布色錨定 · 上下 28pt/32pt 圓角補全 · 零遙測 · 免費 GPL-3.0
</p>

<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">官網與互動預覽</a> ·
  <a href="https://github.com/melisma-app/Melisma/releases/latest">下載 v1.2.1</a> ·
  <a href="#安裝方式">Homebrew</a> ·
  <a href="#隱私權說明">隱私權說明</a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <strong>繁體中文</strong>
</p>

Melisma 會在顯示器原生色域下取樣目前作用中視窗的頂部邊緣，並在 macOS 選單列與視窗圓角後方繪製一層可穿透點擊的 64 階水平漸層——消除 App 標題列與頂部邊框之間的生硬邊界，讓畫面自然連成一面。

---

## 效果預覽

<p align="center">
  <img src="docs/assets/promo/melisma-before-after.png" alt="前後對比：預設半透明選單列與圓角桌布透光 vs Melisma 64 階無縫融合" width="100%" />
</p>

<p align="center">
  <img src="docs/assets/promo/melisma-spectrum-strip.png" alt="四種 Display P3 模式：明暗分割、Display P3 漸層波、雙深色工作室、OLED 純黑" width="100%" />
</p>

---

## 主要功能

- **64 階兩段式高斯輪廓**：視窗交界處保留細膩的水平色彩層次，選單列文字區則柔和平順，兼顧過渡自然與字體清晰度。
- **畫布色錨定（Canvas Anchor）**：低頻取樣整個視窗（`64×40`），透過平坦度加權鎖定 App 真實底色。即使網頁放大或大張縮圖頂到視窗上緣，選單列亮度依然沉穩，只以液態玻璃質感輕輕疊上即時色調，並完整保留側邊欄與分割顯示（Split View）邊界。
- **保彩對比保護**：自動配合選單列文字極性（白色文字 / 黑色文字），壓暗過亮的標題列同時守住彩度，不會變成混濁的灰色。
- **桌布透光抑制**：量測選單列後方桌布亮度（各欄 p85），動態調整頂部不透明度，避免亮色桌布從深色 App 上方透出。
- **圓角縫隙補全（頂部 28pt / 底部 32pt）**：不需關閉 SIP，也不改動前景視窗本身，即可補平瀏海螢幕與 OLED 顯示器圓角外側露出的桌布細縫。
- **單層 Metal OKLab 彈簧輝光與純色鎖定**：在單一 Display P3 SDR `CAMetalLayer` 上以 OKLab 臨界阻尼彈簧與 1-LSB 抖動流暢過渡，收斂後 GPU/CPU 歸零；純色標題列零桌布透光。
- **智慧突發（預設·閒置零擷取）與即時串流**：
  - **智慧突發（預設）**：事件驅動的單次整合 `SCScreenshotManager` 引擎，閒置時每秒 0 次擷取、避免系統背景程序空轉，且**不會顯示 macOS 螢幕錄製指示器**。
  - **即時串流**：可選的 24fps 連續 `SCStream` 超低延遲引擎（開啟期間 macOS 選單列會顯示紫色螢幕錄製指示器）。
- **流暢主題淡入淡出**：切換淺色 / 深色模式時，選單列色彩流暢銜接不閃爍。
- **多顯示器支援**：遵循「顯示器有個別的空間」設定，不會誤畫在沒有選單列的副螢幕上。
- **純原生、可稽核**：零第三方相依套件，僅 7 個純 Swift 檔案（AppKit / CoreGraphics / Metal / ScreenCaptureKit / CryptoKit）；零背景網路請求（僅於您手動點擊「檢查更新」時連線 GitHub）、零統計 SDK、Release 建置零 `/tmp` 寫入。
- **5 種語言在地化**：內建英文（預設）、繁體中文、簡體中文、韓文、日文（`en` / `zh-Hant` / `zh-Hans` / `ko` / `ja`）。

---

## 系統需求

- **Apple Silicon** Mac（`arm64`）
- **macOS 15.0** 以上
- **螢幕錄製權限**（僅在裝置本機記憶體內讀取視窗頂部色帶，絕不儲存或上傳）

---

## 安裝方式

### 方式一：Homebrew Tap（推薦）

直接安裝，免去 Gatekeeper 隔離警示：

```bash
brew install --cask --no-quarantine melisma-app/tap/melisma
```

### 方式二：GitHub Releases（DMG）

> [!IMPORTANT]
> **為何免費 DMG 會出現 Gatekeeper 警告**：Apple 公證（Notarization）需要每年 $99 的付費開發者帳號，因此免費 GPL-3.0 版本採 ad-hoc 簽章釋出。全部 7 個 Swift 原始檔零相依、零背景連網，可隨時檢視程式碼，或透過 `./build.sh` 一鍵於本機編譯。

1. 前往 [Releases](https://github.com/melisma-app/Melisma/releases) 下載 `Melisma-1.2.1-arm64.dmg`。
2. 將 **Melisma.app** 拖進 `/Applications`。
3. 首次開啟前先清除一次隔離屬性（在 Apple Silicon 上，ad-hoc 簽章的下載 App 可能會誤顯示*「已損毀」*且不出現「強制打開」按鈕）：
   ```bash
   xattr -cr /Applications/Melisma.app
   ```
4. 啟動 Melisma，前往 **系統設定 → 隱私權與安全性 → 螢幕與系統音訊錄製** 開啟權限，再點擊彈出視窗中的 **重新啟動**。

### 方式三：從原始碼編譯

僅需 Xcode Command Line Tools（`swiftc`），不需要 Xcode 專案或 SwiftPM 套件。

```bash
git clone https://github.com/melisma-app/Melisma.git
cd Melisma

# 本機編譯並安裝啟動至 /Applications/Melisma.app
./build.sh

# 產生乾淨的 Release DMG 與 SHA-256（輸出於 dist/）
./scripts/release.sh oss
```

若您擁有 Apple Developer ID，也可直接建置已公證版本：

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="MelismaNotary" \
./scripts/release.sh notarize
```

*（若已安裝完整版 Xcode，`./scripts/build-icon.sh` 也會同步編譯支援淺色/深色外觀的 `Assets.car` 與備用圖示 `AppIcon.icns`。）*

---

## 隱私權說明

- **裝置端處理 &amp; 零背景連網**：所有取色運算皆於本機完成，不含任何分析或當機回報 SDK；零背景網路請求，僅於您手動點擊**檢查更新**時連線 GitHub 並執行嚴格的 SHA-256 驗證。
- **極低記憶體取樣**：僅於記憶體內讀取縮小後的頂部 `6pt` 色帶與 `64×40` 低解析度畫布計算色彩，算完即棄，絕不寫入磁碟。
- **自動排除系統 HUD**：透過 `SCContentFilter` 排除控制中心、通知中心、Spotlight 與音量/亮度提示，避免系統覆蓋層干擾取色。

---

## 架構與技術文件

- [`docs/sdk-and-architecture.md`](docs/sdk-and-architecture.md) — 核心圖層架構與 ScreenCaptureKit 設計
- [`docs/liquid-glass-internals.md`](docs/liquid-glass-internals.md) — macOS Tahoe Liquid Glass 行為與 SDR 鎖定筆記
- [`docs/release-pipeline.md`](docs/release-pipeline.md) — OSS 與公證發佈流程
- [`docs/performance-optimization.md`](docs/performance-optimization.md) — 自適應輪詢、彈出視窗渲染防護與閒置 CPU 最佳化

---

## 授權條款

Melisma 採用 **GNU General Public License v3.0**（`GPL-3.0`）自由軟體授權釋出，詳細條款請見 [`LICENSE`](LICENSE)。
