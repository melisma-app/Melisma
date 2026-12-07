import AppKit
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

final class MelismaBackingView: NSView {
    private static let fixedStopLocations: [NSNumber] = (0..<ColorSampler.profileStopCount).map {
        NSNumber(value: Double($0) / Double(ColorSampler.profileStopCount - 1))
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

    private let menuBarHeight: CGFloat
    private let isBottomStrip: Bool

    // Pure CALayer architecture (zero CABackdropLayer):
    // 1. Opaque 64-stop smooth under-corner backing (y = 0 .. barY + 1), masked to seamSpans.
    private let cornerLayer = CAGradientLayer()
    private let cornerMaskLayer = CAShapeLayer()

    // 2. Menu bar container hierarchy:
    //    - menuBarSpanContainerLayer: optional horizontal feathered span mask for non-maximized windows
    //      so narrow windows never paint over exposed desktop wallpaper.
    //    - menuBarGroupLayer: shared vertical alpha mask (topOpacity), wrapping a two-layer Liquid Glass stack:
    //      a) rawMenuBarLayer (bottom): 64-stop Stage-1 true original app color flowing seamlessly from
    //         `cornerLayer` and the foreground window's top edge (zero seam step).
    //      b) scrimMenuBarLayer (top): 64-stop Stage-2 calm & contrast-protected legibility veil masked
    //         vertically from alpha=0.0 at the bottom seam (y=0) to alpha=0.98..1.0 behind menu glyphs.
    private let menuBarSpanContainerLayer = CALayer()
    private let menuBarHorizontalMask = CAGradientLayer()
    private let menuBarGroupLayer = CALayer()
    private let rawMenuBarLayer = CAGradientLayer()
    private let scrimMenuBarLayer = CAGradientLayer()
    private let scrimVeilMaskLayer = CAGradientLayer()
    private let menuBarAlphaMask = CAGradientLayer()

    // Bottom-strip architecture (clean layer = -1 OLED black mask).
    private let bottomFillLayer = CAShapeLayer()

    private final class DisplayLinkProxy: NSObject {
        weak var owner: MelismaBackingView?

        init(owner: MelismaBackingView) {
            self.owner = owner
        }

        @objc func tick(_ link: CADisplayLink) {
            owner?.handleColorDisplayLinkTick(link)
        }
    }

    private var lastTopKey: TopRenderKey?
    private var lastBottomKey: BottomRenderKey?
    private var currentVisible: Bool = false
    private var currentBottomColor: CGColor = CGColor(gray: 0, alpha: 0)

    // On-demand 60/120Hz DisplayLink state for silky continuous interpolation of all 64 stops,
    // top opacity, and seamRaw opacity (0% CPU when converged).
    private var colorDisplayLink: CADisplayLink?
    private var lastDisplayLinkTimestamp: CFTimeInterval = 0
    private var activeColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    private var currentBarRGB: [SIMD3<Double>] = []
    private var targetBarRGB: [SIMD3<Double>] = []
    private var currentCornerRGB: [SIMD3<Double>] = []
    private var targetCornerRGB: [SIMD3<Double>] = []
    private var currentTopOpacity: Double = 0.90
    private var targetTopOpacity: Double = 0.90
    private var currentSeamRawOpacity: Double = 0.0
    private var targetSeamRawOpacity: Double = 0.0
    private var activeTransitionDuration: CFTimeInterval = 0.36

    init(frame frameRect: NSRect, menuBarHeight: CGFloat, isBottomStrip: Bool = false) {
        self.menuBarHeight = menuBarHeight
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
        colorDisplayLink?.invalidate()
        colorDisplayLink = nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        let width = bounds.width
        let height = bounds.height
        let barY = max(0, height - menuBarHeight)

        // 1. Under-corner smooth 64-stop opaque layer (fixed 64 locations set once at init).
        cornerLayer.frame = CGRect(x: 0, y: 0, width: width, height: barY + 1)
        cornerLayer.startPoint = CGPoint(x: 0, y: 0.5)
        cornerLayer.endPoint = CGPoint(x: 1, y: 0.5)
        cornerLayer.locations = Self.fixedStopLocations
        cornerLayer.opacity = 0
        cornerLayer.actions = Self.disabledLayerActions
        Self.lockStandardDynamicRange(cornerLayer)

        cornerMaskLayer.frame = cornerLayer.bounds
        cornerMaskLayer.fillColor = CGColor(gray: 1, alpha: 1)
        cornerMaskLayer.actions = Self.disabledLayerActions
        cornerLayer.mask = cornerMaskLayer
        layer?.addSublayer(cornerLayer)

        // 2. Menu bar span container + group container + 64-stop horizontal layers (fixed 64 locations set once at init).
        menuBarSpanContainerLayer.frame = CGRect(x: 0, y: barY, width: width, height: menuBarHeight)
        menuBarSpanContainerLayer.actions = Self.disabledLayerActions
        Self.lockStandardDynamicRange(menuBarSpanContainerLayer)

        menuBarHorizontalMask.frame = menuBarSpanContainerLayer.bounds
        menuBarHorizontalMask.startPoint = CGPoint(x: 0.0, y: 0.5)
        menuBarHorizontalMask.endPoint = CGPoint(x: 1.0, y: 0.5)
        menuBarHorizontalMask.actions = Self.disabledLayerActions

        menuBarGroupLayer.frame = menuBarSpanContainerLayer.bounds
        menuBarGroupLayer.opacity = 0
        menuBarGroupLayer.actions = Self.disabledLayerActions
        Self.lockStandardDynamicRange(menuBarGroupLayer)

        rawMenuBarLayer.frame = menuBarGroupLayer.bounds
        rawMenuBarLayer.startPoint = CGPoint(x: 0, y: 0.5)
        rawMenuBarLayer.endPoint = CGPoint(x: 1, y: 0.5)
        rawMenuBarLayer.locations = Self.fixedStopLocations
        rawMenuBarLayer.opacity = 1
        rawMenuBarLayer.actions = Self.disabledLayerActions
        Self.lockStandardDynamicRange(rawMenuBarLayer)

        scrimMenuBarLayer.frame = menuBarGroupLayer.bounds
        scrimMenuBarLayer.startPoint = CGPoint(x: 0, y: 0.5)
        scrimMenuBarLayer.endPoint = CGPoint(x: 1, y: 0.5)
        scrimMenuBarLayer.locations = Self.fixedStopLocations
        scrimMenuBarLayer.opacity = 1
        scrimMenuBarLayer.isHidden = true
        scrimMenuBarLayer.actions = Self.disabledLayerActions
        Self.lockStandardDynamicRange(scrimMenuBarLayer)

        // Two-layer Liquid Glass legibility veil: 0.00 right at the window seam (y=0) so the raw app
        // gradient flows upward uninterrupted, then rises smoothly to 0.88..1.00 across menu bar glyphs.
        scrimVeilMaskLayer.frame = scrimMenuBarLayer.bounds
        scrimVeilMaskLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        scrimVeilMaskLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        scrimVeilMaskLayer.colors = [
            CGColor(gray: 1, alpha: 0.00),
            CGColor(gray: 1, alpha: 0.48),
            CGColor(gray: 1, alpha: 0.88),
            CGColor(gray: 1, alpha: 0.98),
            CGColor(gray: 1, alpha: 1.00),
        ]
        scrimVeilMaskLayer.locations = [0.00, 0.16, 0.36, 0.60, 1.00]
        scrimVeilMaskLayer.actions = Self.disabledLayerActions
        scrimMenuBarLayer.mask = scrimVeilMaskLayer

        // Vertical alpha mask: in non-flipped AppKit CALayer coords, y=0 is bottom seam, y=1 is top bezel.
        menuBarAlphaMask.frame = menuBarGroupLayer.bounds
        menuBarAlphaMask.startPoint = CGPoint(x: 0.5, y: 0.0)
        menuBarAlphaMask.endPoint = CGPoint(x: 0.5, y: 1.0)
        menuBarAlphaMask.actions = Self.disabledLayerActions

        menuBarGroupLayer.addSublayer(rawMenuBarLayer)
        menuBarGroupLayer.addSublayer(scrimMenuBarLayer)
        menuBarSpanContainerLayer.addSublayer(menuBarGroupLayer)
        layer?.addSublayer(menuBarSpanContainerLayer)
    }

    func updateTop(
        menuBarHeight: CGFloat,
        cornerOverlap: CGFloat,
        seamSpans: [ClosedRange<CGFloat>],
        barRGB: [SIMD3<Double>] = [],
        cornerRGB: [SIMD3<Double>] = [],
        barColors: [CGColor],
        cornerColors: [CGColor],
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

        // O(1) State Diffing (64-stop >>1 quantized signatures): skip all CALayer work when unchanged.
        let key = TopRenderKey(
            visible: visible,
            topOpacityKey: topOpacityKey,
            seamRawOpacityKey: seamRawOpacityKey,
            cornerOverlap: Int(round(cornerOverlap * 2.0)),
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

        let width = bounds.width
        let barY = max(0, bounds.height - menuBarHeight)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let cornerPath = CGMutablePath()
        var hasCornerSeam = false
        if visible && cornerOverlap > 0 {
            let seamHeight = min(cornerOverlap, barY)
            for span in seamSpans {
                let x0 = max(0, min(width, span.lowerBound))
                let x1 = max(x0, min(width, span.upperBound))
                if x1 - x0 > 4 {
                    cornerPath.addRect(CGRect(x: x0, y: barY - seamHeight, width: x1 - x0, height: seamHeight + 1))
                    hasCornerSeam = true
                }
            }
        }
        cornerMaskLayer.path = cornerPath

        if visible {
            if let colorSpace {
                activeColorSpace = colorSpace
            }
            let targetBar = Self.normalizeRGB(barRGB, fallbackColors: barColors)
            let targetCorner = Self.normalizeRGB(cornerRGB, fallbackColors: cornerColors)
            let showSeamRaw = (barSignature != cornerSignature) && (clampedSeamRaw > 0.005)
            let resolvedSeamRawTarget = showSeamRaw ? Double(clampedSeamRaw) : 0.0

            if maskMenuBarToSpans,
               let hMask = Self.horizontalMaskStops(for: seamSpans, width: width)
            {
                menuBarHorizontalMask.frame = menuBarSpanContainerLayer.bounds
                menuBarHorizontalMask.locations = hMask.locations
                menuBarHorizontalMask.colors = hMask.alphas.map { CGColor(gray: 1, alpha: $0) }
                if menuBarSpanContainerLayer.mask !== menuBarHorizontalMask {
                    menuBarSpanContainerLayer.mask = menuBarHorizontalMask
                }
            } else if menuBarSpanContainerLayer.mask != nil {
                menuBarSpanContainerLayer.mask = nil
            }

            let canAnimate = wasVisible
                && colorCrossfadeDuration > 0.005
                && currentBarRGB.count == ColorSampler.profileStopCount
                && currentCornerRGB.count == ColorSampler.profileStopCount

            targetBarRGB = targetBar
            targetCornerRGB = targetCorner
            targetTopOpacity = Double(clampedOpacity)
            targetSeamRawOpacity = resolvedSeamRawTarget
            activeTransitionDuration = max(0.06, colorCrossfadeDuration)

            if canAnimate {
                startColorDisplayLinkIfNeeded()
            } else {
                stopColorDisplayLink()
                currentBarRGB = targetBar
                currentCornerRGB = targetCorner
                currentTopOpacity = Double(clampedOpacity)
                currentSeamRawOpacity = resolvedSeamRawTarget
                applyInterpolatedColorsToLayers()
            }
        } else {
            stopColorDisplayLink()
        }

        CATransaction.commit()

        let targetBarOpacity: Float = visible ? 1.0 : 0.0
        let targetCornerOpacity: Float = (visible && hasCornerSeam) ? 1.0 : 0.0
        let duration = fadeDuration ?? (visible ? 0.20 : 0.10)

        if menuBarGroupLayer.opacity != targetBarOpacity || visible != wasVisible {
            animateOpacity(of: menuBarGroupLayer, to: targetBarOpacity, duration: duration)
        }
        if cornerLayer.opacity != targetCornerOpacity {
            animateOpacity(of: cornerLayer, to: targetCornerOpacity, duration: duration)
        }

        currentVisible = visible
    }

    private func startColorDisplayLinkIfNeeded() {
        guard colorDisplayLink == nil else { return }
        let proxy = DisplayLinkProxy(owner: self)
        let link = self.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        lastDisplayLinkTimestamp = 0
        link.add(to: .main, forMode: .common)
        colorDisplayLink = link
    }

    private func stopColorDisplayLink() {
        colorDisplayLink?.invalidate()
        colorDisplayLink = nil
        lastDisplayLinkTimestamp = 0
    }

    fileprivate func handleColorDisplayLinkTick(_ link: CADisplayLink) {
        let count = ColorSampler.profileStopCount
        guard currentVisible,
              currentBarRGB.count == count,
              targetBarRGB.count == count,
              currentCornerRGB.count == count,
              targetCornerRGB.count == count
        else {
            stopColorDisplayLink()
            return
        }

        let now = link.timestamp
        let rawDt = (lastDisplayLinkTimestamp > 0) ? (now - lastDisplayLinkTimestamp) : (1.0 / 60.0)
        lastDisplayLinkTimestamp = now
        let dt = max(1.0 / 240.0, min(0.05, rawDt))

        // Framerate-independent exponential glide reaching ~96% within `activeTransitionDuration`.
        let tau = max(0.02, activeTransitionDuration / 3.2)
        let alpha = 1.0 - exp(-dt / tau)

        var maxRGBDiff = 0.0
        for i in 0..<count {
            let cb = currentBarRGB[i]
            let tb = targetBarRGB[i]
            let nb = cb + (tb - cb) * alpha
            currentBarRGB[i] = nb
            maxRGBDiff = max(maxRGBDiff, abs(tb.x - nb.x), abs(tb.y - nb.y), abs(tb.z - nb.z))

            let cc = currentCornerRGB[i]
            let tc = targetCornerRGB[i]
            let nc = cc + (tc - cc) * alpha
            currentCornerRGB[i] = nc
            maxRGBDiff = max(maxRGBDiff, abs(tc.x - nc.x), abs(tc.y - nc.y), abs(tc.z - nc.z))
        }

        currentTopOpacity += (targetTopOpacity - currentTopOpacity) * alpha
        currentSeamRawOpacity += (targetSeamRawOpacity - currentSeamRawOpacity) * alpha

        let opDiff = abs(targetTopOpacity - currentTopOpacity)
        let seamDiff = abs(targetSeamRawOpacity - currentSeamRawOpacity)
        let converged = (maxRGBDiff < 0.75 / 255.0) && (opDiff < 0.002) && (seamDiff < 0.002)
        if converged {
            currentBarRGB = targetBarRGB
            currentCornerRGB = targetCornerRGB
            currentTopOpacity = targetTopOpacity
            currentSeamRawOpacity = targetSeamRawOpacity
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyInterpolatedColorsToLayers()
        CATransaction.commit()

        if converged {
            stopColorDisplayLink()
        }
    }

    private func applyInterpolatedColorsToLayers() {
        let count = ColorSampler.profileStopCount
        guard currentBarRGB.count == count, currentCornerRGB.count == count else { return }

        var barCG: [CGColor] = []
        var cornerCG: [CGColor] = []
        barCG.reserveCapacity(count)
        cornerCG.reserveCapacity(count)
        let cs = activeColorSpace
        let fallback = CGColor(gray: 0, alpha: 1)

        for i in 0..<count {
            let b = currentBarRGB[i]
            barCG.append(
                CGColor(
                    colorSpace: cs,
                    components: [CGFloat(max(0, min(1, b.x))), CGFloat(max(0, min(1, b.y))), CGFloat(max(0, min(1, b.z))), 1.0]
                ) ?? fallback
            )
            let c = currentCornerRGB[i]
            cornerCG.append(
                CGColor(
                    colorSpace: cs,
                    components: [CGFloat(max(0, min(1, c.x))), CGFloat(max(0, min(1, c.y))), CGFloat(max(0, min(1, c.z))), 1.0]
                ) ?? fallback
            )
        }

        rawMenuBarLayer.removeAnimation(forKey: "colors")
        cornerLayer.removeAnimation(forKey: "colors")
        scrimMenuBarLayer.removeAnimation(forKey: "colors")

        cornerLayer.colors = cornerCG
        rawMenuBarLayer.colors = cornerCG
        scrimMenuBarLayer.colors = barCG

        let scrimOp = max(0.0, min(1.0, currentSeamRawOpacity))
        scrimMenuBarLayer.opacity = Float(scrimOp)
        scrimMenuBarLayer.isHidden = (scrimOp <= 0.003)

        let topOp = max(0.0, min(1.0, currentTopOpacity))
        if topOp >= 0.998 && targetTopOpacity >= 0.995 {
            if menuBarGroupLayer.mask != nil {
                menuBarGroupLayer.mask = nil
            }
        } else {
            let midAlpha = 1.0 - (1.0 - topOp) * 0.25
            menuBarAlphaMask.colors = [
                CGColor(gray: 1, alpha: 1.00),
                CGColor(gray: 1, alpha: CGFloat(midAlpha)),
                CGColor(gray: 1, alpha: CGFloat(topOp)),
            ]
            menuBarAlphaMask.locations = [0.0, 0.36, 1.0]
            if menuBarGroupLayer.mask !== menuBarAlphaMask {
                menuBarGroupLayer.mask = menuBarAlphaMask
            }
        }
    }

    private static func normalizeRGB(_ rgb: [SIMD3<Double>], fallbackColors: [CGColor]) -> [SIMD3<Double>] {
        let target = ColorSampler.profileStopCount
        if rgb.count == target { return rgb }
        if fallbackColors.count == target {
            return fallbackColors.map { cg in
                if let comps = cg.components, !comps.isEmpty {
                    if comps.count >= 3 {
                        return SIMD3<Double>(Double(comps[0]), Double(comps[1]), Double(comps[2]))
                    }
                    let g = Double(comps[0])
                    return SIMD3<Double>(g, g, g)
                }
                return .zero
            }
        }
        return Array(repeating: .zero, count: target)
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

    private func animateOpacity(of layer: CALayer, to target: Float, duration: CFTimeInterval) {
        if duration > 0 {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = layer.presentation()?.opacity ?? layer.opacity
            anim.toValue = target
            anim.duration = duration
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(anim, forKey: "opacity")
        } else {
            layer.removeAnimation(forKey: "opacity")
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = target
        CATransaction.commit()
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
