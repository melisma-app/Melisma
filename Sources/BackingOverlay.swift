import AppKit
import Metal
import QuartzCore

/// Borderless click-through window that sits directly behind normal app windows
/// (level = normal - 1) and behind the transparent menu bar, filling both the
/// menu bar strip and the tiny rounded-corner leak gaps without touching the
/// foreground app's native corners.
final class MelismaWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        return frameRect
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class MetalOverlayContext {
    static let shared: MetalOverlayContext? = MetalOverlayContext()

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let pipelineState: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue()
        else {
            return nil
        }

        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            guard let vertexFn = library.makeFunction(name: "melismaFullscreenVertex"),
                  let fragmentFn = library.makeFunction(name: "melismaTopFragment")
            else {
                return nil
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vertexFn
            desc.fragmentFunction = fragmentFn
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.colorAttachments[0].isBlendingEnabled = false

            self.device = device
            self.commandQueue = commandQueue
            self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            return nil
        }
    }

    private static let shaderSource: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct TopUniforms {
        float2 viewSize;
        float menuBarHeight;
        float barY;
        float seamHeight;
        float backingScale;
        float topOpacity;
        float seamRawOpacity;
        float barAlpha;
        float cornerAlpha;
        uint rawSpanCount;
        uint mergedSpanCount;
    };

    struct VertexOut {
        float4 position [[position]];
    };

    vertex VertexOut melismaFullscreenVertex(uint vid [[vertex_id]]) {
        VertexOut out;
        float2 pos = float2(
            (vid == 1) ? 3.0f : -1.0f,
            (vid == 2) ? 3.0f : -1.0f
        );
        out.position = float4(pos, 0.0f, 1.0f);
        return out;
    }

    static inline float3 sampleStops64(constant float4 *stops, float u) {
        float fIdx = saturate(u) * 63.0f;
        uint i0 = min(63u, uint(floor(fIdx)));
        uint i1 = min(63u, i0 + 1u);
        float frac = fIdx - float(i0);
        return mix(stops[i0].xyz, stops[i1].xyz, frac);
    }

    static inline float linearToP3Component(float c) {
        c = saturate(c);
        return (c <= 0.0031308f) ? (12.92f * c) : (1.055f * pow(c, 1.0f / 2.4f) - 0.055f);
    }

    static inline float3 oklabToDisplayP3(float3 lab) {
        float l_ = lab.x + 0.3963377922f * lab.y + 0.2158037581f * lab.z;
        float m_ = lab.x - 0.1055613423f * lab.y - 0.0638541748f * lab.z;
        float s_ = lab.x - 0.0894841821f * lab.y - 1.2914855379f * lab.z;

        float l = l_ * l_ * l_;
        float m = m_ * m_ * m_;
        float s = s_ * s_ * s_;

        float3 linP3 = float3(
             3.1277689867f * l - 2.2571357955f * m + 0.1293668086f * s,
            -1.0910090474f * l + 2.4133317583f * m - 0.3223227107f * s,
            -0.0260108132f * l - 0.5080413257f * m + 1.5340521389f * s
        );

        return float3(
            linearToP3Component(linP3.x),
            linearToP3Component(linP3.y),
            linearToP3Component(linP3.z)
        );
    }

    static inline float interleavedGradientNoise(float2 p) {
        return fract(52.9829189f * fract(dot(p, float2(0.06711056f, 0.00583715f))));
    }

    static inline float3 applyTriangularDither(float3 rgb, float2 pixelPos) {
        float n1 = interleavedGradientNoise(pixelPos);
        float n2 = interleavedGradientNoise(pixelPos + float2(17.0f, 31.0f));
        float tri = (n1 - n2) * (0.5f / 255.0f);
        return saturate(rgb + tri);
    }

    static inline float evalScrimVeil(float v) {
        if (v <= 0.16f) {
            return mix(0.00f, 0.48f, v / 0.16f);
        } else if (v <= 0.36f) {
            return mix(0.48f, 0.88f, (v - 0.16f) / 0.20f);
        } else if (v <= 0.60f) {
            return mix(0.88f, 0.98f, (v - 0.36f) / 0.24f);
        } else {
            return mix(0.98f, 1.00f, (v - 0.60f) / 0.40f);
        }
    }

    static inline float evalTopOpacityMask(float v, float topOp) {
        if (topOp >= 0.998f) {
            return 1.0f;
        }
        float midAlpha = 1.0f - (1.0f - topOp) * 0.25f;
        if (v <= 0.36f) {
            return mix(1.0f, midAlpha, v / 0.36f);
        } else {
            return mix(midAlpha, topOp, (v - 0.36f) / 0.64f);
        }
    }

    static inline float evalHorizMask(float xPt, constant float4 *mergedSpans, uint count) {
        float hAlpha = 0.0f;
        for (uint i = 0u; i < count; ++i) {
            float4 s = mergedSpans[i];
            float leftA = (s.y > s.x) ? saturate((xPt - s.x) / (s.y - s.x)) : ((xPt >= s.y) ? 1.0f : 0.0f);
            float rightA = (s.w > s.z) ? saturate((s.w - xPt) / (s.w - s.z)) : ((xPt <= s.z) ? 1.0f : 0.0f);
            hAlpha = max(hAlpha, min(leftA, rightA));
        }
        return hAlpha;
    }

    fragment float4 melismaTopFragment(
        VertexOut in [[stage_in]],
        constant TopUniforms &u [[buffer(0)]],
        constant float4 *barOKLab [[buffer(1)]],
        constant float4 *cornerOKLab [[buffer(2)]],
        constant float2 *rawSpans [[buffer(3)]],
        constant float4 *mergedSpans [[buffer(4)]]
    ) {
        float scale = max(1.0f, u.backingScale);
        float xPt = in.position.x / scale;
        float yPt = u.viewSize.y - (in.position.y / scale);
        float uNorm = saturate(xPt / max(1.0f, u.viewSize.x));

        if (yPt < u.barY) {
            if (u.cornerAlpha <= 0.0005f || u.seamHeight <= 0.0f || yPt < (u.barY - u.seamHeight)) {
                return float4(0.0f);
            }
            bool inside = false;
            for (uint i = 0u; i < u.rawSpanCount; ++i) {
                float2 s = rawSpans[i];
                if (xPt >= s.x && xPt <= s.y) {
                    inside = true;
                    break;
                }
            }
            if (!inside) {
                return float4(0.0f);
            }
            float3 lab = sampleStops64(cornerOKLab, uNorm);
            float3 rgb = applyTriangularDither(oklabToDisplayP3(lab), in.position.xy);
            float a = saturate(u.cornerAlpha);
            return float4(rgb * a, a);
        }

        if (u.barAlpha <= 0.0005f) {
            return float4(0.0f);
        }

        float v = saturate((yPt - u.barY) / max(1.0f, u.menuBarHeight));
        float3 cornerLab = sampleStops64(cornerOKLab, uNorm);
        float3 barLab = sampleStops64(barOKLab, uNorm);
        float veil = evalScrimVeil(v) * saturate(u.seamRawOpacity);
        float3 lab = mix(cornerLab, barLab, veil);
        float3 rgb = applyTriangularDither(oklabToDisplayP3(lab), in.position.xy);

        float vertMask = evalTopOpacityMask(v, saturate(u.topOpacity));
        float horizMask = (u.mergedSpanCount > 0u) ? evalHorizMask(xPt, mergedSpans, u.mergedSpanCount) : 1.0f;
        float a = saturate(u.barAlpha * vertMask * horizMask);
        return float4(rgb * a, a);
    }
    """
}

final class MelismaBackingView: NSView {
    private static let maxSpans = 16

    private struct TopUniforms {
        var viewSize: SIMD2<Float>
        var menuBarHeight: Float
        var barY: Float
        var seamHeight: Float
        var backingScale: Float
        var topOpacity: Float
        var seamRawOpacity: Float
        var barAlpha: Float
        var cornerAlpha: Float
        var rawSpanCount: UInt32
        var mergedSpanCount: UInt32
    }

    private struct SpanKey: Equatable {
        let x0: Int
        let x1: Int

        init(_ span: ClosedRange<CGFloat>) {
            self.x0 = Int(round(span.lowerBound * 2.0))
            self.x1 = Int(round(span.upperBound * 2.0))
        }
    }

    private struct TopRenderKey: Equatable {
        let visible: Bool
        let topOpacityKey: Int
        let seamRawOpacityKey: Int
        let cornerOverlap: Int
        let menuBarHeightKey: Int
        let maskMenuBarToSpans: Bool
        let seamSpans: [SpanKey]
        let barSignature: [UInt32]
        let cornerSignature: [UInt32]
    }

    private struct BottomRenderKey: Equatable {
        let visible: Bool
        let seamSpans: [SpanKey]
        let colorKey: UInt32
    }

    private final class MetalDisplayLinkProxy: NSObject, CAMetalDisplayLinkDelegate {
        weak var owner: MelismaBackingView?

        init(owner: MelismaBackingView) {
            self.owner = owner
        }

        func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
            owner?.handleMetalDisplayLinkUpdate(update)
        }
    }

    private let menuBarHeight: CGFloat
    private let isBottomStrip: Bool

    // Single Display-P3 SDR-locked CAMetalLayer for the top strip (replaces 7 CALayers).
    private let metalLayer = CAMetalLayer()

    // Bottom-strip architecture (clean layer = -1 OLED black mask).
    private let bottomFillLayer = CAShapeLayer()

    private var lastTopKey: TopRenderKey?
    private var lastBottomKey: BottomRenderKey?
    private var currentVisible: Bool = false
    private var currentBottomColor: CGColor = CGColor(gray: 0, alpha: 0)

    // On-demand CAMetalDisplayLink & critically-damped 2nd-order OKLab spring state (0% CPU/GPU when idle).
    private var metalDisplayLink: CAMetalDisplayLink?
    private var metalDisplayLinkProxy: MetalDisplayLinkProxy?
    private var lastDisplayLinkTimestamp: CFTimeInterval = 0
    private var activeColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    private var hasInitializedOKLab: Bool = false
    private var currentBarOKLab: [SIMD4<Float>] = Array(repeating: .zero, count: ColorSampler.profileStopCount)
    private var targetBarOKLab: [SIMD4<Float>] = Array(repeating: .zero, count: ColorSampler.profileStopCount)
    private var barOKLabVel: [SIMD4<Float>] = Array(repeating: .zero, count: ColorSampler.profileStopCount)

    private var currentCornerOKLab: [SIMD4<Float>] = Array(repeating: .zero, count: ColorSampler.profileStopCount)
    private var targetCornerOKLab: [SIMD4<Float>] = Array(repeating: .zero, count: ColorSampler.profileStopCount)
    private var cornerOKLabVel: [SIMD4<Float>] = Array(repeating: .zero, count: ColorSampler.profileStopCount)

    private var currentTopOpacity: Float = 0.90
    private var targetTopOpacity: Float = 0.90
    private var topOpacityVel: Float = 0.0

    private var currentSeamRawOpacity: Float = 0.0
    private var targetSeamRawOpacity: Float = 0.0
    private var seamRawOpacityVel: Float = 0.0

    private var currentBarAlpha: Float = 0.0
    private var targetBarAlpha: Float = 0.0
    private var barAlphaVel: Float = 0.0

    private var currentCornerAlpha: Float = 0.0
    private var targetCornerAlpha: Float = 0.0
    private var cornerAlphaVel: Float = 0.0

    private var colorSpringOmega: Float = Float(4.6 / 0.36)
    private var fadeSpringOmega: Float = Float(4.6 / 0.20)

    private var activeMenuBarHeight: CGFloat
    private var activeCornerOverlap: CGFloat = 0
    private var rawSpansBuffer: [SIMD2<Float>] = Array(repeating: .zero, count: MelismaBackingView.maxSpans)
    private var rawSpanCount: UInt32 = 0
    private var mergedSpansBuffer: [SIMD4<Float>] = Array(repeating: .zero, count: MelismaBackingView.maxSpans)
    private var mergedSpanCount: UInt32 = 0

    init(frame frameRect: NSRect, menuBarHeight: CGFloat, isBottomStrip: Bool = false) {
        self.menuBarHeight = menuBarHeight
        self.activeMenuBarHeight = menuBarHeight
        self.isBottomStrip = isBottomStrip
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.backgroundColor = CGColor.clear

        if isBottomStrip {
            setupBottomStrip()
        } else {
            setupTopStrip()
        }
    }

    deinit {
        stopMetalDisplayLink()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        if isBottomStrip {
            bottomFillLayer.frame = bounds
        } else {
            let sizeChanged = syncMetalLayerDrawableSize()
            if sizeChanged && metalDisplayLink == nil && (currentVisible || currentBarAlpha > 0.001 || currentCornerAlpha > 0.001) {
                renderImmediateFrame()
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if !isBottomStrip {
            let sizeChanged = syncMetalLayerDrawableSize()
            if sizeChanged && metalDisplayLink == nil && (currentVisible || currentBarAlpha > 0.001 || currentCornerAlpha > 0.001) {
                renderImmediateFrame()
            }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if !isBottomStrip {
            let sizeChanged = syncMetalLayerDrawableSize()
            if sizeChanged && metalDisplayLink == nil && (currentVisible || currentBarAlpha > 0.001 || currentCornerAlpha > 0.001) {
                renderImmediateFrame()
            }
        }
    }

    private func setupBottomStrip() {
        bottomFillLayer.frame = bounds
        bottomFillLayer.fillColor = currentBottomColor
        bottomFillLayer.strokeColor = nil
        bottomFillLayer.actions = Self.disabledLayerActions
        Self.lockStandardDynamicRange(bottomFillLayer)
        layer?.addSublayer(bottomFillLayer)
    }

    private func setupTopStrip() {
        metalLayer.device = MetalOverlayContext.shared?.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.displaySyncEnabled = false
        metalLayer.wantsExtendedDynamicRangeContent = false
        metalLayer.colorspace = activeColorSpace
        metalLayer.actions = Self.disabledLayerActions
        Self.lockStandardDynamicRange(metalLayer)

        _ = syncMetalLayerDrawableSize()
        layer?.addSublayer(metalLayer)
    }

    private func currentBackingScale() -> CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    @discardableResult
    private func syncMetalLayerDrawableSize() -> Bool {
        let scale = max(1.0, currentBackingScale())
        metalLayer.frame = bounds
        metalLayer.contentsScale = scale
        let w = max(1, Int(round(bounds.width * scale)))
        let h = max(1, Int(round(bounds.height * scale)))
        let newSize = CGSize(width: w, height: h)
        if metalLayer.drawableSize != newSize {
            metalLayer.drawableSize = newSize
            return true
        }
        return false
    }

    func updateTop(
        menuBarHeight: CGFloat,
        cornerOverlap: CGFloat,
        seamSpans: [ClosedRange<CGFloat>],
        barRGB: [SIMD3<Float>],
        cornerRGB: [SIMD3<Float>],
        barSignature: [UInt32],
        cornerSignature: [UInt32],
        colorSpace: CGColorSpace? = nil,
        topOpacity: CGFloat = 0.90,
        seamRawOpacity: CGFloat = 1.0,
        maskMenuBarToSpans: Bool = true,
        visible: Bool,
        fadeDuration: CFTimeInterval? = nil,
        colorCrossfadeDuration: CFTimeInterval = 0.36
    ) {
        guard !isBottomStrip else { return }

        let clampedOpacity = max(0.0, min(1.0, topOpacity))
        let topOpacityKey = Int(round(clampedOpacity * 200.0))
        let clampedSeamRaw = max(0.0, min(1.0, seamRawOpacity))
        let seamRawOpacityKey = Int(round(clampedSeamRaw * 200.0))

        // O(1) State Diffing (64-stop quantized signatures): skip all Metal/spring work when unchanged.
        let key = TopRenderKey(
            visible: visible,
            topOpacityKey: topOpacityKey,
            seamRawOpacityKey: seamRawOpacityKey,
            cornerOverlap: Int(round(cornerOverlap * 2.0)),
            menuBarHeightKey: Int(round(menuBarHeight * 2.0)),
            maskMenuBarToSpans: maskMenuBarToSpans,
            seamSpans: visible ? seamSpans.map(SpanKey.init) : [],
            barSignature: visible ? barSignature : [],
            cornerSignature: visible ? cornerSignature : []
        )
        if key == lastTopKey {
            return
        }
        let wasVisible = currentVisible
        lastTopKey = key
        currentVisible = visible

        let width = bounds.width
        activeMenuBarHeight = menuBarHeight
        activeCornerOverlap = max(0, cornerOverlap)

        if let colorSpace {
            let resolvedCS = (colorSpace.name != nil ? colorSpace : nil)
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? colorSpace
            if activeColorSpace != resolvedCS || metalLayer.colorspace != resolvedCS {
                activeColorSpace = resolvedCS
                metalLayer.colorspace = resolvedCS
            }
        }
        _ = syncMetalLayerDrawableSize()

        let resolvedFadeDuration = fadeDuration ?? (visible ? 0.20 : 0.10)
        fadeSpringOmega = Float(4.6 / max(0.06, resolvedFadeDuration))

        if visible {
            // Update raw spans (under-corner mask) and merged feathered spans (menu bar horizontal mask).
            let barY = max(0, bounds.height - menuBarHeight)
            let seamHeight = min(activeCornerOverlap, barY)
            var rawIdx = 0
            if seamHeight > 0 {
                for span in seamSpans {
                    let x0 = max(0, min(width, span.lowerBound))
                    let x1 = max(x0, min(width, span.upperBound))
                    if x1 - x0 > 4, rawIdx < Self.maxSpans {
                        rawSpansBuffer[rawIdx] = SIMD2<Float>(Float(x0), Float(x1))
                        rawIdx += 1
                    }
                }
            }
            rawSpanCount = UInt32(rawIdx)
            let hasCornerSeam = (rawIdx > 0)

            updateMergedSpansBuffer(
                seamSpans: seamSpans,
                width: width,
                maskMenuBarToSpans: maskMenuBarToSpans
            )

            // Convert 64-stop Display P3 -> OKLab once per TopRenderKey change.
            Self.displayP3StopsToOKLab(barRGB, into: &targetBarOKLab)
            Self.displayP3StopsToOKLab(cornerRGB, into: &targetCornerOKLab)

            let showSeamRaw = (barSignature != cornerSignature) && (clampedSeamRaw > 0.005)
            targetTopOpacity = Float(clampedOpacity)
            targetSeamRawOpacity = showSeamRaw ? Float(clampedSeamRaw) : 0.0
            targetBarAlpha = 1.0
            targetCornerAlpha = hasCornerSeam ? 1.0 : 0.0

            let shouldSnapColors = !wasVisible || !hasInitializedOKLab || colorCrossfadeDuration <= 0.005
            if shouldSnapColors {
                currentBarOKLab = targetBarOKLab
                currentCornerOKLab = targetCornerOKLab
                zeroColorVelocities()
                currentTopOpacity = targetTopOpacity
                topOpacityVel = 0
                currentSeamRawOpacity = targetSeamRawOpacity
                seamRawOpacityVel = 0
                hasInitializedOKLab = true
            } else {
                colorSpringOmega = Float(4.6 / max(0.06, colorCrossfadeDuration))
            }

            if resolvedFadeDuration <= 0.005 {
                currentBarAlpha = targetBarAlpha
                barAlphaVel = 0
                currentCornerAlpha = targetCornerAlpha
                cornerAlphaVel = 0
            }

            if needsSpringAnimation() {
                startMetalDisplayLinkIfNeeded()
            } else {
                snapAllTargetsAndZeroVelocities()
                stopMetalDisplayLink()
                renderImmediateFrame()
            }
        } else {
            // Smoothly fade barAlpha & cornerAlpha to 0 (barRGB/cornerRGB may be empty).
            targetBarAlpha = 0.0
            targetCornerAlpha = 0.0

            if resolvedFadeDuration <= 0.005 || (currentBarAlpha < 0.002 && currentCornerAlpha < 0.002 && abs(barAlphaVel) < 0.01 && abs(cornerAlphaVel) < 0.01) {
                currentBarAlpha = 0.0
                barAlphaVel = 0.0
                currentCornerAlpha = 0.0
                cornerAlphaVel = 0.0
                stopMetalDisplayLink()
                renderImmediateFrame()
            } else {
                startMetalDisplayLinkIfNeeded()
            }
        }
    }

    private func updateMergedSpansBuffer(
        seamSpans: [ClosedRange<CGFloat>],
        width: CGFloat,
        maskMenuBarToSpans: Bool,
        edgeSnap: CGFloat = 12.0,
        featherPt: CGFloat = 28.0
    ) {
        guard maskMenuBarToSpans, width > 0 else {
            mergedSpanCount = 0
            return
        }
        let merged = Self.mergedSpans(seamSpans, width: width)
        guard !merged.isEmpty else {
            mergedSpanCount = 0
            return
        }
        if merged.count == 1,
           merged[0].lowerBound <= edgeSnap,
           merged[0].upperBound >= width - edgeSnap
        {
            mergedSpanCount = 0
            return
        }

        let count = min(merged.count, Self.maxSpans)
        for idx in 0..<count {
            let span = merged[idx]
            let leftTouchesEdge = (span.lowerBound <= edgeSnap)
            let rightTouchesEdge = (span.upperBound >= width - edgeSnap)
            let prevRight = (idx > 0) ? merged[idx - 1].upperBound : 0
            let nextLeft = (idx + 1 < merged.count) ? merged[idx + 1].lowerBound : width

            let fadeStart: CGFloat
            let solidStart: CGFloat
            if leftTouchesEdge {
                fadeStart = 0
                solidStart = 0
            } else {
                let availLeft = (idx > 0) ? max(0, (span.lowerBound - prevRight) * 0.45) : span.lowerBound
                let fLeft = min(featherPt, availLeft)
                fadeStart = max(0, span.lowerBound - fLeft)
                solidStart = span.lowerBound
            }

            let solidEnd: CGFloat
            let fadeEnd: CGFloat
            if rightTouchesEdge {
                solidEnd = width
                fadeEnd = width
            } else {
                let availRight = (idx + 1 < merged.count) ? max(0, (nextLeft - span.upperBound) * 0.45) : (width - span.upperBound)
                let fRight = min(featherPt, availRight)
                solidEnd = span.upperBound
                fadeEnd = min(width, span.upperBound + fRight)
            }

            mergedSpansBuffer[idx] = SIMD4<Float>(
                Float(fadeStart),
                Float(solidStart),
                Float(solidEnd),
                Float(fadeEnd)
            )
        }
        mergedSpanCount = UInt32(count)
    }

    private func startMetalDisplayLinkIfNeeded() {
        if let existing = metalDisplayLink {
            if existing.isPaused {
                lastDisplayLinkTimestamp = 0
                existing.isPaused = false
            }
            return
        }
        let link = CAMetalDisplayLink(metalLayer: metalLayer)
        let proxy = MetalDisplayLinkProxy(owner: self)
        metalDisplayLinkProxy = proxy
        link.delegate = proxy
        // Cap ambient menu-bar crossfades at 60Hz (30Hz in Low Power Mode) so subtle color glides
        // never force ProMotion panels and WindowServer up to 120Hz compositing.
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        } else {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60)
        }
        link.preferredFrameLatency = 1
        lastDisplayLinkTimestamp = 0
        link.add(to: .main, forMode: .common)
        metalDisplayLink = link
    }

    private func stopMetalDisplayLink() {
        metalDisplayLink?.invalidate()
        metalDisplayLink = nil
        metalDisplayLinkProxy = nil
        lastDisplayLinkTimestamp = 0
    }

    private func zeroColorVelocities() {
        let count = ColorSampler.profileStopCount
        for i in 0..<count {
            barOKLabVel[i] = .zero
            cornerOKLabVel[i] = .zero
        }
    }

    private func snapAllTargetsAndZeroVelocities() {
        currentBarOKLab = targetBarOKLab
        currentCornerOKLab = targetCornerOKLab
        zeroColorVelocities()
        currentTopOpacity = targetTopOpacity
        topOpacityVel = 0
        currentSeamRawOpacity = targetSeamRawOpacity
        seamRawOpacityVel = 0
        currentBarAlpha = targetBarAlpha
        barAlphaVel = 0
        currentCornerAlpha = targetCornerAlpha
        cornerAlphaVel = 0
    }

    private func needsSpringAnimation() -> Bool {
        if abs(targetBarAlpha - currentBarAlpha) >= 0.002 || abs(barAlphaVel) >= 0.01 { return true }
        if abs(targetCornerAlpha - currentCornerAlpha) >= 0.002 || abs(cornerAlphaVel) >= 0.01 { return true }
        if abs(targetTopOpacity - currentTopOpacity) >= 0.002 || abs(topOpacityVel) >= 0.01 { return true }
        if abs(targetSeamRawOpacity - currentSeamRawOpacity) >= 0.002 || abs(seamRawOpacityVel) >= 0.01 { return true }

        let count = ColorSampler.profileStopCount
        for i in 0..<count {
            let db = targetBarOKLab[i] - currentBarOKLab[i]
            let vb = barOKLabVel[i]
            if max(abs(db.x), max(abs(db.y), abs(db.z))) >= 0.0012
                || max(abs(vb.x), max(abs(vb.y), abs(vb.z))) >= 0.004
            {
                return true
            }
            let dc = targetCornerOKLab[i] - currentCornerOKLab[i]
            let vc = cornerOKLabVel[i]
            if max(abs(dc.x), max(abs(dc.y), abs(dc.z))) >= 0.0012
                || max(abs(vc.x), max(abs(vc.y), abs(vc.z))) >= 0.004
            {
                return true
            }
        }
        return false
    }

    /// Analytical closed-form critically-damped 2nd-order spring (zeta = 1.0, C1 continuous velocity, zero overshoot).
    @inline(__always)
    private static func advanceSpringScalar(
        _ value: inout Float,
        velocity: inout Float,
        target: Float,
        omega: Float,
        dt: Float
    ) -> (Float, Float) {
        let d = value - target
        let c2 = velocity + omega * d
        let decay = exp(-omega * dt)
        let newD = (d + c2 * dt) * decay
        let newV = (velocity - omega * c2 * dt) * decay
        value = target + newD
        velocity = newV
        return (abs(newD), abs(newV))
    }

    @inline(__always)
    private static func advanceSpringLab(
        _ value: inout SIMD4<Float>,
        velocity: inout SIMD4<Float>,
        target: SIMD4<Float>,
        omega: Float,
        dt: Float
    ) -> (Float, Float) {
        let d = value - target
        let c2 = velocity + omega * d
        let decay = exp(-omega * dt)
        let newD = (d + c2 * dt) * decay
        let newV = (velocity - omega * c2 * dt) * decay
        value = SIMD4<Float>(target.x + newD.x, target.y + newD.y, target.z + newD.z, 0)
        velocity = SIMD4<Float>(newV.x, newV.y, newV.z, 0)
        return (
            max(abs(newD.x), max(abs(newD.y), abs(newD.z))),
            max(abs(newV.x), max(abs(newV.y), abs(newV.z)))
        )
    }

    fileprivate func handleMetalDisplayLinkUpdate(_ update: CAMetalDisplayLink.Update) {
        let now = update.targetTimestamp
        let rawDt = (lastDisplayLinkTimestamp > 0) ? (now - lastDisplayLinkTimestamp) : (1.0 / 60.0)
        lastDisplayLinkTimestamp = now
        let dt = Float(max(1.0 / 240.0, min(1.0 / 20.0, rawDt)))

        var maxOKLabDiff: Float = 0
        var maxOKLabVel: Float = 0

        if currentVisible {
            let count = ColorSampler.profileStopCount
            let cOmega = colorSpringOmega
            for i in 0..<count {
                let (bd, bv) = Self.advanceSpringLab(&currentBarOKLab[i], velocity: &barOKLabVel[i], target: targetBarOKLab[i], omega: cOmega, dt: dt)
                if bd > maxOKLabDiff { maxOKLabDiff = bd }
                if bv > maxOKLabVel { maxOKLabVel = bv }

                let (cd, cv) = Self.advanceSpringLab(&currentCornerOKLab[i], velocity: &cornerOKLabVel[i], target: targetCornerOKLab[i], omega: cOmega, dt: dt)
                if cd > maxOKLabDiff { maxOKLabDiff = cd }
                if cv > maxOKLabVel { maxOKLabVel = cv }
            }
        }

        let (opD, opV) = Self.advanceSpringScalar(&currentTopOpacity, velocity: &topOpacityVel, target: targetTopOpacity, omega: colorSpringOmega, dt: dt)
        let (srD, srV) = Self.advanceSpringScalar(&currentSeamRawOpacity, velocity: &seamRawOpacityVel, target: targetSeamRawOpacity, omega: colorSpringOmega, dt: dt)
        let (baD, baV) = Self.advanceSpringScalar(&currentBarAlpha, velocity: &barAlphaVel, target: targetBarAlpha, omega: fadeSpringOmega, dt: dt)
        let (caD, caV) = Self.advanceSpringScalar(&currentCornerAlpha, velocity: &cornerAlphaVel, target: targetCornerAlpha, omega: fadeSpringOmega, dt: dt)

        let scalarDiff = max(max(opD, srD), max(baD, caD))
        let scalarVel = max(max(opV, srV), max(baV, caV))

        let converged = (maxOKLabDiff < 0.0012)
            && (maxOKLabVel < 0.004)
            && (scalarDiff < 0.002)
            && (scalarVel < 0.01)

        if converged {
            if currentVisible {
                snapAllTargetsAndZeroVelocities()
            } else {
                currentBarAlpha = 0.0
                barAlphaVel = 0.0
                currentCornerAlpha = 0.0
                cornerAlphaVel = 0.0
            }
        }

        render(into: update.drawable)

        if converged {
            metalDisplayLink?.isPaused = true
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.needsSpringAnimation() else { return }
                self.stopMetalDisplayLink()
            }
        }
    }

    private func renderImmediateFrame() {
        _ = syncMetalLayerDrawableSize()
        guard let drawable = metalLayer.nextDrawable() else { return }
        render(into: drawable)
    }

    private func render(into drawable: CAMetalDrawable) {
        guard drawable.texture.width > 0, drawable.texture.height > 0,
              let ctx = MetalOverlayContext.shared,
              let commandBuffer = ctx.commandQueue.makeCommandBuffer()
        else {
            return
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return
        }

        let barA = max(0, min(1, currentBarAlpha))
        let cornerA = max(0, min(1, currentCornerAlpha))
        if barA > 0.0005 || cornerA > 0.0005 {
            let width = Float(max(1.0, bounds.width))
            let height = Float(max(1.0, bounds.height))
            let barH = Float(max(1.0, activeMenuBarHeight))
            let barY = max(0.0, height - barH)
            let seamH = min(Float(activeCornerOverlap), barY)
            let scale = Float(max(1.0, metalLayer.contentsScale))

            var uniforms = TopUniforms(
                viewSize: SIMD2<Float>(width, height),
                menuBarHeight: barH,
                barY: barY,
                seamHeight: seamH,
                backingScale: scale,
                topOpacity: max(0, min(1, currentTopOpacity)),
                seamRawOpacity: max(0, min(1, currentSeamRawOpacity)),
                barAlpha: barA,
                cornerAlpha: cornerA,
                rawSpanCount: rawSpanCount,
                mergedSpanCount: mergedSpanCount
            )

            encoder.setRenderPipelineState(ctx.pipelineState)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<TopUniforms>.stride, index: 0)
            currentBarOKLab.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    encoder.setFragmentBytes(base, length: ptr.count, index: 1)
                }
            }
            currentCornerOKLab.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    encoder.setFragmentBytes(base, length: ptr.count, index: 2)
                }
            }
            rawSpansBuffer.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    encoder.setFragmentBytes(base, length: ptr.count, index: 3)
                }
            }
            mergedSpansBuffer.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    encoder.setFragmentBytes(base, length: ptr.count, index: 4)
                }
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    @inline(__always)
    private static func p3ToLinearComponent(_ c: Float) -> Float {
        let x = max(0.0, min(1.0, c))
        return (x <= 0.04045) ? (x / 12.92) : powf((x + 0.055) / 1.055, 2.4)
    }

    /// Exact Display P3 (gamma-encoded) -> OKLab conversion (no sRGB gamut clipping; < 3e-7 float32 round-trip error).
    @inline(__always)
    private static func displayP3ToOKLab(_ rgb: SIMD3<Float>) -> SIMD4<Float> {
        let r = p3ToLinearComponent(rgb.x)
        let g = p3ToLinearComponent(rgb.y)
        let b = p3ToLinearComponent(rgb.z)

        let l = 0.4813798544 * r + 0.4621183697 * g + 0.0565017758 * b
        let m = 0.2288319449 * r + 0.6532168128 * g + 0.1179512422 * b
        let s = 0.0839457557 * r + 0.2241652689 * g + 0.6918889754 * b

        let l_ = cbrtf(max(0.0, l))
        let m_ = cbrtf(max(0.0, m))
        let s_ = cbrtf(max(0.0, s))

        let L =  0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let A =  1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let B =  0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        return SIMD4<Float>(L, A, B, 0)
    }

    private static func displayP3StopsToOKLab(_ stops: [SIMD3<Float>], into out: inout [SIMD4<Float>]) {
        let count = ColorSampler.profileStopCount
        if out.count != count {
            out = Array(repeating: .zero, count: count)
        }
        guard !stops.isEmpty else {
            for i in 0..<count { out[i] = .zero }
            return
        }
        if stops.count == count {
            for i in 0..<count {
                out[i] = displayP3ToOKLab(stops[i])
            }
        } else {
            let lastIdx = stops.count - 1
            for i in 0..<count {
                let srcIdx = min(lastIdx, (i * lastIdx) / max(1, count - 1))
                out[i] = displayP3ToOKLab(stops[srcIdx])
            }
        }
    }

    func updateBottom(
        seamSpans: [ClosedRange<CGFloat>],
        color: CGColor,
        visible: Bool,
        fadeDuration: CFTimeInterval? = nil
    ) {
        guard isBottomStrip else { return }

        let key = BottomRenderKey(
            visible: visible,
            seamSpans: visible ? seamSpans.map(SpanKey.init) : [],
            colorKey: visible ? ColorSampler.quantizedColorKey(color) : 0
        )
        if key == lastBottomKey {
            return
        }
        lastBottomKey = key

        let width = bounds.width
        let height = bounds.height
        let path = CGMutablePath()
        if visible {
            for span in seamSpans {
                let x0 = max(0, min(width, span.lowerBound))
                let x1 = max(x0, min(width, span.upperBound))
                if x1 - x0 > 4 {
                    path.addRect(CGRect(x: x0, y: 0, width: x1 - x0, height: height))
                }
            }
        }

        let targetColor = visible ? color : (currentBottomColor.copy(alpha: 0) ?? CGColor(gray: 0, alpha: 0))
        let colorChanged = (targetColor != currentBottomColor) || (visible != currentVisible)

        bottomFillLayer.frame = bounds
        bottomFillLayer.path = path

        if colorChanged {
            let duration = fadeDuration ?? (visible ? 0.20 : 0.10)
            if duration > 0 {
                let anim = CABasicAnimation(keyPath: "fillColor")
                anim.fromValue = bottomFillLayer.presentation()?.fillColor ?? currentBottomColor
                anim.toValue = targetColor
                anim.duration = duration
                anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                bottomFillLayer.add(anim, forKey: "fillColor")
            } else {
                bottomFillLayer.removeAnimation(forKey: "fillColor")
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bottomFillLayer.fillColor = targetColor
            CATransaction.commit()

            currentBottomColor = targetColor
            currentVisible = visible
        }
    }

    /// Merges overlapping or closely tiled horizontal window spans (e.g. Split View with <= 28pt gap).
    static func mergedSpans(
        _ spans: [ClosedRange<CGFloat>],
        width: CGFloat,
        mergeGap: CGFloat = 28.0
    ) -> [ClosedRange<CGFloat>] {
        guard width > 0 else { return [] }
        let clamped = spans.compactMap { span -> ClosedRange<CGFloat>? in
            let x0 = max(0, min(width, span.lowerBound))
            let x1 = max(x0, min(width, span.upperBound))
            return (x1 - x0 > 4) ? (x0...x1) : nil
        }.sorted { $0.lowerBound < $1.lowerBound }

        guard !clamped.isEmpty else { return [] }
        var merged: [ClosedRange<CGFloat>] = [clamped[0]]
        for span in clamped.dropFirst() {
            let last = merged[merged.count - 1]
            if span.lowerBound <= last.upperBound + mergeGap {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    /// Computes horizontal feathered alpha stops for non-maximized windows so empty desktop
    /// wallpaper outside active window spans remains untouched. Returns `nil` when spans cover
    /// the full display width (including Split View tiled pairs).
    static func horizontalMaskStops(
        for spans: [ClosedRange<CGFloat>],
        width: CGFloat,
        edgeSnap: CGFloat = 12.0,
        featherPt: CGFloat = 28.0
    ) -> (locations: [NSNumber], alphas: [CGFloat])? {
        guard width > 0 else { return nil }
        let merged = mergedSpans(spans, width: width)
        guard !merged.isEmpty else { return nil }

        if merged.count == 1,
           merged[0].lowerBound <= edgeSnap,
           merged[0].upperBound >= width - edgeSnap
        {
            return nil
        }

        var stops: [(Double, CGFloat)] = []
        stops.reserveCapacity(merged.count * 4 + 2)

        for (idx, span) in merged.enumerated() {
            let leftTouchesEdge = (span.lowerBound <= edgeSnap)
            let rightTouchesEdge = (span.upperBound >= width - edgeSnap)

            let prevRight = (idx > 0) ? merged[idx - 1].upperBound : 0
            let nextLeft = (idx + 1 < merged.count) ? merged[idx + 1].lowerBound : width

            if leftTouchesEdge {
                if stops.isEmpty {
                    stops.append((0.0, 1.0))
                }
            } else {
                let availLeft = (idx > 0) ? max(0, (span.lowerBound - prevRight) * 0.45) : span.lowerBound
                let fLeft = min(featherPt, availLeft)
                let fadeStart = Double(max(0, span.lowerBound - fLeft) / width)
                let solidStart = Double(span.lowerBound / width)
                if stops.isEmpty && fadeStart > 0.0 {
                    stops.append((0.0, 0.0))
                }
                stops.append((fadeStart, 0.0))
                stops.append((solidStart, 1.0))
            }

            if rightTouchesEdge {
                stops.append((1.0, 1.0))
            } else {
                let availRight = (idx + 1 < merged.count) ? max(0, (nextLeft - span.upperBound) * 0.45) : (width - span.upperBound)
                let fRight = min(featherPt, availRight)
                let solidEnd = Double(span.upperBound / width)
                let fadeEnd = Double(min(width, span.upperBound + fRight) / width)
                stops.append((solidEnd, 1.0))
                stops.append((fadeEnd, 0.0))
            }
        }

        if let last = stops.last, last.0 < 1.0 {
            stops.append((1.0, last.1))
        }

        // Guarantee monotonic non-decreasing locations within 0...1.
        var clampedLocs: [NSNumber] = []
        var alphas: [CGFloat] = []
        clampedLocs.reserveCapacity(stops.count)
        alphas.reserveCapacity(stops.count)
        var prevLoc = 0.0
        for (rawLoc, alpha) in stops {
            let loc = max(prevLoc, min(1.0, rawLoc))
            prevLoc = loc
            clampedLocs.append(NSNumber(value: loc))
            alphas.append(alpha)
        }
        return (clampedLocs, alphas)
    }

    private static func lockStandardDynamicRange(_ layer: CALayer) {
        if #available(macOS 26.0, *) {
            layer.preferredDynamicRange = .standard
        }
    }

    private static let disabledLayerActions: [String: CAAction] = [
        "path": NSNull(),
        "bounds": NSNull(),
        "position": NSNull(),
        "colors": NSNull(),
        "locations": NSNull(),
        "hidden": NSNull(),
        "opacity": NSNull(),
        "mask": NSNull(),
    ]
}

struct ScreenGeometry {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    let cgFrame: CGRect
    let menuBarHeight: CGFloat
    let bottomDockInset: CGFloat

    static func allScreens() -> [ScreenGeometry] {
        let screens = NSScreen.screens
        guard let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first else {
            return []
        }
        let primaryHeight = primary.frame.height

        return screens.compactMap { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let displayID = CGDirectDisplayID(num.uint32Value)
            let f = screen.frame
            let cgY = primaryHeight - f.maxY
            let cgFrame = CGRect(x: f.minX, y: cgY, width: f.width, height: f.height)

            let visibleTopInset = max(0, f.maxY - screen.visibleFrame.maxY)
            let safeTopInset = screen.safeAreaInsets.top
            let hasSpaceMenuBar = NSScreen.screensHaveSeparateSpaces || (screen == primary)
            let rawMenuBarHeight = hasSpaceMenuBar ? max(visibleTopInset, safeTopInset) : 0
            // When both visibleTopInset and safeTopInset are < 18pt, either macOS menu-bar
            // auto-hide is enabled on a non-notched display or this secondary display has no
            // menu bar (separate Spaces = OFF). Never force a phantom 24pt overlay strip.
            let menuBarHeight: CGFloat = (rawMenuBarHeight >= 18) ? ceil(rawMenuBarHeight) : 0
            let bottomDockInset = max(0, screen.visibleFrame.minY - f.minY)
            return ScreenGeometry(
                screen: screen,
                displayID: displayID,
                cgFrame: cgFrame,
                menuBarHeight: menuBarHeight,
                bottomDockInset: ceil(bottomDockInset)
            )
        }
    }
}
