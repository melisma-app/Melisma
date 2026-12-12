<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">
    <img src="docs/assets/promo/melisma-readme-hero.png" alt="Melisma — macOSメニューバーとウィンドウ境界を自然につなぐアンビエントフュージョン" width="100%" />
  </a>
</p>

<h1 align="center">Melisma</h1>

<p align="center">
  <strong>macOSのメニューバーと角丸ウィンドウの継ぎ目を自然になじませるアンビエント同期アプリ。</strong><br />
  64段階 Display P3 グラデーション · 背景アンカー · 上下28pt/32ptコーナー補完 · テレメトリなし · 無料 GPL-3.0
</p>

<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">Webサイト &amp; インタラクティブプレビュー</a> ·
  <a href="https://github.com/melisma-app/Melisma/releases/latest">v1.2.0 をダウンロード</a> ·
  <a href="#インストール">Homebrew</a> ·
  <a href="#プライバシー">プライバシー</a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.ko.md">한국어</a> ·
  <strong>日本語</strong> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="README.zh-Hant.md">繁體中文</a>
</p>

Melisma は、アクティブウィンドウ上端の色をディスプレイ本来の色空間でサンプリングし、クリックスルーの64段階グラデーションをメニューバーと角丸ウィンドウの背面に描画します。アプリと画面上端ベゼルの境目が消え、1枚の面のように自然につながります。

---

## プレビュー

<p align="center">
  <img src="docs/assets/promo/melisma-before-after.png" alt="ビフォー・アフター比較：標準の半透明メニューバーとコーナーの壁紙漏れ vs Melisma の64段階フュージョン" width="100%" />
</p>

<p align="center">
  <img src="docs/assets/promo/melisma-spectrum-strip.png" alt="Display P3 の4モード：ライト/ダーク分割、Display P3 ウェーブ、デュアルダークスタジオ、OLEDブラック" width="100%" />
</p>

---

## 主な機能

- **64段階・2ステージのガウス輪郭**: ウィンドウ境界では左右の色分布を繊細に残しつつ、メニュー文字の背面は穏やかに馴染ませて視認性を保ちます。
- **背景アンカー（Canvas Anchor）**: ウィンドウ全体を低頻度（`64×40`）で解析して平坦な背景色を固定します。Webページの拡大や大きなサムネイルが上端に掛かってもメニューバーの明るさが暴れず、リアルタイムの色調だけがガラスのように重なります。サイドバーや Split View の色分けも維持されます。
- **彩度を保つコントラスト保護**: メニューバーの文字色（白文字 / 黒文字）に自動追従し、明るすぎるタイトルバーを抑えながらも濁ったグレーにならず鮮やかな色味を残します。
- **壁紙の透け防止**: メニューバー背面の壁紙輝度（列ごとの p85）を測り、暗いアプリの上に明るい壁紙が透けないよう上部不透明度を自動調整します。
- **コーナー継ぎ目補完（上部 28pt / 下部 32pt）**: SIP を無効化したりアプリウィンドウ自体を変更したりせず、ノッチや OLED ディスプレイの角丸外側に生じる壁紙の隙間を自然に埋めます。
- **単一 Metal OKLab スプリンググロウ &amp; 単色バー固定**: Display P3 SDR の単一 `CAMetalLayer` 上で OKLab 臨界減衰スプリングと 1-LSB ディザリングを描画し、静止時は GPU/CPU を 0% に停止。単色タイトルバーでは壁紙の透けを完全に抑えます。
- **スマートバースト（標準・待機0回）&amp; ライブストリーム**:
  - **スマートバースト（標準）**: 待機時キャプチャ 0 回・操作時のみ応答する統合 `SCScreenshotManager` エンジンで、システムデーモン負荷を抑えつつ **macOS の画面収録インジケータが表示されません**。
  - **ライブストリーム**: 超低遅延の連続スクロール向け 24fps `SCStream` オプションエンジンです（使用中は macOS の紫色の画面収録インジケータが表示されます）。
- **滑らかなテーマクロスフェード**: ライト / ダークモード切替時もメニューバーの色が滑らかに移行します。
- **マルチディスプレイ対応**: 「ディスプレイごとに個別の操作スペース」を尊重し、メニューバーのないサブディスプレイには描画しません。
- **純粋ネイティブ &amp; 監査可能**: 外部ライブラリなしの Swift ファイル7本（AppKit / CoreGraphics / Metal / ScreenCaptureKit / CryptoKit）のみで構成。バックグラウンド通信ゼロ（手動で「アップデートを確認」をクリックした時のみ GitHub に接続）、計測 SDK ゼロ、リリースビルドでの `/tmp` 書き込みゼロです。
- **5言語ローカライズ**: 英語（既定）、日本語、韓国語、簡体字中国語、繁体字中国語（`en` / `ja` / `ko` / `zh-Hans` / `zh-Hant`）。

---

## 動作環境

- **Apple Silicon** 搭載 Mac（`arm64`）
- **macOS 15.0** 以降
- **画面収録の権限**（アクティブウィンドウ上端の色を端末内メモリのみで読み取るために使用）

---

## インストール

### 方法 1: Homebrew Tap（推奨）

Gatekeeper の検疫警告を出さずに1コマンドで導入できます。

```bash
brew install --cask --no-quarantine melisma-app/tap/melisma
```

### 方法 2: GitHub Releases（DMG）

> [!IMPORTANT]
> **無料 DMG で Gatekeeper 警告が出る理由**: Apple の公証（Notarization）には年額 $99 の有料 Developer アカウントが必要なため、無料の GPL-3.0 ビルドはアドホック署名で配布しています。バックグラウンド通信なし・外部依存なしの Swift ソース7ファイルをそのまま確認でき、`./build.sh` でローカルビルドも可能です。

1. [Releases](https://github.com/melisma-app/Melisma/releases) から `Melisma-1.2.0-arm64.dmg` をダウンロードします。
2. **Melisma.app** を `/Applications` にドラッグします。
3. 初回起動前に検疫属性を一度だけ解除します（Apple Silicon ではアドホック署名アプリに「このまま開く」ボタンが出ず、*"壊れています"* と表示される場合があります）。
   ```bash
   xattr -cr /Applications/Melisma.app
   ```
4. Melisma を起動し、**システム設定 → プライバシーとセキュリティ → 画面収録とシステムオーディオ録音** をオンにしたあと、ポップオーバー内の **再起動** をクリックします。

### 方法 3: ソースからビルド

Xcode Command Line Tools（`swiftc`）のみでビルドできます。Xcode プロジェクトや SwiftPM の依存関係はありません。

```bash
git clone https://github.com/melisma-app/Melisma.git
cd Melisma

# ローカルビルド＆起動（/Applications/Melisma.app にインストール）
./build.sh

# リリース用 DMG + SHA-256 を生成（dist/ に出力）
./scripts/release.sh oss
```

ご自身の Apple Developer ID で公証ビルドを作成する場合：

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="MelismaNotary" \
./scripts/release.sh notarize
```

*（Xcode 本体がインストールされている場合、`./scripts/build-icon.sh` で `AppIcon.icns` とあわせてライト/ダーク用の `Assets.car` も生成されます。）*

---

## プライバシー

- **オンデバイス &amp; バックグラウンド通信ゼロ**: 色のサンプリングはすべて端末内で完結し、アナリティクスやクラッシュ計測 SDK は含みません。バックグラウンドのネットワーク通信は一切なく、ユーザーが手動で **アップデートを確認** をクリックした時のみ GitHub に接続し、SHA-256 を検証した上で更新します。
- **最小限のメモリ取得**: 色の計算に使うのは縮小された上端 `6pt` ストリップと低解像度 `64×40` キャンバスのみで、すべてメモリ上で処理して即座に破棄します。ディスクには一切保存しません。
- **システム HUD の自動除外**: `SCContentFilter` によりコントロールセンター・通知センター・Spotlight・音量/輝度 OSD を除外するため、システム表示で色が濁りません。

---

## アーキテクチャ・技術ドキュメント

- [`docs/sdk-and-architecture.md`](docs/sdk-and-architecture.md) — コアレイヤー構造と ScreenCaptureKit 設計
- [`docs/liquid-glass-internals.md`](docs/liquid-glass-internals.md) — macOS Tahoe の Liquid Glass 挙動と SDR 固定に関するメモ
- [`docs/release-pipeline.md`](docs/release-pipeline.md) — OSS 配布および公証リリース手順
- [`docs/performance-optimization.md`](docs/performance-optimization.md) — 適応型ポーリング・ポップオーバー再描画ガードと待機時 CPU 最適化

---

## ライセンス

Melisma は **GNU General Public License v3.0**（`GPL-3.0`）のもとで公開されているフリーソフトウェアです。詳細は [`LICENSE`](LICENSE) をご覧ください。
