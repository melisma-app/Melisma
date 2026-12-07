(() => {
  /* =========================================================
     1. FLOATING NAV VISIBILITY (Post-Hero Only)
     ========================================================= */
  const floatingNav = document.getElementById("floating-nav");
  const reducedMotionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");

  function syncFloatingNav() {
    if (!floatingNav) return;
    const show = window.scrollY > 360;
    floatingNav.classList.toggle("is-visible", show);
    floatingNav.setAttribute("aria-hidden", String(!show));
    floatingNav.inert = !show;
  }

  window.addEventListener("scroll", syncFloatingNav, { passive: true });
  syncFloatingNav();

  /* =========================================================
     2. SCENE REGISTRY & LAZY DECODE LOADER
     ========================================================= */
  const SCENES = {
    mixed: {
      off: "./assets/scenes/mixed-off.webp",
      on: "./assets/scenes/mixed-on.webp",
      altOff: "Standard macOS showing frosted menu-bar seam and exposed corner wallpaper bleed over split light and dark windows",
      altOn: "Melisma active showing 64-stop Display P3 fusion with 2-stage Contrast Guard over split light and dark windows",
    },
    spectrum: {
      off: "./assets/scenes/spectrum-off.webp",
      on: "./assets/scenes/spectrum-on.webp",
      altOff: "Standard macOS slicing across a coral-to-cobalt Display P3 canvas with corner wallpaper bleed",
      altOn: "Melisma active tracking coral, orchid, iris, and cobalt seamlessly across 64 horizontal stops",
    },
    dark: {
      off: "./assets/scenes/dark-off.webp",
      on: "./assets/scenes/dark-on.webp",
      altOff: "Standard macOS leaking twilight wallpaper through translucent menu bar and dark studio corners",
      altOn: "Melisma active sealing dark studio windows with p85 wallpaper bleed limiter",
    },
    oled: {
      off: "./assets/scenes/oled-off.webp",
      on: "./assets/scenes/oled-on.webp",
      altOff: "Standard macOS translucent menu bar above a dark mastering studio workspace",
      altOn: "Melisma OLED Black mode merging menu bar, notch, and 28pt corners into pure black",
    },
  };

  const decodedCache = new Map();

  function loadAndDecode(url) {
    if (decodedCache.has(url)) return decodedCache.get(url);
    const promise = new Promise((resolve, reject) => {
      const img = new Image();
      img.decoding = "async";
      img.src = url;
      const done = () => resolve(img);
      if (typeof img.decode === "function") {
        img.decode().then(done).catch(() => {
          if (img.complete && img.naturalWidth > 0) done();
          else {
            img.onload = done;
            img.onerror = reject;
          }
        });
      } else {
        img.onload = done;
        img.onerror = reject;
      }
    });
    decodedCache.set(url, promise);
    return promise;
  }

  /* =========================================================
     3. HERO TOGGLE, SCENE SWITCHER & PROOF SYNC
     ========================================================= */
  const heroWindow = document.getElementById("hero-window");
  const heroImgOff = document.getElementById("hero-img-off");
  const heroImgOn = document.getElementById("hero-img-on");
  const heroToggleBtn = document.getElementById("hero-melisma-toggle");
  const heroToggleLabel = document.getElementById("hero-toggle-label");
  const compareImgOff = document.getElementById("compare-img-off");
  const compareImgOn = document.getElementById("compare-img-on");
  const sceneButtons = Array.from(document.querySelectorAll("[data-scene-btn]"));
  const stripButtons = Array.from(document.querySelectorAll("[data-strip-btn]"));

  let melismaOn = true;
  let currentScene = "mixed";
  let sceneRequestSeq = 0;

  function applyHeroToggle() {
    const state = melismaOn ? "on" : "off";
    if (heroWindow) heroWindow.dataset.melisma = state;
    if (heroToggleBtn) heroToggleBtn.setAttribute("aria-pressed", String(melismaOn));
    if (heroToggleLabel) {
      heroToggleLabel.textContent = melismaOn ? "Melisma ON" : "Standard macOS";
    }
  }

  if (heroToggleBtn) {
    heroToggleBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      melismaOn = !melismaOn;
      applyHeroToggle();
    });
  }

  if (heroWindow) {
    heroWindow.addEventListener("click", () => {
      melismaOn = !melismaOn;
      applyHeroToggle();
    });
  }

  /* =========================================================
     4. 400% CORNER-SEAM OPTICAL LOUPE
     ========================================================= */
  const loupeCanvasOff = document.getElementById("loupe-canvas-off");
  const loupeCanvasOn = document.getElementById("loupe-canvas-on");

  function drawLoupe(canvas, img, isMelismaOn) {
    if (!canvas || !img || !img.naturalWidth) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const w = canvas.width;
    const h = canvas.height;
    ctx.clearRect(0, 0, w, h);

    // Source crop in 2400x1500 coordinates around top-left 28pt window corner:
    // Menu bar occupies y=0..68 (Apple icon y=19..49), rounded corner curves (0,68)-(32,100),
    // and traffic lights sit at y=102..125 for clear spatial orientation.
    const sx = 0;
    const sy = 16;
    const sw = 184;
    const sh = 115;

    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(img, sx, sy, sw, sh, 0, 0, w, h);

    // Subtle precision seam guide at y=68 in source space
    const seamY = ((68 - sy) / sh) * h;
    ctx.save();
    ctx.strokeStyle = isMelismaOn
      ? "rgba(110, 231, 183, 0.52)"
      : "rgba(251, 191, 146, 0.66)";
    ctx.lineWidth = 1.6;
    ctx.setLineDash([8, 6]);
    ctx.beginPath();
    ctx.moveTo(0, seamY);
    ctx.lineTo(w, seamY);
    ctx.stroke();

    // Precision callout ring centered squarely on the top-left 28pt corner wedge
    const ringX = (12 / sw) * w;
    const ringY = ((79 - sy) / sh) * h;
    ctx.setLineDash([]);
    ctx.strokeStyle = isMelismaOn
      ? "rgba(110, 231, 183, 0.90)"
      : "rgba(255, 168, 128, 0.94)";
    ctx.lineWidth = 2.4;
    ctx.beginPath();
    ctx.arc(ringX, ringY, 44, 0, Math.PI * 2);
    ctx.stroke();
    ctx.restore();
  }

  function refreshLoupes(imgOff, imgOn) {
    drawLoupe(loupeCanvasOff, imgOff, false);
    drawLoupe(loupeCanvasOn, imgOn, true);
  }

  async function selectScene(key, keepMelismaOn = true) {
    const cfg = SCENES[key] || SCENES.mixed;
    currentScene = key;
    if (keepMelismaOn) melismaOn = true;
    applyHeroToggle();

    sceneButtons.forEach((btn) => {
      btn.setAttribute("aria-pressed", String(btn.dataset.sceneBtn === key));
    });
    stripButtons.forEach((btn) => {
      btn.setAttribute("aria-pressed", String(btn.dataset.stripBtn === key));
    });

    const seq = ++sceneRequestSeq;
    try {
      const [decodedOff, decodedOn] = await Promise.all([
        loadAndDecode(cfg.off),
        loadAndDecode(cfg.on),
      ]);
      if (seq !== sceneRequestSeq) return;

      if (heroWindow) heroWindow.dataset.scene = key;
      if (heroImgOff) {
        heroImgOff.src = cfg.off;
        heroImgOff.alt = cfg.altOff;
      }
      if (heroImgOn) {
        heroImgOn.src = cfg.on;
        heroImgOn.alt = cfg.altOn;
      }
      if (compareImgOff) {
        compareImgOff.src = cfg.off;
        compareImgOff.alt = cfg.altOff;
      }
      if (compareImgOn) {
        compareImgOn.src = cfg.on;
        compareImgOn.alt = cfg.altOn;
      }
      refreshLoupes(decodedOff, decodedOn);
    } catch (_) {
      // Fallback: assign directly if decode fails
      if (heroImgOff) heroImgOff.src = cfg.off;
      if (heroImgOn) heroImgOn.src = cfg.on;
      if (compareImgOff) compareImgOff.src = cfg.off;
      if (compareImgOn) compareImgOn.src = cfg.on;
    }
  }

  sceneButtons.forEach((btn) => {
    btn.addEventListener("click", () => {
      selectScene(btn.dataset.sceneBtn || "mixed", true);
    });
  });

  stripButtons.forEach((btn) => {
    btn.addEventListener("click", () => {
      selectScene(btn.dataset.stripBtn || "mixed", true);
    });
  });

  // Initial loupe draw once eager default mixed images decode
  Promise.all([loadAndDecode(SCENES.mixed.off), loadAndDecode(SCENES.mixed.on)])
    .then(([offImg, onImg]) => refreshLoupes(offImg, onImg))
    .catch(() => {});

  /* =========================================================
     5. PAIRED BEFORE / AFTER COMPARE SLIDER
     ========================================================= */
  const compareStage = document.getElementById("compare-stage");
  const compareBefore = document.getElementById("compare-before");
  const compareDivider = document.getElementById("compare-divider");

  let splitPct = 50;
  let dragging = false;

  function setSplit(pct) {
    splitPct = Math.max(6, Math.min(94, pct));
    if (compareBefore) {
      compareBefore.style.clipPath = `inset(0 ${100 - splitPct}% 0 0)`;
    }
    if (compareDivider) {
      compareDivider.style.left = `${splitPct}%`;
    }
    if (compareStage) {
      compareStage.setAttribute("aria-valuenow", String(Math.round(splitPct)));
    }
  }

  function updateFromClientX(clientX) {
    if (!compareStage) return;
    const rect = compareStage.getBoundingClientRect();
    if (rect.width <= 0) return;
    setSplit(((clientX - rect.left) / rect.width) * 100);
  }

  if (compareStage) {
    compareStage.addEventListener("pointerdown", (e) => {
      if (dragging) return;
      dragging = true;
      compareStage.setPointerCapture(e.pointerId);
      updateFromClientX(e.clientX);
    });

    compareStage.addEventListener("pointermove", (e) => {
      if (!dragging) return;
      updateFromClientX(e.clientX);
    });

    const endDrag = (e) => {
      if (!dragging) return;
      dragging = false;
      try {
        compareStage.releasePointerCapture(e.pointerId);
      } catch (_) {}
    };

    compareStage.addEventListener("pointerup", endDrag);
    compareStage.addEventListener("pointercancel", endDrag);

    compareStage.addEventListener("keydown", (e) => {
      if (e.key === "ArrowLeft") {
        e.preventDefault();
        setSplit(splitPct - 5);
      } else if (e.key === "ArrowRight") {
        e.preventDefault();
        setSplit(splitPct + 5);
      }
    });
  }

  setSplit(36);

  /* =========================================================
     6. LIVE LIQUID GLASS CONTROLPOPOVER + 64-STOP P3 CANVAS
     ========================================================= */
  const STOP_COUNT = 64;
  const DEFAULT_POP = {
    fillMode: "ambient",       // ambient | pureBlack | paused
    syncEngine: "scrollBurst", // scrollBurst | realtimeStream
    topOpacity: 0.90,
    horizontalSpread: 3.0,
    brightnessCap: 0.52,
    contrastPolicy: "adaptiveContrast", // adaptiveContrast | exactRaw | darkTint | pureBlack
    fillCornerSeam: true,
    fillBottomSeam: true,
    sampleScene: "mixed",      // mixed | spectrum | dark
  };

  const popState = { ...DEFAULT_POP };

  const popSwatch = document.getElementById("pop-swatch");
  const popSubtitle = document.getElementById("pop-subtitle");
  const popPowerBtn = document.getElementById("pop-power");
  const popPowerLabel = document.getElementById("pop-power-label");
  const popModeBtns = Array.from(document.querySelectorAll("[data-pop-mode]"));
  const popEngineBtns = Array.from(document.querySelectorAll("[data-pop-engine]"));
  const popStreamNotice = document.getElementById("pop-stream-notice");
  const popTuningCard = document.getElementById("pop-tuning-card");
  const sliderOpacity = document.getElementById("slider-opacity");
  const sliderSpread = document.getElementById("slider-spread");
  const sliderCap = document.getElementById("slider-cap");
  const valOpacity = document.getElementById("val-opacity");
  const valSpread = document.getElementById("val-spread");
  const valCap = document.getElementById("val-cap");
  const selectContrast = document.getElementById("pop-contrast");
  const toggleTopCorner = document.getElementById("toggle-top-corner");
  const toggleBottomCorner = document.getElementById("toggle-bottom-corner");
  const btnReset = document.getElementById("pop-reset");
  const btnQuit = document.getElementById("pop-quit");
  const vizSampleBtns = Array.from(document.querySelectorAll("[data-viz-sample]"));
  const vizTelemetry = document.getElementById("viz-telemetry");
  const vizPolicyReadout = document.getElementById("viz-policy-readout");
  const spectrumCanvas = document.getElementById("spectrum-canvas");

  // Helper color functions (ported from ColorSampler.swift)
  function luma(rgb) {
    return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2];
  }

  function lerp(a, b, t) {
    return a + (b - a) * t;
  }

  function lerpRGB(a, b, t) {
    return [lerp(a[0], b[0], t), lerp(a[1], b[1], t), lerp(a[2], b[2], t)];
  }

  function rgbCss(rgb, alpha = 1) {
    const r = Math.round(Math.max(0, Math.min(1, rgb[0])) * 255);
    const g = Math.round(Math.max(0, Math.min(1, rgb[1])) * 255);
    const b = Math.round(Math.max(0, Math.min(1, rgb[2])) * 255);
    return alpha < 1 ? `rgba(${r}, ${g}, ${b}, ${alpha.toFixed(3)})` : `rgb(${r}, ${g}, ${b})`;
  }

  function buildRawStops(sampleScene) {
    const stops = new Array(STOP_COUNT);
    for (let i = 0; i < STOP_COUNT; i++) {
      const u = i / (STOP_COUNT - 1);
      if (sampleScene === "mixed") {
        // Left light (#f6f7f9) -> Right dark (#1b1e25)
        stops[i] = u < 0.5 ? [0.965, 0.969, 0.976] : [0.106, 0.118, 0.145];
      } else if (sampleScene === "spectrum") {
        // Coral -> Orchid -> Iris -> Cobalt -> Indigo
        const keys = [
          [0.0, [0.84, 0.40, 0.31]],
          [0.25, [0.76, 0.37, 0.52]],
          [0.52, [0.43, 0.38, 0.72]],
          [0.78, [0.18, 0.34, 0.72]],
          [1.0, [0.09, 0.17, 0.41]],
        ];
        let rgb = keys[keys.length - 1][1];
        for (let k = 0; k < keys.length - 1; k++) {
          if (u >= keys[k][0] && u <= keys[k + 1][0]) {
            const localT = (u - keys[k][0]) / (keys[k + 1][0] - keys[k][0]);
            rgb = lerpRGB(keys[k][1], keys[k + 1][1], localT);
            break;
          }
        }
        stops[i] = rgb;
      } else {
        // Dual dark studio (#181a20 -> #21242c)
        stops[i] = u < 0.5 ? [0.094, 0.102, 0.125] : [0.129, 0.141, 0.173];
      }
    }
    return stops;
  }

  function gaussianSmooth(stops, sigma) {
    const radius = Math.max(1, Math.min(20, Math.ceil(sigma * 2.5)));
    const kernel = [];
    let sum = 0;
    for (let d = -radius; d <= radius; d++) {
      const w = Math.exp(-(d * d) / (2 * sigma * sigma));
      kernel.push(w);
      sum += w;
    }
    for (let i = 0; i < kernel.length; i++) kernel[i] /= sum;

    const out = new Array(stops.length);
    for (let i = 0; i < stops.length; i++) {
      let r = 0;
      let g = 0;
      let b = 0;
      for (let d = -radius; d <= radius; d++) {
        const idx = Math.max(0, Math.min(stops.length - 1, i + d));
        const w = kernel[d + radius];
        r += stops[idx][0] * w;
        g += stops[idx][1] * w;
        b += stops[idx][2] * w;
      }
      out[i] = [r, g, b];
    }
    return out;
  }

  function applyContrastPolicy(rgb, policy, cap) {
    const y = luma(rgb);
    if (policy === "exactRaw") return rgb;
    if (policy === "pureBlack") return y > cap ? [0.02, 0.02, 0.03] : rgb;
    if (policy === "darkTint") {
      if (y <= cap) return rgb;
      return lerpRGB(rgb, [0.16, 0.18, 0.23], 0.72);
    }
    // adaptiveContrast ("Preserve Color"): scale luminance gently to cap while preserving hue
    if (y <= cap) return rgb;
    const scale = cap / Math.max(0.001, y);
    return [
      Math.max(0, Math.min(1, rgb[0] * scale)),
      Math.max(0, Math.min(1, rgb[1] * scale)),
      Math.max(0, Math.min(1, rgb[2] * scale)),
    ];
  }

  // Exact TuningParameters.effectiveTopOpacity from ColorSampler.swift
  function computeEffectiveTopOpacity(baseOpacity, appliedLuma, wallpaperLuma = 0.44) {
    let deepDark = baseOpacity;
    if (appliedLuma <= 0.05) {
      deepDark = 1.0;
    } else if (appliedLuma < 0.15) {
      const t = (0.15 - appliedLuma) / 0.10;
      const smooth = t * t * (3 - 2 * t);
      deepDark = baseOpacity + (1 - baseOpacity) * smooth;
    }
    let bgContrast = baseOpacity;
    const delta = wallpaperLuma - appliedLuma;
    const bleedBudget = 0.012 + 0.030 * appliedLuma;
    if (delta > bleedBudget) {
      bgContrast = Math.min(1.0, Math.max(baseOpacity, 1.0 - bleedBudget / delta));
    }
    return Math.max(deepDark, bgContrast);
  }

  // Animated state arrays for smooth exponential rAF interpolation
  let currentRaw = buildRawStops("mixed");
  let currentScrim = buildRawStops("mixed");
  let targetRaw = currentRaw;
  let targetScrim = currentScrim;
  let currentOpacity = 0.90;
  let targetOpacity = 0.90;
  let currentActiveMix = 1.0;
  let targetActiveMix = 1.0;
  let currentCornerMix = 1.0;
  let targetCornerMix = 1.0;
  let currentBottomCornerMix = 1.0;
  let targetBottomCornerMix = 1.0;
  let rafId = null;
  let lastTs = 0;

  function recomputeTargets() {
    const rawSample = buildRawStops(popState.sampleScene);
    const smoothedCorner = gaussianSmooth(rawSample, Math.max(0.5, popState.horizontalSpread * 0.55));
    const smoothedBar = gaussianSmooth(rawSample, popState.horizontalSpread);

    if (popState.fillMode === "pureBlack") {
      targetRaw = Array.from({ length: STOP_COUNT }, () => [0, 0, 0]);
      targetScrim = targetRaw;
      targetOpacity = 1.0;
      targetActiveMix = 1.0;
    } else if (popState.fillMode === "paused") {
      targetRaw = smoothedCorner;
      targetScrim = smoothedBar;
      targetOpacity = 0.0;
      targetActiveMix = 0.0;
    } else {
      targetRaw = smoothedCorner;
      targetScrim = smoothedBar.map((c) =>
        applyContrastPolicy(c, popState.contrastPolicy, popState.brightnessCap)
      );
      const meanLuma =
        targetScrim.reduce((acc, c) => acc + luma(c), 0) / targetScrim.length;
      targetOpacity = computeEffectiveTopOpacity(popState.topOpacity, meanLuma, 0.42);
      targetActiveMix = 1.0;
    }

    targetCornerMix = popState.fillCornerSeam && popState.fillMode !== "paused" ? 1.0 : 0.0;
    targetBottomCornerMix = popState.fillBottomSeam && popState.fillMode !== "paused" ? 1.0 : 0.0;
    kickAnimation();
  }

  function drawSpectrumCanvas() {
    if (!spectrumCanvas) return;
    const ctx = spectrumCanvas.getContext("2d");
    if (!ctx) return;

    const scale = spectrumCanvas.width / 960;
    const W = 960;
    const H = 336;
    ctx.setTransform(scale, 0, 0, scale, 0, 0);
    ctx.clearRect(0, 0, W, H);

    // Layout inside 960x336 logical canvas (rendered at 1440x504 Retina):
    // Top preview hardware bezel: y = 0..192 (Menu bar y=0..46, Window top & bottom corners y=46..192)
    // Bottom 64-stop spectrum readout & luminance curve: y = 204..336
    const barH = 46;
    const previewH = 192;

    // 1. Vibrant abstract wallpaper behind the simulated desktop bezel
    const wp = ctx.createLinearGradient(0, 0, W, previewH);
    wp.addColorStop(0.0, "#df9678");
    wp.addColorStop(0.28, "#7e64b8");
    wp.addColorStop(0.52, "#4668d4");
    wp.addColorStop(0.78, "#9c6294");
    wp.addColorStop(1.0, "#e29880");
    ctx.fillStyle = wp;
    ctx.fillRect(0, 0, W, previewH);

    // 2. Top under-corner backing (level = normal - 1) behind the rounded top corners
    if (currentCornerMix > 0.005) {
      const cornerGrad = ctx.createLinearGradient(0, 0, W, 0);
      for (let i = 0; i < STOP_COUNT; i++) {
        cornerGrad.addColorStop(i / (STOP_COUNT - 1), rgbCss(currentRaw[i], currentCornerMix));
      }
      ctx.fillStyle = cornerGrad;
      ctx.fillRect(0, barH, W, 42);
    }

    // 2b. Bottom under-corner backing (32pt) behind rounded bottom window corners
    if (currentBottomCornerMix > 0.005) {
      const bottomGrad = ctx.createLinearGradient(0, 0, W, 0);
      for (let i = 0; i < STOP_COUNT; i++) {
        bottomGrad.addColorStop(i / (STOP_COUNT - 1), rgbCss(currentRaw[i], currentBottomCornerMix));
      }
      ctx.fillStyle = bottomGrad;
      ctx.fillRect(0, previewH - 34, W, 34);
    }

    // 3. Menu bar backing: standard macOS frosted glass underneath, Melisma 2-stage layers on top
    ctx.fillStyle = "rgba(220, 228, 246, 0.34)";
    ctx.fillRect(0, 0, W, barH);
    ctx.fillStyle = "rgba(255, 255, 255, 0.32)";
    ctx.fillRect(0, barH - 1, W, 1);

    if (currentActiveMix > 0.005) {
      // Stage 1: Raw seam gradient
      const rawGrad = ctx.createLinearGradient(0, 0, W, 0);
      for (let i = 0; i < STOP_COUNT; i++) {
        rawGrad.addColorStop(i / (STOP_COUNT - 1), rgbCss(currentRaw[i], currentOpacity * currentActiveMix));
      }
      ctx.fillStyle = rawGrad;
      ctx.fillRect(0, 0, W, barH);

      // Stage 2: Vertical Contrast Guard veil (0 at seam y=barH -> 1 behind glyphs y=0)
      ctx.save();
      const scrimGrad = ctx.createLinearGradient(0, 0, W, 0);
      for (let i = 0; i < STOP_COUNT; i++) {
        scrimGrad.addColorStop(i / (STOP_COUNT - 1), rgbCss(currentScrim[i], currentOpacity * currentActiveMix));
      }
      // Paint horizontal scrim bands modulated by vertical veil opacity
      const slices = 10;
      for (let s = 0; s < slices; s++) {
        const y0 = (s / slices) * barH;
        const sh = barH / slices + 0.5;
        // s=0 is top (alpha 1.0), s=slices-1 is bottom seam (alpha 0.0)
        const vT = 1 - s / (slices - 1);
        const veilAlpha = Math.pow(vT, 0.72);
        ctx.globalAlpha = veilAlpha;
        ctx.fillStyle = scrimGrad;
        ctx.fillRect(0, y0, W, sh);
      }
      ctx.restore();
    }

    // 4. Rounded app window(s) starting at y = barH with crisp 24px top & 18px bottom corner radii
    const radius = 24;
    const bottomRadius = 18;
    const drawRoundedTopWin = (x, w, fillStyle, borderColor, title, isDark) => {
      ctx.save();
      ctx.beginPath();
      ctx.moveTo(x + bottomRadius, previewH);
      ctx.quadraticCurveTo(x, previewH, x, previewH - bottomRadius);
      ctx.lineTo(x, barH + radius);
      ctx.quadraticCurveTo(x, barH, x + radius, barH);
      ctx.lineTo(x + w - radius, barH);
      ctx.quadraticCurveTo(x + w, barH, x + w, barH + radius);
      ctx.lineTo(x + w, previewH - bottomRadius);
      ctx.quadraticCurveTo(x + w, previewH, x + w - bottomRadius, previewH);
      ctx.closePath();
      ctx.fillStyle = fillStyle;
      ctx.fill();
      ctx.strokeStyle = borderColor;
      ctx.lineWidth = 1;
      ctx.stroke();

      // Traffic lights
      const dots = ["#ff5f57", "#febc2e", "#28c840"];
      dots.forEach((col, idx) => {
        ctx.beginPath();
        ctx.arc(x + 24 + idx * 18, barH + 22, 5.5, 0, Math.PI * 2);
        ctx.fillStyle = col;
        ctx.fill();
      });

      ctx.font = '500 13px -apple-system, BlinkMacSystemFont, "Mona Sans", sans-serif';
      ctx.fillStyle = isDark ? "rgba(240, 243, 252, 0.72)" : "rgba(22, 24, 34, 0.68)";
      ctx.fillText(title, x + 84, barH + 26);

      // Clean content lines inside simulated window
      ctx.fillStyle = isDark ? "rgba(240, 243, 252, 0.14)" : "rgba(22, 24, 34, 0.10)";
      ctx.fillRect(x + 24, barH + 54, Math.min(220, w - 48), 9);
      ctx.fillStyle = isDark ? "rgba(240, 243, 252, 0.08)" : "rgba(22, 24, 34, 0.06)";
      ctx.fillRect(x + 24, barH + 74, Math.min(310, w - 48), 8);
      ctx.fillRect(x + 24, barH + 92, Math.min(260, w - 48), 8);
      ctx.restore();
    };

    if (popState.sampleScene === "mixed") {
      drawRoundedTopWin(0, W / 2 - 2, "#f6f7f9", "rgba(0,0,0,0.08)", "Craft · Light Document", false);
      drawRoundedTopWin(W / 2 + 2, W / 2 - 2, "#1b1e25", "rgba(255,255,255,0.08)", "ColorSampler.swift · Dark", true);
    } else if (popState.sampleScene === "spectrum") {
      const sg = ctx.createLinearGradient(0, 0, W, 0);
      sg.addColorStop(0.0, "#d66650");
      sg.addColorStop(0.25, "#c25e85");
      sg.addColorStop(0.52, "#6e62b8");
      sg.addColorStop(0.78, "#2e57b8");
      sg.addColorStop(1.0, "#172b68");
      drawRoundedTopWin(0, W, sg, "rgba(255,255,255,0.14)", "Prism Studio · Display P3 Wave", true);
    } else {
      drawRoundedTopWin(0, W / 2 - 2, "#181a20", "rgba(255,255,255,0.07)", "BackingOverlay.swift", true);
      drawRoundedTopWin(W / 2 + 2, W / 2 - 2, "#21242c", "rgba(255,255,255,0.08)", "Surface Inspector", true);
    }

    // 5. Hardware Notch + Crisp Menu Bar Items
    const notchW = 132;
    const notchH = 32;
    const notchX = (W - notchW) / 2;
    ctx.fillStyle = "#050608";
    ctx.beginPath();
    ctx.moveTo(notchX, 0);
    ctx.lineTo(notchX + notchW, 0);
    ctx.lineTo(notchX + notchW, notchH - 11);
    ctx.quadraticCurveTo(notchX + notchW, notchH, notchX + notchW - 11, notchH);
    ctx.lineTo(notchX + 11, notchH);
    ctx.quadraticCurveTo(notchX, notchH, notchX, notchH - 11);
    ctx.closePath();
    ctx.fill();

    // Determine menu bar text polarity on left side when Exact Raw bright
    const leftTopLuma = luma(currentScrim[8]);
    const leftTextColor =
      currentActiveMix > 0.5 && leftTopLuma > 0.72
        ? "rgba(18, 22, 34, 0.92)"
        : "rgba(255, 255, 255, 0.94)";

    ctx.font = '600 14px -apple-system, BlinkMacSystemFont, "Mona Sans", sans-serif';
    ctx.fillStyle = leftTextColor;
    ctx.fillText("Melisma", 22, 28);
    ctx.font = '450 13.5px -apple-system, BlinkMacSystemFont, "Mona Sans", sans-serif';
    ctx.fillText("File   Edit   View   Window", 92, 28);

    // Right menu bar status (+ purple recording indicator ONLY in 60fps Stream!)
    ctx.fillStyle = "rgba(255, 255, 255, 0.92)";
    ctx.textAlign = "right";
    ctx.fillText("Tue 9:41 AM", W - 20, 28);
    ctx.textAlign = "left";

    if (popState.syncEngine === "realtimeStream" && popState.fillMode !== "paused") {
      ctx.beginPath();
      ctx.arc(W - 118, 23, 5.5, 0, Math.PI * 2);
      ctx.fillStyle = "#a855f7";
      ctx.fill();
    }

    // 6. Real-Time 64-Stop Spectrum Bars + Luminance Curve (y = 204..336)
    const chartY = 206;
    const chartH = H - chartY;
    ctx.fillStyle = "#0a0e1b";
    ctx.fillRect(0, chartY, W, chartH);

    const stopW = W / STOP_COUNT;
    for (let i = 0; i < STOP_COUNT; i++) {
      const col = currentActiveMix > 0.05 ? currentScrim[i] : currentRaw[i];
      const alpha = currentActiveMix > 0.05 ? 0.95 : 0.25;
      ctx.fillStyle = rgbCss(col, alpha);
      ctx.fillRect(i * stopW + 1, chartY + 14, Math.max(2, stopW - 2), 26);
    }

    // Luminance curve plot across all 64 stops
    const plotTop = chartY + 52;
    const plotBottom = H - 14;
    const plotH = plotBottom - plotTop;

    // Brightness Cap horizontal threshold guide
    if (popState.fillMode === "ambient" && popState.contrastPolicy !== "exactRaw") {
      const capY = plotBottom - popState.brightnessCap * plotH;
      ctx.save();
      ctx.strokeStyle = "rgba(242, 190, 159, 0.50)";
      ctx.lineWidth = 1;
      ctx.setLineDash([5, 4]);
      ctx.beginPath();
      ctx.moveTo(0, capY);
      ctx.lineTo(W, capY);
      ctx.stroke();
      ctx.restore();
    }

    // Smooth luminance curve
    ctx.beginPath();
    for (let i = 0; i < STOP_COUNT; i++) {
      const x = (i / (STOP_COUNT - 1)) * W;
      const yVal = luma(currentActiveMix > 0.05 ? currentScrim[i] : currentRaw[i]);
      const y = plotBottom - yVal * plotH;
      if (i === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.strokeStyle = "#93b4ff";
    ctx.lineWidth = 2.2;
    ctx.stroke();

    // Subtle area fill under luminance curve
    ctx.lineTo(W, plotBottom);
    ctx.lineTo(0, plotBottom);
    ctx.closePath();
    const areaGrad = ctx.createLinearGradient(0, plotTop, 0, plotBottom);
    areaGrad.addColorStop(0, "rgba(147, 180, 255, 0.22)");
    areaGrad.addColorStop(1, "rgba(147, 180, 255, 0.0)");
    ctx.fillStyle = areaGrad;
    ctx.fill();
  }

  function stepAnimation(ts) {
    if (!lastTs) lastTs = ts;
    const dt = Math.min(0.05, Math.max(0.004, (ts - lastTs) / 1000));
    lastTs = ts;

    // Smooth critically damped exponential approach (tau ~ 0.09s)
    const factor = 1 - Math.exp(-dt / 0.085);
    let maxDelta = 0;

    for (let i = 0; i < STOP_COUNT; i++) {
      for (let c = 0; c < 3; c++) {
        const dR = targetRaw[i][c] - currentRaw[i][c];
        currentRaw[i][c] += dR * factor;
        maxDelta = Math.max(maxDelta, Math.abs(dR));

        const dS = targetScrim[i][c] - currentScrim[i][c];
        currentScrim[i][c] += dS * factor;
        maxDelta = Math.max(maxDelta, Math.abs(dS));
      }
    }

    const dOp = targetOpacity - currentOpacity;
    currentOpacity += dOp * factor;
    maxDelta = Math.max(maxDelta, Math.abs(dOp));

    const dAct = targetActiveMix - currentActiveMix;
    currentActiveMix += dAct * factor;
    maxDelta = Math.max(maxDelta, Math.abs(dAct));

    const dCor = targetCornerMix - currentCornerMix;
    currentCornerMix += dCor * factor;
    maxDelta = Math.max(maxDelta, Math.abs(dCor));

    const dBot = targetBottomCornerMix - currentBottomCornerMix;
    currentBottomCornerMix += dBot * factor;
    maxDelta = Math.max(maxDelta, Math.abs(dBot));

    drawSpectrumCanvas();

    if (maxDelta > 0.002) {
      rafId = requestAnimationFrame(stepAnimation);
    } else {
      currentRaw = targetRaw.map((c) => [...c]);
      currentScrim = targetScrim.map((c) => [...c]);
      currentOpacity = targetOpacity;
      currentActiveMix = targetActiveMix;
      currentCornerMix = targetCornerMix;
      currentBottomCornerMix = targetBottomCornerMix;
      drawSpectrumCanvas();
      rafId = null;
      lastTs = 0;
    }
  }

  function kickAnimation() {
    if (reducedMotionQuery.matches) {
      if (rafId) {
        cancelAnimationFrame(rafId);
        rafId = null;
      }
      currentRaw = targetRaw.map((c) => [...c]);
      currentScrim = targetScrim.map((c) => [...c]);
      currentOpacity = targetOpacity;
      currentActiveMix = targetActiveMix;
      currentCornerMix = targetCornerMix;
      currentBottomCornerMix = targetBottomCornerMix;
      drawSpectrumCanvas();
      return;
    }
    if (!rafId) {
      lastTs = 0;
      rafId = requestAnimationFrame(stepAnimation);
    }
  }

  function syncPopoverUI() {
    const enabled = popState.fillMode !== "paused";

    if (popPowerBtn) popPowerBtn.setAttribute("aria-pressed", String(enabled));
    if (popPowerLabel) popPowerLabel.textContent = enabled ? "On" : "Off";

    if (popSubtitle) {
      if (popState.fillMode === "paused") popSubtitle.textContent = "Paused";
      else if (popState.fillMode === "pureBlack") popSubtitle.textContent = "OLED Black · #000000";
      else popSubtitle.textContent = "Ambient · Display P3";
    }

    if (popSwatch) {
      if (popState.fillMode === "paused") {
        popSwatch.style.background = "transparent";
        popSwatch.style.boxShadow = "inset 0 0 0 1.5px rgba(244, 246, 255, 0.36)";
      } else if (popState.fillMode === "pureBlack") {
        popSwatch.style.background = "#050608";
        popSwatch.style.boxShadow = "inset 0 0 0 1px rgba(255, 255, 255, 0.28)";
      } else if (popState.sampleScene === "spectrum") {
        popSwatch.style.background = "linear-gradient(135deg, #d66650, #6b62b8, #2b55b8)";
        popSwatch.style.boxShadow = "inset 0 0 0 1px rgba(255, 255, 255, 0.24)";
      } else if (popState.sampleScene === "dark") {
        popSwatch.style.background = "linear-gradient(135deg, #181a20, #2c3140)";
        popSwatch.style.boxShadow = "inset 0 0 0 1px rgba(255, 255, 255, 0.24)";
      } else {
        popSwatch.style.background = "linear-gradient(135deg, #d8dce6 0%, #616673 50%, #1b1e25 100%)";
        popSwatch.style.boxShadow = "inset 0 0 0 1px rgba(255, 255, 255, 0.24)";
      }
    }

    popModeBtns.forEach((btn) => {
      btn.setAttribute("aria-pressed", String(btn.dataset.popMode === popState.fillMode));
    });

    popEngineBtns.forEach((btn) => {
      btn.setAttribute("aria-pressed", String(btn.dataset.popEngine === popState.syncEngine));
    });

    if (popStreamNotice) {
      popStreamNotice.hidden = popState.syncEngine !== "realtimeStream";
    }

    if (popTuningCard) {
      popTuningCard.classList.toggle("is-dimmed", popState.fillMode !== "ambient");
    }

    if (sliderOpacity) sliderOpacity.value = String(Math.round(popState.topOpacity * 100));
    if (valOpacity) valOpacity.textContent = `${Math.round(popState.topOpacity * 100)}%`;

    if (sliderSpread) sliderSpread.value = popState.horizontalSpread.toFixed(1);
    if (valSpread) valSpread.textContent = popState.horizontalSpread.toFixed(1);

    if (sliderCap) sliderCap.value = popState.brightnessCap.toFixed(2);
    if (valCap) valCap.textContent = popState.brightnessCap.toFixed(2);

    if (selectContrast) selectContrast.value = popState.contrastPolicy;
    if (toggleTopCorner) toggleTopCorner.checked = popState.fillCornerSeam;
    if (toggleBottomCorner) toggleBottomCorner.checked = popState.fillBottomSeam;

    vizSampleBtns.forEach((btn) => {
      btn.setAttribute("aria-pressed", String(btn.dataset.vizSample === popState.sampleScene));
    });

    recomputeTargets();

    if (vizTelemetry) {
      if (popState.fillMode === "paused") {
        vizTelemetry.textContent = "Paused · Standard macOS frosted bar active";
      } else if (popState.fillMode === "pureBlack") {
        vizTelemetry.textContent = `OLED Black 100% · ${popState.fillCornerSeam ? "28pt sealed" : "corners open"}`;
      } else {
        const effPct = Math.round(targetOpacity * 100);
        vizTelemetry.textContent = `effectiveTopOpacity ${effPct}% · σ ${popState.horizontalSpread.toFixed(1)} · ${popState.fillCornerSeam ? "28pt sealed" : "corners open"}`;
      }
    }

    if (vizPolicyReadout) {
      const policyNames = {
        adaptiveContrast: "Stage-1 raw seam + Stage-2 Preserve Color veil",
        exactRaw: "Exact Raw window color (no contrast scrim)",
        darkTint: "Stage-2 Dark Tint legibility veil",
        pureBlack: "Pure Black guard over bright windows",
      };
      if (popState.fillMode === "pureBlack") {
        vizPolicyReadout.textContent = "Pure #000000 bezel flush with hardware notch";
      } else if (popState.fillMode === "paused") {
        vizPolicyReadout.textContent = "Overlay hidden · 0% CPU";
      } else {
        vizPolicyReadout.textContent = policyNames[popState.contrastPolicy] || "";
      }
    }
  }

  if (popPowerBtn) {
    popPowerBtn.addEventListener("click", () => {
      popState.fillMode = popState.fillMode === "paused" ? "ambient" : "paused";
      syncPopoverUI();
    });
  }

  popModeBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      popState.fillMode = btn.dataset.popMode || "ambient";
      syncPopoverUI();
    });
  });

  popEngineBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      popState.syncEngine = btn.dataset.popEngine || "scrollBurst";
      syncPopoverUI();
    });
  });

  if (sliderOpacity) {
    sliderOpacity.addEventListener("input", () => {
      popState.topOpacity = Number(sliderOpacity.value) / 100;
      if (popState.fillMode !== "ambient") popState.fillMode = "ambient";
      syncPopoverUI();
    });
  }

  if (sliderSpread) {
    sliderSpread.addEventListener("input", () => {
      popState.horizontalSpread = Number(sliderSpread.value);
      if (popState.fillMode !== "ambient") popState.fillMode = "ambient";
      syncPopoverUI();
    });
  }

  if (sliderCap) {
    sliderCap.addEventListener("input", () => {
      popState.brightnessCap = Number(sliderCap.value);
      if (popState.fillMode !== "ambient") popState.fillMode = "ambient";
      syncPopoverUI();
    });
  }

  if (selectContrast) {
    selectContrast.addEventListener("change", () => {
      popState.contrastPolicy = selectContrast.value;
      if (popState.fillMode !== "ambient") popState.fillMode = "ambient";
      syncPopoverUI();
    });
  }

  if (toggleTopCorner) {
    toggleTopCorner.addEventListener("change", () => {
      popState.fillCornerSeam = toggleTopCorner.checked;
      syncPopoverUI();
    });
  }

  if (toggleBottomCorner) {
    toggleBottomCorner.addEventListener("change", () => {
      popState.fillBottomSeam = toggleBottomCorner.checked;
      syncPopoverUI();
    });
  }

  if (btnReset) {
    btnReset.addEventListener("click", () => {
      Object.assign(popState, DEFAULT_POP, { sampleScene: popState.sampleScene });
      syncPopoverUI();
    });
  }

  if (btnQuit) {
    btnQuit.addEventListener("click", () => {
      popState.fillMode = "paused";
      syncPopoverUI();
    });
  }

  vizSampleBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      popState.sampleScene = btn.dataset.vizSample || "mixed";
      syncPopoverUI();
    });
  });

  syncPopoverUI();

  /* =========================================================
     7. ZERO-LAYOUT-SHIFT CLIPBOARD COPY BUTTONS
     ========================================================= */
  const copyButtons = Array.from(document.querySelectorAll("[data-copy-cmd]"));

  copyButtons.forEach((btn) => {
    const labelEl = btn.querySelector(".copy-label") || btn;
    const defaultLabel = labelEl.textContent;
    let timer = null;

    btn.addEventListener("click", async () => {
      const cmd = btn.dataset.copyCmd || "";
      try {
        await navigator.clipboard.writeText(cmd);
      } catch (_) {
        const ta = document.createElement("textarea");
        ta.value = cmd;
        ta.style.position = "fixed";
        ta.style.opacity = "0";
        document.body.appendChild(ta);
        ta.select();
        document.execCommand("copy");
        document.body.removeChild(ta);
      }

      btn.classList.add("is-copied");
      labelEl.textContent = "Copied";
      clearTimeout(timer);
      timer = setTimeout(() => {
        btn.classList.remove("is-copied");
        labelEl.textContent = defaultLabel;
      }, 1700);
    });
  });

  /* =========================================================
     8. SPRING CONCENTRIC RIPPLE ON HERO WORDMARK + PILL ORIGIN
     ========================================================= */
  const heroWordmark = document.getElementById("hero-wordmark");

  if (heroWordmark) {
    let wx = 0;
    let wy = 0;
    let vwx = 0;
    let vwy = 0;
    let tx = 0;
    let ty = 0;

    let rx = 0;
    let ry = 0;
    let rad = 0;
    let vrad = 0;
    let targetRad = 0;

    let hovering = false;
    let wordmarkRaf = null;
    let lastTs = 0;

    function farthestCornerRadius(x, y, w, h) {
      const d1 = Math.hypot(x, y);
      const d2 = Math.hypot(w - x, y);
      const d3 = Math.hypot(x, h - y);
      const d4 = Math.hypot(w - x, h - y);
      return Math.max(d1, d2, d3, d4) + 210;
    }

    let flowAngle = 0; // 0deg = bottom-to-top rise, 180deg = top-to-bottom descent

    function applyWordmarkVars(rectW, rectH) {
      const clampedR = Math.max(0, rad);
      const rInner = Math.max(0, clampedR - 175);
      const rMid = Math.max(0, clampedR - 80);
      const yRatio = rectH > 0 ? Math.max(0, Math.min(1, wy / rectH)) : 0.5;
      const xRatio = rectW > 0 ? Math.max(0, Math.min(1, wx / rectW)) : 0.5;
      // Vertical ambient flow tilts gently with pointer X and glides visibly with pointer X/Y
      const angle = flowAngle + (xRatio - 0.5) * 44;
      const gradPosX = xRatio * 100;
      const gradPosY = (1 - yRatio) * 100;
      heroWordmark.style.setProperty("--wx", `${wx.toFixed(1)}px`);
      heroWordmark.style.setProperty("--wy", `${wy.toFixed(1)}px`);
      heroWordmark.style.setProperty("--rx", `${rx.toFixed(1)}px`);
      heroWordmark.style.setProperty("--ry", `${ry.toFixed(1)}px`);
      heroWordmark.style.setProperty("--r-inner", `${rInner.toFixed(1)}px`);
      heroWordmark.style.setProperty("--r-mid", `${rMid.toFixed(1)}px`);
      heroWordmark.style.setProperty("--r-outer", `${clampedR.toFixed(1)}px`);
      heroWordmark.style.setProperty("--wa", `${angle.toFixed(1)}deg`);
      heroWordmark.style.setProperty("--wposx", `${gradPosX.toFixed(1)}%`);
      heroWordmark.style.setProperty("--wposy", `${gradPosY.toFixed(1)}%`);
    }

    function stepWordmark(ts) {
      if (!lastTs) lastTs = ts;
      const dt = Math.min(0.032, Math.max(0.004, (ts - lastTs) / 1000));
      lastTs = ts;

      const rect = heroWordmark.getBoundingClientRect();

      // Critically damped spring for pointer flow position
      const kPos = 95;
      const cPos = 19.5;
      const ax = -kPos * (wx - tx) - cPos * vwx;
      const ay = -kPos * (wy - ty) - cPos * vwy;
      vwx += ax * dt;
      vwy += ay * dt;
      wx += vwx * dt;
      wy += vwy * dt;

      if (hovering) {
        rx += (wx - rx) * Math.min(1, dt * 7);
        ry += (wy - ry) * Math.min(1, dt * 7);
        targetRad = farthestCornerRadius(rx, ry, rect.width, rect.height);
      }

      // Critically damped spring for concentric ripple radius (zero bounce, interruptible)
      const kRad = hovering ? 84 : 130;
      const cRad = hovering ? 18.6 : 23;
      const aRad = -kRad * (rad - targetRad) - cRad * vrad;
      vrad += aRad * dt;
      rad += vrad * dt;
      if (!hovering && rad < 0.25) {
        rad = 0;
        vrad = 0;
      }

      applyWordmarkVars(rect.width, rect.height);

      const posSettled =
        Math.abs(tx - wx) < 0.3 &&
        Math.abs(ty - wy) < 0.3 &&
        Math.abs(vwx) < 1 &&
        Math.abs(vwy) < 1;
      const radSettled = Math.abs(targetRad - rad) < 0.5 && Math.abs(vrad) < 2;

      if (hovering || !posSettled || !radSettled) {
        wordmarkRaf = requestAnimationFrame(stepWordmark);
      } else {
        wordmarkRaf = null;
        lastTs = 0;
      }
    }

    function ensureWordmarkLoop() {
      if (!wordmarkRaf) {
        lastTs = 0;
        wordmarkRaf = requestAnimationFrame(stepWordmark);
      }
    }

    heroWordmark.addEventListener("pointerenter", (e) => {
      if (e.pointerType && e.pointerType !== "mouse" && e.pointerType !== "pen") return;
      if (reducedMotionQuery.matches) return;
      const rect = heroWordmark.getBoundingClientRect();
      const px = e.clientX - rect.left;
      const py = e.clientY - rect.top;
      tx = px;
      ty = py;
      // Anchor fresh ripple origin & vertical flow direction to where pointer enters
      if (rad < 2) {
        wx = px;
        wy = py;
        rx = px;
        ry = py;
        vwx = 0;
        vwy = 0;
        flowAngle = py < rect.height * 0.45 ? 180 : 0;
      }
      hovering = true;
      targetRad = farthestCornerRadius(rx, ry, rect.width, rect.height);
      applyWordmarkVars(rect.width, rect.height);
      ensureWordmarkLoop();
    });

    heroWordmark.addEventListener("pointermove", (e) => {
      if (!hovering || reducedMotionQuery.matches) return;
      const rect = heroWordmark.getBoundingClientRect();
      tx = e.clientX - rect.left;
      ty = e.clientY - rect.top;
      ensureWordmarkLoop();
    });

    heroWordmark.addEventListener("pointerleave", (e) => {
      if (reducedMotionQuery.matches) return;
      const rect = heroWordmark.getBoundingClientRect();
      const px = Math.max(0, Math.min(rect.width, e.clientX - rect.left));
      const py = Math.max(0, Math.min(rect.height, e.clientY - rect.top));
      rx = px;
      ry = py;
      tx = px;
      ty = py;
      hovering = false;
      targetRad = 0;
      ensureWordmarkLoop();
    });
  }

  // Pointer-origin inversion fill on primary Download CTA pills
  const invertPills = Array.from(document.querySelectorAll(".cta-primary, .fnav-cta"));
  invertPills.forEach((pill) => {
    function syncOrigin(e) {
      if (e.pointerType && e.pointerType !== "mouse" && e.pointerType !== "pen") return;
      const rect = pill.getBoundingClientRect();
      const x = ((e.clientX - rect.left) / rect.width) * 100;
      const y = ((e.clientY - rect.top) / rect.height) * 100;
      pill.style.setProperty("--bx", `${Math.max(0, Math.min(100, x)).toFixed(1)}%`);
      pill.style.setProperty("--by", `${Math.max(0, Math.min(100, y)).toFixed(1)}%`);
    }
    pill.addEventListener("pointerenter", syncOrigin);
    pill.addEventListener("pointermove", syncOrigin);
  });
})();
