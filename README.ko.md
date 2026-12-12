<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">
    <img src="docs/assets/promo/melisma-readme-hero.png" alt="Melisma — macOS 메뉴 막대와 앱 창을 하나로 잇는 앰비언트 퓨전" width="100%" />
  </a>
</p>

<h1 align="center">Melisma</h1>

<p align="center">
  <strong>macOS 메뉴 막대와 둥근 창 모서리의 경계를 지우는 앰비언트 퓨전 앱.</strong><br />
  64단계 Display P3 그라데이션 · 배경 색조 고정 · 상·하단 28pt/32pt 코너 틈새 보정 · 텔레메트리 없음 · 무료 GPL-3.0
</p>

<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">웹사이트 &amp; 인터랙티브 프리뷰</a> ·
  <a href="https://github.com/melisma-app/Melisma/releases/latest">v1.2.0 다운로드</a> ·
  <a href="#설치">Homebrew</a> ·
  <a href="#개인정보-보호">개인정보 보호</a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <strong>한국어</strong> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="README.zh-Hant.md">繁體中文</a>
</p>

Melisma는 활성 창 맨 위 경계의 색을 디스플레이 원본 색역 그대로 읽어 클릭이 통과되는 64단계 수평 그라데이션을 메뉴 막대와 둥근 모서리 뒤편에 그려 줍니다. 앱 상단과 베젤 사이의 끊긴 선이 사라지고 화면 위쪽이 한 장의 표면처럼 자연스럽게 이어집니다.

---

## 미리보기

<p align="center">
  <img src="docs/assets/promo/melisma-before-after.png" alt="적용 전후 비교: 기본 반투명 메뉴 막대와 모서리 배경화면 비침 vs Melisma 64단계 퓨전" width="100%" />
</p>

<p align="center">
  <img src="docs/assets/promo/melisma-spectrum-strip.png" alt="Display P3 4가지 모드: 라이트/다크 분할, Display P3 웨이브, 듀얼 다크 스튜디오, OLED 블랙" width="100%" />
</p>

---

## 주요 기능

- **64단계 2-스테이지 가우시안 컨투어**: 창 경계선에서는 좌우 색 변화를 살리고 메뉴 텍스트가 놓이는 상단 영역은 차분하게 풀어 가독성을 유지합니다.
- **배경 색조 고정 (Canvas Anchor)**: 창 전체를 저주기(`64×40`)로 훑어 평탄한 앱 바탕색을 잡아 둡니다. 웹페이지를 확대하거나 큰 썸네일이 상단에 닿아도 메뉴 막대 밝기가 들뜨지 않고 실시간 색조만 유리처럼 은은하게 비칩니다. 사이드바와 Split View 경계도 그대로 유지됩니다.
- **채도를 살리는 대비 보호**: 메뉴 막대 글자 색(흰 글씨 / 검정 글씨)에 맞춰 너무 밝은 타이틀바를 자동으로 눌러 주되 색이 탁한 회색으로 죽지 않게 채도를 지켜 줍니다.
- **배경화면 비침 억제**: 메뉴 막대 뒤 배경화면 밝기(열별 p85)를 측정해 어두운 앱 위로 밝은 배경화면이 비쳐 올라오지 않도록 상단 불투명도를 자동 보정합니다.
- **코너 틈새 보정 (상단 28pt / 하단 32pt)**: SIP를 끄거나 앱 창을 건드리지 않고 노치·OLED 디스플레이의 둥근 모서리 바깥으로 배경화면이 새어 나오는 삼각 틈새를 메워 줍니다.
- **단일 Metal OKLab 스프링 글로우 &amp; 단색 타이틀바 락**: Display P3 SDR 단일 `CAMetalLayer` 위에서 OKLab 2차 임계감쇠 스프링과 1-LSB 디더링으로 색을 매끄럽게 이어 줍니다. 수렴 후 GPU·CPU를 0%로 멈추며, 단색 검은/흰 상단바는 배경화면 비침 없이 동일한 색으로 깔끔하게 고정합니다.
- **스마트 버스트(기본, 유휴 0회) &amp; 실시간 스트림**:
  - **스마트 버스트 (기본)**: 유휴 시 캡처 0회, 움직임과 창·탭 전환에만 반응하는 `SCScreenshotManager` 통합 엔진으로 시스템 데몬 부하를 없애고 **macOS 화면 기록 표시기가 뜨지 않습니다**.
  - **실시간 스트림**: 초저지연 연속 스크롤용 24fps `SCStream` 옵션 엔진입니다(사용 중 macOS 상단바에 보라색 화면 기록 표시기가 뜰 수 있습니다).
- **부드러운 테마 크로스페이드**: 라이트/다크 모드 전환 시 메뉴 막대 색이 끊김 없이 자연스럽게 넘어갑니다.
- **멀티 디스플레이 지원**: `디스플레이별로 별도의 Space 사용` 설정을 따르며 메뉴 막대가 없는 보조 모니터에는 그리지 않습니다.
- **순수 네이티브 &amp; 전수 감사 가능**: 외부 라이브러리 없이 Swift 파일 7개(AppKit · CoreGraphics · Metal · ScreenCaptureKit · CryptoKit)로만 작성했습니다. 백그라운드 네트워크 요청(수동으로 '업데이트 확인'을 클릭할 때만 GitHub 연결), 분석 SDK, 릴리스 빌드의 `/tmp` 기록이 전혀 없습니다.
- **5개 언어 지원**: 영어(기본), 한국어, 일본어, 중국어 간체, 중국어 번체 (`en` / `ko` / `ja` / `zh-Hans` / `zh-Hant`).

---

## 시스템 요구 사항

- **Apple Silicon** Mac (`arm64`)
- **macOS 15.0** 이상
- **화면 기록 권한** (활성 창 상단 색상을 기기 내부 메모리에서만 읽는 용도로 사용)

---

## 설치

### 방법 1: Homebrew Tap (권장)

Gatekeeper 격리 경고 없이 한 줄로 설치됩니다.

```bash
brew install --cask --no-quarantine melisma-app/tap/melisma
```

### 방법 2: GitHub Releases (DMG)

> [!IMPORTANT]
> **무료 DMG에서 Gatekeeper 경고가 뜨는 이유**: Apple 공증(Notarization)은 연 $99 유료 개발자 계정이 필요해 무료 GPL-3.0 빌드는 ad-hoc 서명으로 배포합니다. 백그라운드 네트워크 호출과 외부 의존성이 없는 Swift 소스 7개 전체를 직접 확인할 수 있고 `./build.sh` 한 줄로 로컬 빌드도 가능합니다.

1. [Releases](https://github.com/melisma-app/Melisma/releases)에서 `Melisma-1.2.0-arm64.dmg`를 내려받습니다.
2. **Melisma.app**을 `/Applications` 폴더로 옮깁니다.
3. 처음 실행하기 전에 격리 속성을 한 번 해제합니다(Apple Silicon에서는 ad-hoc 서명 앱에 *'확인 없이 열기'* 버튼 없이 *"손상됨"* 경고가 뜰 수 있습니다).
   ```bash
   xattr -cr /Applications/Melisma.app
   ```
4. Melisma를 실행하고 **시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 녹음**에서 권한을 켠 뒤 팝오버의 **재시작**을 누릅니다.

### 방법 3: 소스에서 직접 빌드

Xcode Command Line Tools(`swiftc`)만 있으면 되고 별도 Xcode 프로젝트나 SwiftPM 패키지가 필요 없습니다.

```bash
git clone https://github.com/melisma-app/Melisma.git
cd Melisma

# 로컬 빌드 및 실행 (/Applications/Melisma.app 설치)
./build.sh

# 클린 릴리스 DMG + SHA-256 생성 (dist/ 출력)
./scripts/release.sh oss
```

본인의 Apple Developer ID로 공증 릴리스를 빌드하려면 아래처럼 실행합니다.

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="MelismaNotary" \
./scripts/release.sh notarize
```

*(전체 Xcode가 설치되어 있으면 `./scripts/build-icon.sh`로 `AppIcon.icns`와 함께 라이트/다크 `Assets.car`도 컴파일합니다.)*

---

## 개인정보 보호

- **온디바이스 &amp; 백그라운드 통신 없음**: 모든 색상 샘플링은 기기 내부에서만 처리되며, 분석 도구나 크래시 리포팅 SDK가 없습니다. 백그라운드 네트워크 요청은 전혀 없고 사용자가 직접 **업데이트 확인**을 클릭할 때만 GitHub에 연결해 SHA-256 검증 후 업데이트합니다.
- **최소 메모리 샘플링**: 색상 계산을 위해 축소된 상단 `6pt` 스트립과 저해상도 `64×40` 캔버스만 메모리에서 읽고 즉시 폐기합니다. 디스크에는 아무것도 저장하지 않습니다.
- **시스템 HUD 자동 제외**: `SCContentFilter`로 제어 센터, 알림 센터, Spotlight, 볼륨/밝기 OSD를 제외해 시스템 팝업이 메뉴 막대 색을 오염시키지 않습니다.

---

## 아키텍처 및 기술 문서

- [`docs/sdk-and-architecture.md`](docs/sdk-and-architecture.md) — 코어 레이어 구조 및 ScreenCaptureKit 설계
- [`docs/liquid-glass-internals.md`](docs/liquid-glass-internals.md) — macOS Tahoe Liquid Glass 동작 및 SDR 고정 노트
- [`docs/release-pipeline.md`](docs/release-pipeline.md) — OSS 및 공증 배포 파이프라인
- [`docs/performance-optimization.md`](docs/performance-optimization.md) — 적응형 폴링, 팝오버 렌더 가드 및 유휴 CPU 최적화

---

## 라이선스

Melisma는 **GNU General Public License v3.0**(`GPL-3.0`) 하에 배포되는 자유 소프트웨어입니다. 자세한 내용은 [`LICENSE`](LICENSE)를 참고하세요.
