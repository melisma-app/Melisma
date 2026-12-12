import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import os

struct TuningParameters: Equatable, Sendable {
    static let topOpacityRange: ClosedRange<Double> = 0.70...1.00
    static let horizontalSpreadRange: ClosedRange<Double> = 0.5...5.0
    static let emaFactorRange: ClosedRange<Double> = 0.15...1.00
    static let transitionDurationRange: ClosedRange<Double> = 0.08...0.60
    static let brightnessCapRange: ClosedRange<Double> = 0.36...1.00
    static let canvasAnchorRange: ClosedRange<Double> = 0.00...1.00
    static let deepDarkLumaHigh: Double = 0.15
    static let deepDarkLumaLow: Double = 0.05

    static let defaults = TuningParameters(
        topOpacity: 0.90,
        horizontalSpread: 3.0,
        emaFactor: 0.42,
        transitionDuration: 0.36,
        brightnessCap: 0.52,
        canvasAnchor: 0.20
    )

    var topOpacity: Double
    var horizontalSpread: Double
    var emaFactor: Double
    var transitionDuration: Double
    var brightnessCap: Double
    var canvasAnchor: Double

    init(
        topOpacity: Double = 0.90,
        horizontalSpread: Double = 3.0,
        emaFactor: Double = 0.42,
        transitionDuration: Double = 0.36,
        brightnessCap: Double = 0.52,
        canvasAnchor: Double = 0.20
    ) {
        self.topOpacity = Self.clamp(topOpacity, to: Self.topOpacityRange, fallback: 0.90)
        self.horizontalSpread = Self.clamp(horizontalSpread, to: Self.horizontalSpreadRange, fallback: 3.0)
        self.emaFactor = Self.clamp(emaFactor, to: Self.emaFactorRange, fallback: 0.42)
        self.transitionDuration = Self.clamp(transitionDuration, to: Self.transitionDurationRange, fallback: 0.36)
        self.brightnessCap = Self.clamp(brightnessCap, to: Self.brightnessCapRange, fallback: 0.52)
        self.canvasAnchor = Self.clamp(canvasAnchor, to: Self.canvasAnchorRange, fallback: 0.20)
    }

    func clamped() -> TuningParameters {
        TuningParameters(
            topOpacity: topOpacity,
            horizontalSpread: horizontalSpread,
            emaFactor: emaFactor,
            transitionDuration: transitionDuration,
            brightnessCap: brightnessCap,
            canvasAnchor: canvasAnchor
        )
    }

    static func clamp(
        _ value: Double,
        to range: ClosedRange<Double>,
        fallback: Double
    ) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    /// Smoothly raises topOpacity toward 1.0 to prevent wallpaper light bleed:
    /// 1) Deep-dark safety ramp across appliedLuminance (0.15 -> 0.05) even without wallpaper data.
    /// 2) Wallpaper-contrast bleed limiter bounding `(1 - alpha) * max(0, bgLuma - appliedLuma)`
    ///    within a perceptually scaled budget (`0.012 + 0.030 * appliedLuma`).
    static func effectiveTopOpacity(
        baseOpacity: Double,
        appliedLuminance: Double,
        wallpaperLuminance: Double? = nil
    ) -> Double {
        let clampedBase = clamp(baseOpacity, to: topOpacityRange, fallback: defaults.topOpacity)
        guard appliedLuminance.isFinite else { return clampedBase }

        let deepDarkOpacity: Double
        if appliedLuminance >= deepDarkLumaHigh {
            deepDarkOpacity = clampedBase
        } else if appliedLuminance <= deepDarkLumaLow {
            deepDarkOpacity = 1.0
        } else {
            let t = (deepDarkLumaHigh - appliedLuminance) / (deepDarkLumaHigh - deepDarkLumaLow)
            let smooth = t * t * (3.0 - 2.0 * t)
            deepDarkOpacity = clampedBase + (1.0 - clampedBase) * smooth
        }

        var bgContrastOpacity = clampedBase
        if let bgLuma = wallpaperLuminance, bgLuma.isFinite {
            let clampedApplied = max(0.0, min(1.0, appliedLuminance))
            let clampedBg = max(0.0, min(1.0, bgLuma))
            let delta = clampedBg - clampedApplied
            let bleedBudget = 0.012 + 0.030 * clampedApplied
            if delta > bleedBudget {
                let required = 1.0 - (bleedBudget / delta)
                bgContrastOpacity = min(1.0, max(clampedBase, required))
            }
        }

        return max(deepDarkOpacity, bgContrastOpacity)
    }

    /// Attenuates `seamRawLayer` and unifies `cornerLayer` toward `barColors` when contrast
    /// protection introduces a large luminance gap between `cornerColors` and `barColors`.
    static func seamRawOpacity(barLuminance: Double, cornerLuminance: Double) -> Double {
        guard barLuminance.isFinite, cornerLuminance.isFinite else { return 1.0 }
        let gap = abs(cornerLuminance - barLuminance)
        let lowGap = 0.04
        let highGap = 0.14
        if gap <= lowGap { return 1.0 }
        if gap >= highGap { return 0.0 }
        let t = (gap - lowGap) / (highGap - lowGap)
        let smooth = t * t * (3.0 - 2.0 * t)
        return 1.0 - smooth
    }
}

enum MenuBarGlyphPolarity: String {
    /// White menu bar icons & text (dark wallpaper / dark menu bar).
    case lightText
    /// Black menu bar icons & text (light wallpaper / bright menu bar).
    case darkText

    var label: String {
        switch self {
        case .lightText: return L("polarity.lightText")
        case .darkText: return L("polarity.darkText")
        }
    }
}

struct TopWindowCandidate {
    let windowID: CGWindowID
    let ownerPID: pid_t
    let ownerName: String
    let windowTitle: String
    let cgBounds: CGRect
}

struct VisibleWindowSegment: Hashable, Sendable {
    let windowID: CGWindowID
    let x0Bucket: Int
    let x1Bucket: Int
}

struct DisplayWindowSnapshot {
    let topWindows: [TopWindowCandidate]
    let topVisibleSegments: [VisibleWindowSegment]
    let bottomWindows: [TopWindowCandidate]
    let missionControlActive: Bool
    let overlayBlocksCapture: Bool
    let activeSystemOverlayPIDs: Set<pid_t>
}

/// Low-frequency 64-stop flat-weighted dominant canvas profile for the active window(s).
/// Anchors menu-bar luminance against zoomed images/thumbnails while preserving sidebars and Split View.
struct CanvasColorAnchor: Equatable, Sendable {
    let stops: [SIMD3<Double>]
    let confidence: Double

    func blended(toward next: CanvasColorAnchor, alpha: Double) -> CanvasColorAnchor {
        guard stops.count == next.stops.count, !stops.isEmpty else { return next }
        let a = max(0.0, min(1.0, alpha))
        let invA = 1.0 - a
        var out: [SIMD3<Double>] = []
        out.reserveCapacity(stops.count)
        for i in 0..<stops.count {
            out.append(stops[i] * invA + next.stops[i] * a)
        }
        return CanvasColorAnchor(
            stops: out,
            confidence: max(0.0, min(1.0, confidence * invA + next.confidence * a))
        )
    }

    func maxChannelDelta(to other: CanvasColorAnchor) -> Double {
        guard stops.count == other.stops.count, !stops.isEmpty else { return 1.0 }
        var maxDelta = abs(confidence - other.confidence)
        for i in 0..<stops.count {
            let d = stops[i] - other.stops[i]
            maxDelta = max(maxDelta, max(abs(d.x), max(abs(d.y), abs(d.z))))
        }
        return maxDelta
    }
}

struct SampledAppearance: Sendable {
    /// 64 evenly spaced stops (0...1) with Stage-2 calm smoothing and polarity-aware
    /// hue-preserving contrast protection (or Stage-2 unclamped stops when contrast guard is disabled).
    let barRGB: [SIMD3<Float>]
    /// 64 evenly spaced Stage-1 localized contour stops for exact seam & under-corner continuity.
    let cornerRGB: [SIMD3<Float>]
    /// Quantized (>> 1) 64-stop signatures for O(1) render-state diffing.
    let barSignature: [UInt32]
    let cornerSignature: [UInt32]
    let primaryRGB: SIMD3<Float>
    let averageLuminance: CGFloat
    let primaryHex: String
    let appliedHex: String
    let debugSummary: String
    /// Continuous 0..1 uniformity factor (1.0 = flat solid header, 0.0 = multi-tone/Split View)
    /// so transitions between solid chrome and colorful scrolling banners melt smoothly without popping.
    let solidStrength: Double

    var isUniformSolid: Bool { solidStrength >= 0.99 }

    func makePrimaryCGColor(in colorSpace: CGColorSpace) -> CGColor {
        CGColor(
            colorSpace: colorSpace,
            components: [CGFloat(primaryRGB.x), CGFloat(primaryRGB.y), CGFloat(primaryRGB.z), 1.0]
        ) ?? CGColor(gray: CGFloat(max(0, min(1, averageLuminance))), alpha: 1.0)
    }

    func maxRGBDelta(to other: SampledAppearance) -> Double {
        guard barRGB.count == other.barRGB.count,
              cornerRGB.count == other.cornerRGB.count,
              !barRGB.isEmpty
        else {
            return 1.0
        }
        var maxDelta: Float = 0.0
        for i in 0..<barRGB.count {
            let db = barRGB[i] - other.barRGB[i]
            let dc = cornerRGB[i] - other.cornerRGB[i]
            maxDelta = max(
                maxDelta,
                max(abs(db.x), max(abs(db.y), abs(db.z))),
                max(abs(dc.x), max(abs(dc.y), abs(dc.z)))
            )
        }
        return Double(maxDelta)
    }

    static func meanLuminance(of stops: [SIMD3<Float>], fallback: CGFloat) -> Double {
        guard !stops.isEmpty else { return Double(fallback) }
        var sum = 0.0
        for rgb in stops {
            sum += 0.2126 * Double(rgb.x) + 0.7152 * Double(rgb.y) + 0.0722 * Double(rgb.z)
        }
        return sum / Double(stops.count)
    }

    static func solid(
        rgb: SIMD3<Float>,
        luminance: CGFloat,
        hex: String,
        appliedHex: String? = nil,
        debugSummary: String = "64-stop solid",
        solidStrength: Double = 1.0
    ) -> SampledAppearance {
        let count = ColorSampler.profileStopCount
        let clamped = SIMD3<Float>(
            max(0, min(1, rgb.x)),
            max(0, min(1, rgb.y)),
            max(0, min(1, rgb.z))
        )
        let sig = ColorSampler.quantizedRGBKey(clamped)
        return SampledAppearance(
            barRGB: Array(repeating: clamped, count: count),
            cornerRGB: Array(repeating: clamped, count: count),
            barSignature: Array(repeating: sig, count: count),
            cornerSignature: Array(repeating: sig, count: count),
            primaryRGB: clamped,
            averageLuminance: luminance,
            primaryHex: hex,
            appliedHex: appliedHex ?? hex,
            debugSummary: debugSummary,
            solidStrength: solidStrength
        )
    }
}

enum WindowInspector {
    private struct BundleCacheEntry {
        let ownerName: String
        let bundleID: String
        let timestamp: TimeInterval
    }

    private static let pidBundleCacheLock = OSAllocatedUnfairLock(initialState: [pid_t: BundleCacheEntry]())
    private static let pidBundleCacheTTL: TimeInterval = 60.0

    private static func cachedBundleIdentifier(for pid: pid_t, ownerName: String, now: TimeInterval) -> String {
        if let cached = pidBundleCacheLock.withLock({ cache -> String? in
            guard let entry = cache[pid],
                  entry.ownerName == ownerName,
                  now - entry.timestamp < pidBundleCacheTTL
            else { return nil }
            return entry.bundleID
        }) {
            return cached
        }
        let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        pidBundleCacheLock.withLock { cache in
            if cache.count >= 256 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[pid] = BundleCacheEntry(ownerName: ownerName, bundleID: resolved, timestamp: now)
        }
        return resolved
    }

    static func fetchRawWindowList() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]]
    }

    private static func filterOccludedWindows(
        _ candidates: [TopWindowCandidate],
        screenMinX: CGFloat,
        screenWidth: CGFloat
    ) -> (windows: [TopWindowCandidate], segments: [VisibleWindowSegment]) {
        guard !candidates.isEmpty, screenWidth > 0 else { return ([], []) }

        // Collapse untitled same-PID child pane windows (e.g. Cra/Arc floating sidebar overlays
        // sitting slightly inset at y = menuBar + 5pt on top of their own wider main window)
        // when no other app's window lies between them in Z-order, so they neither push stripY
        // downward into page alerts nor artificially split a single window into multiple spans.
        var effectiveCandidates: [TopWindowCandidate] = []
        effectiveCandidates.reserveCapacity(candidates.count)
        for (idx, win) in candidates.enumerated() {
            let wx0 = max(0, win.cgBounds.minX - screenMinX)
            let wx1 = min(screenWidth, win.cgBounds.maxX - screenMinX)
            let wWidth = wx1 - wx0
            var absorbedByParent = false
            if win.windowTitle.isEmpty, idx + 1 < candidates.count {
                for nextIdx in (idx + 1)..<candidates.count {
                    let other = candidates[nextIdx]
                    let ox0 = max(0, other.cgBounds.minX - screenMinX)
                    let ox1 = min(screenWidth, other.cgBounds.maxX - screenMinX)
                    let overlapsHoriz = (ox1 > wx0 + 2.0) && (ox0 < wx1 - 2.0)
                    if other.ownerPID != win.ownerPID {
                        if overlapsHoriz { break }
                        continue
                    }
                    let oWidth = ox1 - ox0
                    if ox0 <= wx0 + 2.0,
                       ox1 >= wx1 - 2.0,
                       oWidth > wWidth + 20.0,
                       wWidth < oWidth * 0.50,
                       other.cgBounds.minY <= win.cgBounds.minY + 1.0
                    {
                        absorbedByParent = true
                        break
                    }
                }
            }
            if !absorbedByParent {
                effectiveCandidates.append(win)
            }
        }

        var covered: [ClosedRange<CGFloat>] = []
        var visibleWindows: [TopWindowCandidate] = []
        var visibleSegments: [VisibleWindowSegment] = []
        visibleWindows.reserveCapacity(effectiveCandidates.count)

        for win in effectiveCandidates {
            let x0 = max(0, win.cgBounds.minX - screenMinX)
            let x1 = min(screenWidth, win.cgBounds.maxX - screenMinX)
            guard x1 - x0 >= 8.0 else { continue }

            // Subtract already-covered frontmost horizontal intervals from [x0, x1].
            var remaining: [ClosedRange<CGFloat>] = [x0...x1]
            for cov in covered {
                var next: [ClosedRange<CGFloat>] = []
                for seg in remaining {
                    if cov.upperBound <= seg.lowerBound || cov.lowerBound >= seg.upperBound {
                        next.append(seg)
                    } else {
                        if cov.lowerBound > seg.lowerBound {
                            next.append(seg.lowerBound...cov.lowerBound)
                        }
                        if cov.upperBound < seg.upperBound {
                            next.append(cov.upperBound...seg.upperBound)
                        }
                    }
                }
                remaining = next
                if remaining.isEmpty { break }
            }

            let meaningful = remaining.filter { ($0.upperBound - $0.lowerBound) >= 8.0 }
            guard !meaningful.isEmpty else { continue }

            visibleWindows.append(win)
            for seg in meaningful {
                visibleSegments.append(
                    VisibleWindowSegment(
                        windowID: win.windowID,
                        x0Bucket: Int(round(seg.lowerBound / 8.0)),
                        x1Bucket: Int(round(seg.upperBound / 8.0))
                    )
                )
            }

            // Insert and merge [x0, x1] into sorted `covered` intervals.
            covered.append(x0...x1)
            covered.sort { $0.lowerBound < $1.lowerBound }
            var merged: [ClosedRange<CGFloat>] = [covered[0]]
            for interval in covered.dropFirst() {
                let last = merged[merged.count - 1]
                if interval.lowerBound <= last.upperBound + 2.0 {
                    merged[merged.count - 1] = last.lowerBound...max(last.upperBound, interval.upperBound)
                } else {
                    merged.append(interval)
                }
            }
            covered = merged
        }

        visibleSegments.sort {
            if $0.x0Bucket != $1.x0Bucket { return $0.x0Bucket < $1.x0Bucket }
            if $0.x1Bucket != $1.x1Bucket { return $0.x1Bucket < $1.x1Bucket }
            return $0.windowID < $1.windowID
        }
        return (visibleWindows, visibleSegments)
    }

    static func snapshot(on geom: ScreenGeometry, rawList providedRawList: [[String: Any]]? = nil) -> DisplayWindowSnapshot {
        guard let rawList = providedRawList ?? fetchRawWindowList() else {
            return DisplayWindowSnapshot(
                topWindows: [],
                topVisibleSegments: [],
                bottomWindows: [],
                missionControlActive: false,
                overlayBlocksCapture: false,
                activeSystemOverlayPIDs: []
            )
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let menuBarBottomCG = geom.cgFrame.minY + geom.menuBarHeight
        let bottomEdgeCG = geom.cgFrame.maxY - geom.bottomDockInset
        let captureBand = CGRect(x: geom.cgFrame.minX, y: menuBarBottomCG, width: geom.cgFrame.width, height: 10)
        var topResults: [TopWindowCandidate] = []
        var bottomResults: [TopWindowCandidate] = []
        var missionControlActive = false
        var overlayBlocksCapture = false
        var activeSystemOverlayPIDs: Set<pid_t> = []
        let cacheNow = ProcessInfo.processInfo.systemUptime

        for info in rawList {
            guard
                let layer = info[kCGWindowLayer as String] as? Int,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
                let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else {
                continue
            }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0

            if layer >= 21 && alpha > 0.5 && ownerName != "Window Server" {
                let fullInter = bounds.intersection(geom.cgFrame)
                if !fullInter.isEmpty {
                    let bundleID = cachedBundleIdentifier(for: pid, ownerName: ownerName, now: cacheNow)

                    let isExcludedSystemOverlay = ColorSampler.excludedOverlayBundleIDs.contains(bundleID)
                    if isExcludedSystemOverlay {
                        activeSystemOverlayPIDs.insert(pid)
                    }

                    // 1. Open menus / Control Center panels (layer >= 101) intersecting display,
                    //    skipping passive non-menu HUDs already composited out by SCContentFilter.
                    if !overlayBlocksCapture
                        && layer >= 101
                        && bounds.width >= 40 && bounds.height >= 40
                        && fullInter.width >= 40 && fullInter.height >= 40
                        && !ColorSampler.passiveHUDBundleIDs.contains(bundleID) {
                        overlayBlocksCapture = true
                    }

                    // 2. Unknown third-party floating HUD (layer >= 21, non-empty area overlap with 10pt capture band).
                    //    Ignore full-screen transparent host windows (e.g. screencaptureui, dimmers) so they
                    //    never permanently freeze Melisma.
                    let isFullScreenHost = bounds.width >= geom.cgFrame.width * 0.9 && bounds.height >= geom.cgFrame.height * 0.9
                    if !overlayBlocksCapture && !isExcludedSystemOverlay && !isFullScreenHost {
                        let captureInter = bounds.intersection(captureBand)
                        if !captureInter.isEmpty && captureInter.width >= 4 && captureInter.height >= 1 {
                            overlayBlocksCapture = true
                        }
                    }
                }
            }

            // Dock's auto-hide/visible bar lives at layer 20 with a full-screen rect, so never
            // treat layer 20 as Mission Control. Mission Control overview sits at layer 18.
            if ownerName == "Dock" && layer == 18 {
                let inter = bounds.intersection(geom.cgFrame)
                if !inter.isNull && inter.width >= geom.cgFrame.width * 0.8 {
                    missionControlActive = true
                }
            }

            guard layer == 0 else { continue }
            guard let winID = info[kCGWindowNumber as String] as? CGWindowID else { continue }

            guard alpha > 0.5 else { continue }
            guard bounds.width >= 200, bounds.height >= 120 else { continue }

            let inter = bounds.intersection(geom.cgFrame)
            guard !inter.isNull, inter.width >= min(bounds.width * 0.5, 200) else { continue }

            let windowTitle = (info[kCGWindowName as String] as? String) ?? ""
            let candidate = TopWindowCandidate(
                windowID: winID,
                ownerPID: pid,
                ownerName: ownerName.isEmpty ? "App" : ownerName,
                windowTitle: windowTitle,
                cgBounds: bounds
            )

            let deltaTop = bounds.minY - menuBarBottomCG
            if deltaTop >= -6 && deltaTop <= 10 {
                topResults.append(candidate)
            }

            let deltaBottom = bottomEdgeCG - bounds.maxY
            if deltaBottom >= -6 && deltaBottom <= 12 {
                bottomResults.append(candidate)
            }
        }

        let visibleTop = filterOccludedWindows(
            topResults,
            screenMinX: geom.cgFrame.minX,
            screenWidth: geom.cgFrame.width
        )
        let visibleBottom = filterOccludedWindows(
            bottomResults,
            screenMinX: geom.cgFrame.minX,
            screenWidth: geom.cgFrame.width
        )

        return DisplayWindowSnapshot(
            topWindows: visibleTop.windows,
            topVisibleSegments: visibleTop.segments,
            bottomWindows: visibleBottom.windows,
            missionControlActive: missionControlActive,
            overlayBlocksCapture: overlayBlocksCapture,
            activeSystemOverlayPIDs: activeSystemOverlayPIDs
        )
    }
}

actor ColorSampler {
    static let profileStopCount: Int = 64

    /// Verified macOS 27.2.1 system HUD / overlay daemons excluded directly by WindowServer
    /// in SCContentFilter so brightness/volume/Dynamic Island/Notification HUDs never taint capture.
    static let excludedOverlayBundleIDs: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.MenuBarAgent",
        "com.apple.notificationcenterui",
        "com.apple.OSDUIHelper",
        "com.apple.TextInputSwitcher",
        "com.apple.TextInputMenuAgent",
        "com.apple.TextInputUI.xpc.CursorUIViewService",
        "com.apple.UserNotificationCenter",
        "com.apple.campo",
        "com.apple.CampoRemoteService",
        "com.apple.Siri",
        "com.apple.Spotlight",
        "com.apple.systemuiserver",
        "com.apple.AccessibilityVisualsAgent",
        "com.apple.screencaptureui",
        "com.apple.dock",
    ]

    /// Passive non-menu HUDs already composited out by SCContentFilter (don't freeze scroll sync).
    static let passiveHUDBundleIDs: Set<String> = [
        "com.apple.notificationcenterui",
        "com.apple.OSDUIHelper",
        "com.apple.TextInputSwitcher",
        "com.apple.TextInputUI.xpc.CursorUIViewService",
        "com.apple.UserNotificationCenter",
        "com.apple.screencaptureui",
    ]

    private struct CachedFilter {
        let filter: SCContentFilter
        let excludedPIDs: Set<pid_t>
        let attemptedPIDs: Set<pid_t>
        let refreshedAt: TimeInterval
    }

    private var filterCache: [CGDirectDisplayID: CachedFilter] = [:]

    /// Reusable per-frame scratch buffers owned exclusively by this actor (zero locks, zero per-frame heap churn).
    /// `LiveColorStream` owns its own private `AnalysisScratch` strictly on `streamQueue`.
    struct AnalysisScratch {
        // analyzePixelBuffer per-column buffers
        var rowWeights: [Float] = []
        var colR: [Float] = []
        var colG: [Float] = []
        var colB: [Float] = []
        var colValid: [Bool] = []
        var colOwner: [Int] = []
        var colIsInterior: [Bool] = []
        var leftValid: [Int] = []
        var rightValid: [Int] = []

        // analyzePixelBuffer 64-stop buffers
        var binR: [Float] = []
        var binG: [Float] = []
        var binB: [Float] = []
        var sortedScratch: [Float] = []
        var binLumas: [Float] = []
        var stage1R: [Float] = []
        var stage1G: [Float] = []
        var stage1B: [Float] = []
        var stage2R: [Float] = []
        var stage2G: [Float] = []
        var stage2B: [Float] = []
        var gaussianKernel: [Float] = []

        // analyzeWallpaperBand scratch
        var colLumas: [Double] = []

        // analyzeCanvasBuffer scratch
        var pR: [Double] = []
        var pG: [Double] = []
        var pB: [Double] = []
        var pValid: [Bool] = []
        var flatW: [Double] = []
        var canvasColOwner: [Int] = []
        var colAnchorR: [Double] = []
        var colAnchorG: [Double] = []
        var colAnchorB: [Double] = []
        var colAssigned: [Bool] = []
        var histW: [Double] = []
        var histRawW: [Double] = []
        var histR: [Double] = []
        var histG: [Double] = []
        var histB: [Double] = []
        var touchedBins: [Int] = []
        var localR: [Double] = []
        var localG: [Double] = []
        var localB: [Double] = []
        var smoothDoubleOut: [Double] = []
        var gaussianKernelDouble: [Double] = []
        var colBins: [Int: (w: Double, r: Double, g: Double, b: Double)] = [:]

        init() {}

        static func resize<T>(_ array: inout [T], to count: Int, filling value: T) {
            if array.count == count {
                for i in 0..<count { array[i] = value }
            } else {
                array.removeAll(keepingCapacity: true)
                if array.capacity < count {
                    array.reserveCapacity(count)
                }
                for _ in 0..<count { array.append(value) }
            }
        }

        static func resizeUninitialized<T>(_ array: inout [T], to count: Int, default value: T) {
            if array.count < count {
                if array.capacity < count {
                    array.reserveCapacity(count)
                }
                for _ in array.count..<count { array.append(value) }
            } else if array.count > count {
                array.removeLast(array.count - count)
            }
        }
    }

    private var analysisScratch = AnalysisScratch()
    /// Kept separate from `analysisScratch` so `withUnsafeBufferPointer` never overlaps `&analysisScratch`.
    private var fallbackDrawBuf: [UInt8] = []
    private var canvasDownsampleBuf: [UInt8] = []

    func invalidateFilters() {
        filterCache.removeAll()
    }

    private func getOrBuildFilter(
        for displayID: CGDirectDisplayID,
        activeOverlayPIDs: Set<pid_t>
    ) async throws -> SCContentFilter? {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = filterCache[displayID] {
            if activeOverlayPIDs.isSubset(of: cached.excludedPIDs) {
                return cached.filter
            }
            // Prevent XPC overlay processes absent from SCShareableContent.applications from
            // busting the filter cache and waking replayd/WindowServer on every single capture.
            if activeOverlayPIDs.isSubset(of: cached.attemptedPIDs) && (now - cached.refreshedAt < 30.0) {
                return cached.filter
            }
        }
        // Use onScreenWindowsOnly: false so idle HUD daemons (ControlCenter, NotificationCenter,
        // OSDUIHelper, TextInputSwitcher, Spotlight) are excluded even before their first HUD appears.
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
            return nil
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter {
            $0.processID == myPID
                || Self.excludedOverlayBundleIDs.contains($0.bundleIdentifier)
                || activeOverlayPIDs.contains($0.processID)
        }
        let filter = SCContentFilter(
            display: scDisplay,
            excludingApplications: excludedApps,
            exceptingWindows: []
        )
        let excludedPIDs = Set(excludedApps.map(\.processID))
        filterCache[displayID] = CachedFilter(
            filter: filter,
            excludedPIDs: excludedPIDs,
            attemptedPIDs: excludedPIDs.union(activeOverlayPIDs),
            refreshedAt: now
        )

        #if DEBUG
        let diagLines = excludedApps
            .map { "\($0.bundleIdentifier) (pid=\($0.processID))" }
            .sorted()
            .joined(separator: "\n") + "\n"
        try? diagLines.write(toFile: "/tmp/melisma_excluded.txt", atomically: true, encoding: .utf8)
        #endif

        return filter
    }

    private func capturePixelBuffer(
        displayID: CGDirectDisplayID,
        configuration: SCStreamConfiguration,
        activeOverlayPIDs: Set<pid_t> = []
    ) async -> CVPixelBuffer? {
        do {
            guard let filter = try await getOrBuildFilter(for: displayID, activeOverlayPIDs: activeOverlayPIDs) else {
                return nil
            }
            do {
                let sampleBuffer = try await SCScreenshotManager.captureSampleBuffer(
                    contentFilter: filter,
                    configuration: configuration
                )
                guard CMSampleBufferIsValid(sampleBuffer) else { return nil }
                return CMSampleBufferGetImageBuffer(sampleBuffer)
            } catch {
                filterCache.removeValue(forKey: displayID)
                guard let freshFilter = try await getOrBuildFilter(for: displayID, activeOverlayPIDs: activeOverlayPIDs) else {
                    return nil
                }
                let sampleBuffer = try await SCScreenshotManager.captureSampleBuffer(
                    contentFilter: freshFilter,
                    configuration: configuration
                )
                guard CMSampleBufferIsValid(sampleBuffer) else { return nil }
                return CMSampleBufferGetImageBuffer(sampleBuffer)
            }
        } catch {
            filterCache.removeValue(forKey: displayID)
            return nil
        }
    }

    private func captureImage(
        displayID: CGDirectDisplayID,
        configuration: SCStreamConfiguration,
        activeOverlayPIDs: Set<pid_t> = []
    ) async -> CGImage? {
        do {
            guard let filter = try await getOrBuildFilter(for: displayID, activeOverlayPIDs: activeOverlayPIDs) else {
                return nil
            }
            do {
                return try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: configuration
                )
            } catch {
                filterCache.removeValue(forKey: displayID)
                guard let freshFilter = try await getOrBuildFilter(for: displayID, activeOverlayPIDs: activeOverlayPIDs) else {
                    return nil
                }
                return try await SCScreenshotManager.captureImage(
                    contentFilter: freshFilter,
                    configuration: configuration
                )
            }
        } catch {
            filterCache.removeValue(forKey: displayID)
            return nil
        }
    }

    /// Zero-copy `SCScreenshotManager.captureSampleBuffer` path locking `CVPixelBuffer` directly
    /// (zero `CGImage`, zero `CGContext.draw`, zero intermediate RGBA allocation), with automatic
    /// fallback to `captureImage` + `CGContext.draw` into reusable `fallbackDrawBuf`.
    private func withCapturedBuffer<Result>(
        displayID: CGDirectDisplayID,
        configuration: SCStreamConfiguration,
        targetColorSpace: CGColorSpace,
        activeOverlayPIDs: Set<pid_t> = [],
        _ body: (
            _ baseAddress: UnsafePointer<UInt8>,
            _ bytesPerRow: Int,
            _ width: Int,
            _ height: Int,
            _ isBGRA: Bool,
            _ colorSpaceTag: String,
            _ scratch: inout AnalysisScratch
        ) -> Result?
    ) async -> Result? {
        let dstCS = (targetColorSpace.name as String?) ?? "icc"
        if let pb = await capturePixelBuffer(
            displayID: displayID,
            configuration: configuration,
            activeOverlayPIDs: activeOverlayPIDs
        ) {
            let fmt = CVPixelBufferGetPixelFormatType(pb)
            if fmt == kCVPixelFormatType_32BGRA || fmt == kCVPixelFormatType_32RGBA {
                let isBGRA = (fmt == kCVPixelFormatType_32BGRA)
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
                if let rawAddr = CVPixelBufferGetBaseAddress(pb) {
                    let w = CVPixelBufferGetWidth(pb)
                    let h = CVPixelBufferGetHeight(pb)
                    let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
                    if w >= 1, h >= 1, bytesPerRow >= w * 4 {
                        let base = rawAddr.assumingMemoryBound(to: UInt8.self)
                        return body(base, bytesPerRow, w, h, isBGRA, "pb=\(dstCS)", &analysisScratch)
                    }
                }
            }
        }

        guard let cgImage = await captureImage(
            displayID: displayID,
            configuration: configuration,
            activeOverlayPIDs: activeOverlayPIDs
        ) else {
            return nil
        }
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 1, h >= 1 else { return nil }

        let bytesPerRow = w * 4
        let requiredBytes = bytesPerRow * h
        AnalysisScratch.resize(&fallbackDrawBuf, to: requiredBytes, filling: 0)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let drawn: Bool = fallbackDrawBuf.withUnsafeMutableBytes { rawBuf in
            guard let basePtr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: basePtr,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: targetColorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return false
            }
            ctx.interpolationQuality = .none
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        let srcCS = (cgImage.colorSpace?.name as String?) ?? "icc"
        return fallbackDrawBuf.withUnsafeBufferPointer { ptr -> Result? in
            guard let base = ptr.baseAddress else { return nil }
            return body(base, bytesPerRow, w, h, false, "src=\(srcCS) dst=\(dstCS)", &analysisScratch)
        }
    }

    struct WallpaperLuminanceSample: Sendable {
        let mean: CGFloat
        let p85: CGFloat
    }

    struct UnifiedSampleResult: Sendable {
        let appearance: SampledAppearance?
        let canvasAnchor: CanvasColorAnchor?
        let wallpaperLuminance: WallpaperLuminanceSample?
    }

    /// Computes overall mean and column-p85 luminance from an RGBA8888 or BGRA8888 sub-band.
    private static func analyzeWallpaperBand(
        baseAddress: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        width w: Int,
        rowStart: Int,
        rowEnd: Int,
        isBGRA: Bool,
        scratch: inout AnalysisScratch
    ) -> WallpaperLuminanceSample? {
        guard w >= 1, rowEnd > rowStart else { return nil }
        let rOff = isBGRA ? 2 : 0
        let gOff = 1
        let bOff = isBGRA ? 0 : 2
        let aOff = 3

        let targetCols = min(w, 64)
        let rowCount = rowEnd - rowStart
        let targetRows = min(rowCount, 6)

        var lumaSum = 0.0
        var count = 0
        scratch.colLumas.removeAll(keepingCapacity: true)
        if scratch.colLumas.capacity < targetCols {
            scratch.colLumas.reserveCapacity(targetCols)
        }

        for cx in 0..<targetCols {
            let x = (targetCols == w)
                ? cx
                : min(w - 1, Int((Double(cx) + 0.5) * Double(w) / Double(targetCols)))
            var colSum = 0.0
            var colCount = 0
            for ry in 0..<targetRows {
                let y = (targetRows == rowCount)
                    ? (rowStart + ry)
                    : min(rowEnd - 1, rowStart + Int((Double(ry) + 0.5) * Double(rowCount) / Double(targetRows)))
                let idx = y * bytesPerRow + x * 4
                let a = baseAddress[idx + aOff]
                guard a > 0 else { continue }
                let r = Double(baseAddress[idx + rOff]) / 255.0
                let g = Double(baseAddress[idx + gOff]) / 255.0
                let b = Double(baseAddress[idx + bOff]) / 255.0
                let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
                lumaSum += l
                count += 1
                colSum += l
                colCount += 1
            }
            if colCount > 0 {
                scratch.colLumas.append(colSum / Double(colCount))
            }
        }
        guard count > 0, !scratch.colLumas.isEmpty else { return nil }
        scratch.colLumas.sort()
        let p85Idx = min(scratch.colLumas.count - 1, max(0, Int(Double(scratch.colLumas.count - 1) * 0.85)))
        return WallpaperLuminanceSample(
            mean: CGFloat(lumaSum / Double(count)),
            p85: CGFloat(scratch.colLumas[p85Idx])
        )
    }

    /// Lightweight one-shot wallpaper luminance sample inside the menu bar strip (`y = 4 .. menuBarHeight - 4`),
    /// used only as fallback when no top window is present on the display.
    func sampleMenuBarWallpaperLuminance(
        displayID: CGDirectDisplayID,
        screenCGFrame: CGRect,
        menuBarHeight: CGFloat,
        targetColorSpace: CGColorSpace
    ) async -> WallpaperLuminanceSample? {
        guard screenCGFrame.width > 0, menuBarHeight >= 10 else { return nil }
        let stripY: CGFloat = 4.0
        let stripHeight = max(2.0, menuBarHeight - 8.0)
        guard stripY + stripHeight <= screenCGFrame.height else { return nil }

        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: 0, y: stripY, width: screenCGFrame.width, height: stripHeight)
        config.width = 64
        config.height = 6
        config.scalesToFit = true
        config.preservesAspectRatio = false
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = targetColorSpace.name ?? CGColorSpace.displayP3

        return await withCapturedBuffer(
            displayID: displayID,
            configuration: config,
            targetColorSpace: targetColorSpace
        ) { base, bytesPerRow, w, h, isBGRA, _, scratch in
            Self.analyzeWallpaperBand(
                baseAddress: base,
                bytesPerRow: bytesPerRow,
                width: w,
                rowStart: 0,
                rowEnd: h,
                isBGRA: isBGRA,
                scratch: &scratch
            )
        }
    }

    /// Captures a lightweight low-resolution (`64×40`) snapshot of the active window canvas below
    /// the top edge strip and extracts a flat-weighted dominant background profile per window/column.
    func sampleCanvasAnchor(
        displayID: CGDirectDisplayID,
        screenCGFrame: CGRect,
        windowBoundsListCG: [CGRect],
        targetColorSpace: CGColorSpace,
        activeOverlayPIDs: Set<pid_t> = []
    ) async -> CanvasColorAnchor? {
        guard screenCGFrame.width > 0, screenCGFrame.height > 0, !windowBoundsListCG.isEmpty else {
            return nil
        }

        var unionMinX = CGFloat.greatestFiniteMagnitude
        var unionMaxX: CGFloat = -CGFloat.greatestFiniteMagnitude
        var unionMinY = CGFloat.greatestFiniteMagnitude
        var unionMaxY: CGFloat = -CGFloat.greatestFiniteMagnitude
        var windowFracs: [ClosedRange<CGFloat>] = []
        windowFracs.reserveCapacity(windowBoundsListCG.count)

        for bounds in windowBoundsListCG {
            let localMinX = max(0, bounds.minX - screenCGFrame.minX)
            let localMaxX = min(screenCGFrame.width, bounds.maxX - screenCGFrame.minX)
            guard localMaxX - localMinX >= 40 else { continue }
            let localMinY = max(0, bounds.minY - screenCGFrame.minY)
            let localMaxY = min(screenCGFrame.height, bounds.maxY - screenCGFrame.minY)
            unionMinX = min(unionMinX, localMinX)
            unionMaxX = max(unionMaxX, localMaxX)
            unionMinY = min(unionMinY, localMinY)
            unionMaxY = max(unionMaxY, localMaxY)
            let f0 = max(0, min(1, localMinX / screenCGFrame.width))
            let f1 = max(f0, min(1, localMaxX / screenCGFrame.width))
            windowFracs.append(f0...f1)
        }

        let canvasTopY = min(screenCGFrame.height, unionMinY + 8.0)
        let canvasHeight = unionMaxY - canvasTopY
        let canvasWidth = unionMaxX - unionMinX
        guard !windowFracs.isEmpty, canvasWidth >= 80, canvasHeight >= 24 else { return nil }

        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: unionMinX, y: canvasTopY, width: canvasWidth, height: canvasHeight)
        config.width = 64
        config.height = 40
        config.scalesToFit = true
        config.preservesAspectRatio = false
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = targetColorSpace.name ?? CGColorSpace.displayP3

        let winStartFrac = max(0, min(1, unionMinX / screenCGFrame.width))
        let winEndFrac = max(winStartFrac, min(1, unionMaxX / screenCGFrame.width))

        return await withCapturedBuffer(
            displayID: displayID,
            configuration: config,
            targetColorSpace: targetColorSpace,
            activeOverlayPIDs: activeOverlayPIDs
        ) { base, bytesPerRow, w, h, isBGRA, _, scratch in
            Self.analyzeCanvasBuffer(
                baseAddress: base,
                bytesPerRow: bytesPerRow,
                width: w,
                height: h,
                isBGRA: isBGRA,
                xStartFrac: winStartFrac,
                xEndFrac: winEndFrac,
                windowFracs: windowFracs,
                scratch: &scratch
            )
        }
    }

    static func extractCanvasAnchor(
        from image: CGImage,
        xStartFrac: CGFloat,
        xEndFrac: CGFloat,
        windowFracs: [ClosedRange<CGFloat>] = [],
        colorSpace: CGColorSpace
    ) -> CanvasColorAnchor? {
        let w = image.width
        let h = image.height
        guard w >= 8, h >= 6 else { return nil }

        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * h)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: &buffer,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        return buffer.withUnsafeBufferPointer { ptr -> CanvasColorAnchor? in
            guard let base = ptr.baseAddress else { return nil }
            return analyzeCanvasBuffer(
                baseAddress: base,
                bytesPerRow: bytesPerRow,
                width: w,
                height: h,
                isBGRA: false,
                xStartFrac: xStartFrac,
                xEndFrac: xEndFrac,
                windowFracs: windowFracs
            )
        }
    }

    /// Flat-weighted dominant mode analyzer on a low-res (`~64×40`) window canvas buffer.
    /// Separates uniform UI chrome/canvas from textured images/thumbnails while preserving
    /// vertically persistent sidebars and independent Split View panes.
    static func analyzeCanvasBuffer(
        baseAddress: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        width w: Int,
        height h: Int,
        isBGRA: Bool,
        xStartFrac: CGFloat,
        xEndFrac: CGFloat,
        windowFracs: [ClosedRange<CGFloat>] = []
    ) -> CanvasColorAnchor? {
        var scratch = AnalysisScratch()
        return analyzeCanvasBuffer(
            baseAddress: baseAddress,
            bytesPerRow: bytesPerRow,
            width: w,
            height: h,
            isBGRA: isBGRA,
            xStartFrac: xStartFrac,
            xEndFrac: xEndFrac,
            windowFracs: windowFracs,
            scratch: &scratch
        )
    }

    static func analyzeCanvasBuffer(
        baseAddress: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        width w: Int,
        height h: Int,
        isBGRA: Bool,
        xStartFrac: CGFloat,
        xEndFrac: CGFloat,
        windowFracs: [ClosedRange<CGFloat>] = [],
        scratch: inout AnalysisScratch
    ) -> CanvasColorAnchor? {
        guard w >= 8, h >= 6, bytesPerRow >= w * 4 else { return nil }

        let rOff = isBGRA ? 2 : 0
        let gOff = 1
        let bOff = isBGRA ? 0 : 2
        let aOff = 3

        let pixelCount = w * h
        AnalysisScratch.resize(&scratch.pR, to: pixelCount, filling: 0)
        AnalysisScratch.resize(&scratch.pG, to: pixelCount, filling: 0)
        AnalysisScratch.resize(&scratch.pB, to: pixelCount, filling: 0)
        AnalysisScratch.resize(&scratch.pValid, to: pixelCount, filling: false)

        for y in 0..<h {
            let rowBase = y * bytesPerRow
            let outRow = y * w
            for x in 0..<w {
                let idx = rowBase + x * 4
                if baseAddress[idx + aOff] >= 220 {
                    scratch.pR[outRow + x] = Double(baseAddress[idx + rOff]) / 255.0
                    scratch.pG[outRow + x] = Double(baseAddress[idx + gOff]) / 255.0
                    scratch.pB[outRow + x] = Double(baseAddress[idx + bOff]) / 255.0
                    scratch.pValid[outRow + x] = true
                }
            }
        }

        // Per-pixel flatness weight combining 1-step and 2-step 4-neighbor RGB gradients.
        // Solid UI canvas scores ~1.0; smooth photo gradients drop quickly; textured media drops near 0.
        AnalysisScratch.resize(&scratch.flatW, to: pixelCount, filling: 0)
        for y in 0..<h {
            let yU1 = max(0, y - 1)
            let yD1 = min(h - 1, y + 1)
            let yU2 = max(0, y - 2)
            let yD2 = min(h - 1, y + 2)
            for x in 0..<w {
                let i = y * w + x
                guard scratch.pValid[i] else { continue }
                let r = scratch.pR[i], g = scratch.pG[i], b = scratch.pB[i]
                let xL1 = max(0, x - 1)
                let xR1 = min(w - 1, x + 1)
                let xL2 = max(0, x - 2)
                let xR2 = min(w - 1, x + 2)

                @inline(__always)
                func diff(_ nx: Int, _ ny: Int) -> Double {
                    let ni = ny * w + nx
                    return abs(r - scratch.pR[ni]) + abs(g - scratch.pG[ni]) + abs(b - scratch.pB[ni])
                }

                let grad1 = (diff(xL1, y) + diff(xR1, y) + diff(x, yU1) + diff(x, yD1)) * 0.25
                let grad2 = (diff(xL2, y) + diff(xR2, y) + diff(x, yU2) + diff(x, yD2)) * 0.25
                let grad = 0.65 * grad1 + 0.35 * grad2
                scratch.flatW[i] = exp(-grad * 28.0)
            }
        }

        let spanFrac = max(0.0001, Double(xEndFrac - xStartFrac))
        let startFrac = Double(xStartFrac)

        // Assign each column to its frontmost owning window (windowFracs is front-to-back Z-order),
        // then build disjoint contiguous column runs per window so background windows never overwrite
        // frontmost windows while Split View panes stay strictly isolated.
        var winRanges: [Range<Int>] = []
        if windowFracs.count > 1 {
            AnalysisScratch.resize(&scratch.canvasColOwner, to: w, filling: -1)
            for (winIdx, wf) in windowFracs.enumerated() {
                let u0 = max(0.0, min(1.0, (Double(wf.lowerBound) - startFrac) / spanFrac))
                let u1 = max(u0, min(1.0, (Double(wf.upperBound) - startFrac) / spanFrac))
                let x0 = max(0, min(w - 1, Int(floor(u0 * Double(w)))))
                let x1 = max(x0 + 1, min(w, Int(ceil(u1 * Double(w)))))
                for x in x0..<x1 where scratch.canvasColOwner[x] == -1 {
                    scratch.canvasColOwner[x] = winIdx
                }
            }
            var runStart = 0
            while runStart < w {
                let owner = scratch.canvasColOwner[runStart]
                var runEnd = runStart + 1
                while runEnd < w && scratch.canvasColOwner[runEnd] == owner {
                    runEnd += 1
                }
                if owner >= 0 && runEnd - runStart >= 3 {
                    winRanges.append(runStart..<runEnd)
                }
                runStart = runEnd
            }
        }
        if winRanges.isEmpty {
            winRanges = [0..<w]
        }

        AnalysisScratch.resize(&scratch.colAnchorR, to: w, filling: 0)
        AnalysisScratch.resize(&scratch.colAnchorG, to: w, filling: 0)
        AnalysisScratch.resize(&scratch.colAnchorB, to: w, filling: 0)
        AnalysisScratch.resize(&scratch.colAssigned, to: w, filling: false)

        let bins = 16
        let binTotal = bins * bins * bins
        if scratch.histW.count != binTotal {
            AnalysisScratch.resize(&scratch.histW, to: binTotal, filling: 0)
            AnalysisScratch.resize(&scratch.histRawW, to: binTotal, filling: 0)
            AnalysisScratch.resize(&scratch.histR, to: binTotal, filling: 0)
            AnalysisScratch.resize(&scratch.histG, to: binTotal, filling: 0)
            AnalysisScratch.resize(&scratch.histB, to: binTotal, filling: 0)
        }
        if scratch.touchedBins.capacity < 256 {
            scratch.touchedBins.reserveCapacity(256)
        }
        if scratch.colBins.capacity < 32 {
            scratch.colBins.reserveCapacity(32)
        }

        var weightedConfSum = 0.0
        var totalRangeCols = 0

        @inline(__always)
        func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
            let t = max(0.0, min(1.0, (x - edge0) / max(1e-6, edge1 - edge0)))
            return t * t * (3.0 - 2.0 * t)
        }

        for range in winRanges {
            for b in scratch.touchedBins {
                scratch.histW[b] = 0
                scratch.histRawW[b] = 0
                scratch.histR[b] = 0
                scratch.histG[b] = 0
                scratch.histB[b] = 0
            }
            scratch.touchedBins.removeAll(keepingCapacity: true)

            let rx0 = range.lowerBound
            let rx1 = range.upperBound
            let rw = rx1 - rx0
            let innerX0 = (rw >= 6) ? (rx0 + 1) : rx0
            let innerX1 = (rw >= 6) ? (rx1 - 1) : rx1
            let innerY0 = (h >= 8) ? 1 : 0
            let innerY1 = (h >= 8) ? (h - 1) : h

            var validPixels = 0
            for y in innerY0..<innerY1 {
                let rowOff = y * w
                for x in innerX0..<innerX1 {
                    let i = rowOff + x
                    guard scratch.pValid[i] else { continue }
                    validPixels += 1
                    let fw = scratch.flatW[i]
                    guard fw > 0.01 else { continue }
                    // Modest outer-margin tie-breaker so page gutters outvote centered flat posters.
                    let relX = Double(x - rx0) / Double(max(1, rw - 1))
                    let marginBoost = (relX <= 0.18 || relX >= 0.82) ? 1.35 : 1.0
                    let voteW = fw * marginBoost

                    let ri = min(bins - 1, max(0, Int(scratch.pR[i] * Double(bins))))
                    let gi = min(bins - 1, max(0, Int(scratch.pG[i] * Double(bins))))
                    let bi = min(bins - 1, max(0, Int(scratch.pB[i] * Double(bins))))
                    let binIdx = (ri << 8) | (gi << 4) | bi
                    if scratch.histW[binIdx] == 0 {
                        scratch.touchedBins.append(binIdx)
                    }
                    scratch.histW[binIdx] += voteW
                    scratch.histRawW[binIdx] += fw
                    scratch.histR[binIdx] += scratch.pR[i] * voteW
                    scratch.histG[binIdx] += scratch.pG[i] * voteW
                    scratch.histB[binIdx] += scratch.pB[i] * voteW
                }
            }

            guard validPixels > 0, !scratch.touchedBins.isEmpty else { continue }

            // Find the winning 3×3×3 bin neighborhood to avoid quantization boundary splits.
            var bestCenter = scratch.touchedBins[0]
            var bestScore = -1.0
            for center in scratch.touchedBins {
                let cr = (center >> 8) & 0xF
                let cg = (center >> 4) & 0xF
                let cb = center & 0xF
                var score = 0.0
                for dr in max(0, cr - 1)...min(bins - 1, cr + 1) {
                    let rShift = dr << 8
                    for dg in max(0, cg - 1)...min(bins - 1, cg + 1) {
                        let rgShift = rShift | (dg << 4)
                        for db in max(0, cb - 1)...min(bins - 1, cb + 1) {
                            score += scratch.histW[rgShift | db]
                        }
                    }
                }
                if score > bestScore {
                    bestScore = score
                    bestCenter = center
                }
            }

            let cr = (bestCenter >> 8) & 0xF
            let cg = (bestCenter >> 4) & 0xF
            let cb = bestCenter & 0xF
            var clusterW = 0.0
            var clusterRawW = 0.0
            var clusterR = 0.0
            var clusterG = 0.0
            var clusterB = 0.0
            for dr in max(0, cr - 1)...min(bins - 1, cr + 1) {
                let rShift = dr << 8
                for dg in max(0, cg - 1)...min(bins - 1, cg + 1) {
                    let rgShift = rShift | (dg << 4)
                    for db in max(0, cb - 1)...min(bins - 1, cb + 1) {
                        let idx = rgShift | db
                        clusterW += scratch.histW[idx]
                        clusterRawW += scratch.histRawW[idx]
                        clusterR += scratch.histR[idx]
                        clusterG += scratch.histG[idx]
                        clusterB += scratch.histB[idx]
                    }
                }
            }

            guard clusterW > 0 else { continue }
            let globalMode = SIMD3<Double>(
                clusterR / clusterW,
                clusterG / clusterW,
                clusterB / clusterW
            )
            let flatCoverage = clusterRawW / Double(validPixels)
            let winConf = smoothstep(0.06, 0.24, flatCoverage)
            weightedConfSum += winConf * Double(rw)
            totalRangeCols += rw

            // Column-aware local flat mode preserves vertically persistent sidebars (Finder, VSCode, Slack).
            AnalysisScratch.resize(&scratch.localR, to: rw, filling: globalMode.x)
            AnalysisScratch.resize(&scratch.localG, to: rw, filling: globalMode.y)
            AnalysisScratch.resize(&scratch.localB, to: rw, filling: globalMode.z)

            for x in rx0..<rx1 {
                scratch.colBins.removeAll(keepingCapacity: true)
                let cx0 = max(rx0, x - 1)
                let cx1 = min(rx1 - 1, x + 1)
                var colValid = 0
                for y in innerY0..<innerY1 {
                    let rowOff = y * w
                    for cx in cx0...cx1 {
                        let i = rowOff + cx
                        guard scratch.pValid[i] else { continue }
                        colValid += 1
                        let fw = scratch.flatW[i]
                        guard fw > 0.02 else { continue }
                        let ri = min(bins - 1, max(0, Int(scratch.pR[i] * Double(bins))))
                        let gi = min(bins - 1, max(0, Int(scratch.pG[i] * Double(bins))))
                        let bi = min(bins - 1, max(0, Int(scratch.pB[i] * Double(bins))))
                        let key = (ri << 8) | (gi << 4) | bi
                        if var existing = scratch.colBins[key] {
                            existing.w += fw
                            existing.r += scratch.pR[i] * fw
                            existing.g += scratch.pG[i] * fw
                            existing.b += scratch.pB[i] * fw
                            scratch.colBins[key] = existing
                        } else {
                            scratch.colBins[key] = (fw, scratch.pR[i] * fw, scratch.pG[i] * fw, scratch.pB[i] * fw)
                        }
                    }
                }

                guard colValid > 0, !scratch.colBins.isEmpty else { continue }
                var bestKey = 0
                var bestColScore = -1.0
                for (key, entry) in scratch.colBins {
                    if entry.w > bestColScore {
                        bestColScore = entry.w
                        bestKey = key
                    }
                }
                let kr = (bestKey >> 8) & 0xF
                let kg = (bestKey >> 4) & 0xF
                let kb = bestKey & 0xF
                var cW = 0.0, cR = 0.0, cG = 0.0, cB = 0.0
                for (key, entry) in scratch.colBins {
                    let dr = abs(((key >> 8) & 0xF) - kr)
                    let dg = abs(((key >> 4) & 0xF) - kg)
                    let db = abs((key & 0xF) - kb)
                    if dr <= 1 && dg <= 1 && db <= 1 {
                        cW += entry.w
                        cR += entry.r
                        cG += entry.g
                        cB += entry.b
                    }
                }

                if cW > 0 {
                    let colMode = SIMD3<Double>(cR / cW, cG / cW, cB / cW)
                    let colFlatCov = cW / Double(colValid)
                    let colTrust = smoothstep(0.28, 0.58, colFlatCov)
                    let blended = globalMode * (1.0 - colTrust) + colMode * colTrust
                    let idx = x - rx0
                    scratch.localR[idx] = blended.x
                    scratch.localG[idx] = blended.y
                    scratch.localB[idx] = blended.z
                }
            }

            // Smooth within this window span only (zero bleed across Split View seam).
            gaussianSmoothDouble(scratch.localR, into: &scratch.smoothDoubleOut, kernel: &scratch.gaussianKernelDouble, sigma: 1.6)
            for offset in 0..<rw {
                scratch.colAnchorR[rx0 + offset] = scratch.smoothDoubleOut[offset]
            }
            gaussianSmoothDouble(scratch.localG, into: &scratch.smoothDoubleOut, kernel: &scratch.gaussianKernelDouble, sigma: 1.6)
            for offset in 0..<rw {
                scratch.colAnchorG[rx0 + offset] = scratch.smoothDoubleOut[offset]
            }
            gaussianSmoothDouble(scratch.localB, into: &scratch.smoothDoubleOut, kernel: &scratch.gaussianKernelDouble, sigma: 1.6)
            for offset in 0..<rw {
                let x = rx0 + offset
                scratch.colAnchorB[x] = scratch.smoothDoubleOut[offset]
                scratch.colAssigned[x] = true
            }
        }

        // Reset histogram bins touched in the final range so the next call starts clean.
        for b in scratch.touchedBins {
            scratch.histW[b] = 0
            scratch.histRawW[b] = 0
            scratch.histR[b] = 0
            scratch.histG[b] = 0
            scratch.histB[b] = 0
        }
        scratch.touchedBins.removeAll(keepingCapacity: true)

        guard totalRangeCols > 0 else { return nil }

        // Fill any unassigned gap columns by nearest-neighbor clamp.
        var lastValid = -1
        for x in 0..<w {
            if scratch.colAssigned[x] {
                if lastValid == -1 {
                    for fill in 0..<x {
                        scratch.colAnchorR[fill] = scratch.colAnchorR[x]
                        scratch.colAnchorG[fill] = scratch.colAnchorG[x]
                        scratch.colAnchorB[fill] = scratch.colAnchorB[x]
                        scratch.colAssigned[fill] = true
                    }
                } else if x - lastValid > 1 {
                    let mid = (lastValid + x) / 2
                    for fill in (lastValid + 1)..<x {
                        let src = (fill <= mid) ? lastValid : x
                        scratch.colAnchorR[fill] = scratch.colAnchorR[src]
                        scratch.colAnchorG[fill] = scratch.colAnchorG[src]
                        scratch.colAnchorB[fill] = scratch.colAnchorB[src]
                        scratch.colAssigned[fill] = true
                    }
                }
                lastValid = x
            }
        }
        guard lastValid >= 0 else { return nil }
        if lastValid < w - 1 {
            for fill in (lastValid + 1)..<w {
                scratch.colAnchorR[fill] = scratch.colAnchorR[lastValid]
                scratch.colAnchorG[fill] = scratch.colAnchorG[lastValid]
                scratch.colAnchorB[fill] = scratch.colAnchorB[lastValid]
            }
        }

        let stopCount = Self.profileStopCount
        var stops: [SIMD3<Double>] = []
        stops.reserveCapacity(stopCount)
        for i in 0..<stopCount {
            let loc = Double(i) / Double(stopCount - 1)
            let localU = max(0.0, min(1.0, (loc - startFrac) / spanFrac))
            let px = localU * Double(w - 1)
            let x0 = max(0, min(w - 1, Int(floor(px))))
            let x1 = max(0, min(w - 1, x0 + 1))
            let frac = px - Double(x0)
            let r = scratch.colAnchorR[x0] * (1.0 - frac) + scratch.colAnchorR[x1] * frac
            let g = scratch.colAnchorG[x0] * (1.0 - frac) + scratch.colAnchorG[x1] * frac
            let b = scratch.colAnchorB[x0] * (1.0 - frac) + scratch.colAnchorB[x1] * frac
            stops.append(SIMD3<Double>(
                max(0.0, min(1.0, r)),
                max(0.0, min(1.0, g)),
                max(0.0, min(1.0, b))
            ))
        }

        return CanvasColorAnchor(
            stops: stops,
            confidence: max(0.0, min(1.0, weightedConfSum / Double(totalRangeCols)))
        )
    }

    /// Liquid Glass Tint Wash: smoothly anchors stop luminance to the window's stable canvas base
    /// from 0% (pure edge) to 100% (strong canvas lock) with zero discontinuity at 0% -> 1%,
    /// while preserving rich live chroma across the mid-range sweet spot (~40% default).
    static func fuseStopWithAnchor(
        edge: SIMD3<Double>,
        anchor: SIMD3<Double>,
        strength: Double
    ) -> SIMD3<Double> {
        let s = max(0.0, min(1.0, strength))
        guard s > 0.001 else { return edge }

        let edgeLuma = 0.2126 * edge.x + 0.7152 * edge.y + 0.0722 * edge.z
        let anchorLuma = 0.2126 * anchor.x + 0.7152 * anchor.y + 0.0722 * anchor.z

        // Never let a bright page body below bleach a darker top chrome/header/bezel into grey.
        // Smoothly attenuate anchor influence to 0 when the body below is brighter than the touching edge.
        let upwardDelta = max(0.0, anchorLuma - edgeLuma)
        let effectiveS: Double
        if upwardDelta > 0.08 {
            let t = min(1.0, (upwardDelta - 0.08) / (0.22 - 0.08))
            let suppress = t * t * (3.0 - 2.0 * t)
            effectiveS = s * (1.0 - suppress)
        } else {
            effectiveS = s
        }
        guard effectiveS > 0.001 else { return edge }

        // Smooth luminance anchor (0% -> 0, 40% -> ~48% on dark / 37% on light, 100% -> 95% dark / 92% light).
        let lumaLock = effectiveS * 0.92
        let lumaDelta = edgeLuma - anchorLuma
        // Scale dark-canvas compression smoothly with `effectiveS` so 0% -> 1% has zero step jump.
        let darkFactor = max(0.0, 1.0 - anchorLuma / 0.18)
        let darkGuard = (lumaDelta > 0)
            ? (1.0 - 0.35 * darkFactor * min(1.0, effectiveS * 1.30))
            : 1.0
        var targetLuma = max(0.0, min(1.0, anchorLuma + lumaDelta * (1.0 - lumaLock) * darkGuard))

        let anchorChroma = SIMD3<Double>(anchor.x - anchorLuma, anchor.y - anchorLuma, anchor.z - anchorLuma)
        let edgeChroma = SIMD3<Double>(edge.x - edgeLuma, edge.y - edgeLuma, edge.z - edgeLuma)
        let edgeChromaMag = max(abs(edgeChroma.x), max(abs(edgeChroma.y), abs(edgeChroma.z)))

        // On pure-black (#000) canvases, allow a smooth adaptive floor for saturated media so the
        // real-time chroma wash remains visible as dark tinted glass (achromatic #000 stays #000).
        if anchorLuma < 0.05 && edgeChromaMag > 0.06 {
            let floorBlend = min(1.0, effectiveS * 2.5)
            let chromaFloor = min(0.036, anchorLuma + edgeChromaMag * 0.065 * (1.0 - 0.45 * effectiveS) * floorBlend)
            targetLuma = max(targetLuma, chromaFloor)
        }

        // Quadratic chroma anchor preserves vibrant Liquid Glass tint across 0..50% (86% live chroma at 40%)
        // before tapering smoothly toward strong canvas lock near 100%.
        let chromaAnchorWeight = effectiveS * effectiveS * 0.85
        let desiredChroma = anchorChroma * chromaAnchorWeight + edgeChroma * (1.0 - chromaAnchorWeight)

        var gain = 1.0
        let eps = 1e-6
        if desiredChroma.x > eps {
            gain = min(gain, (1.0 - targetLuma) / desiredChroma.x)
        } else if desiredChroma.x < -eps {
            gain = min(gain, targetLuma / (-desiredChroma.x))
        }
        if desiredChroma.y > eps {
            gain = min(gain, (1.0 - targetLuma) / desiredChroma.y)
        } else if desiredChroma.y < -eps {
            gain = min(gain, targetLuma / (-desiredChroma.y))
        }
        if desiredChroma.z > eps {
            gain = min(gain, (1.0 - targetLuma) / desiredChroma.z)
        } else if desiredChroma.z < -eps {
            gain = min(gain, targetLuma / (-desiredChroma.z))
        }
        gain = max(0.0, gain)

        return SIMD3<Double>(
            max(0.0, min(1.0, targetLuma + desiredChroma.x * gain)),
            max(0.0, min(1.0, targetLuma + desiredChroma.y * gain)),
            max(0.0, min(1.0, targetLuma + desiredChroma.z * gain))
        )
    }

    /// Single-shot unified capture that extracts up to three signals from ONE `SCScreenshotManager.captureImage`
    /// call (paying the macOS `replayd`/`tccd`/`ControlCenter`/`MenuBarAgent` IPC cost only once):
    /// 1) Optional menu-bar wallpaper luminance (`y = 4 .. menuBarHeight - 4`),
    /// 2) Optional dominant window canvas anchor (`y = winMinY + 8 .. min(winMaxY, +720pt)`),
    /// 3) 64-stop two-stage Gaussian top-edge contour (`y = winMinY + 2 .. winMinY + 8`) fused immediately
    ///    with the freshly extracted (or existing) canvas anchor.
    func sampleUnified(
        displayID: CGDirectDisplayID,
        screenCGFrame: CGRect,
        menuBarHeight: CGFloat,
        windowBoundsListCG: [CGRect],
        targetColorSpace: CGColorSpace,
        activeOverlayPIDs: Set<pid_t> = [],
        glyphPolarity: MenuBarGlyphPolarity = .lightText,
        applyContrastGuard: Bool = true,
        horizontalSpread: Double = TuningParameters.defaults.horizontalSpread,
        brightnessCap: Double = TuningParameters.defaults.brightnessCap,
        existingCanvasAnchor: CanvasColorAnchor? = nil,
        canvasAnchorStrength: Double = TuningParameters.defaults.canvasAnchor,
        includeCanvasAnchor: Bool = false,
        includeWallpaper: Bool = false,
        isWindowSwitch: Bool = false
    ) async -> UnifiedSampleResult? {
        guard screenCGFrame.width > 0, screenCGFrame.height > 0, !windowBoundsListCG.isEmpty else { return nil }

        var unionMinX = CGFloat.greatestFiniteMagnitude
        var unionMaxX: CGFloat = -CGFloat.greatestFiniteMagnitude
        var unionMinY = CGFloat.greatestFiniteMagnitude
        var unionMaxY: CGFloat = -CGFloat.greatestFiniteMagnitude
        var windowFracs: [ClosedRange<CGFloat>] = []
        windowFracs.reserveCapacity(windowBoundsListCG.count)

        for bounds in windowBoundsListCG {
            let localMinX = max(0, bounds.minX - screenCGFrame.minX)
            let localMaxX = min(screenCGFrame.width, bounds.maxX - screenCGFrame.minX)
            guard localMaxX - localMinX >= 40 else { continue }
            let localMinY = max(0, bounds.minY - screenCGFrame.minY)
            let localMaxY = min(screenCGFrame.height, bounds.maxY - screenCGFrame.minY)
            unionMinX = min(unionMinX, localMinX)
            unionMaxX = max(unionMaxX, localMaxX)
            unionMinY = min(unionMinY, localMinY)
            unionMaxY = max(unionMaxY, localMaxY)
            let f0 = max(0, min(1, localMinX / screenCGFrame.width))
            let f1 = max(f0, min(1, localMaxX / screenCGFrame.width))
            windowFracs.append(f0...f1)
        }

        let stripWidthPt = unionMaxX - unionMinX
        guard !windowFracs.isEmpty, stripWidthPt >= 80 else { return nil }

        // Anchor the top-edge strip to the highest touching window edge (unionMinY, clamped >= menuBarHeight)
        // rather than windowBoundsListCG[0].minY so an inset front child pane never shifts sampling downward.
        let topEdgeY = max(menuBarHeight, unionMinY)
        let stripY = max(0, topEdgeY + 2.0)
        let stripHeightPt: CGFloat = 6.0
        guard stripY + stripHeightPt <= screenCGFrame.height else { return nil }

        let wantWallpaper = includeWallpaper && menuBarHeight >= 10 && (menuBarHeight - 4.0) <= stripY
        let canvasTopY = stripY + stripHeightPt
        let maxCanvasBottomY = min(screenCGFrame.height, min(unionMaxY, canvasTopY + 420.0))
        let wantCanvas = includeCanvasAnchor && canvasAnchorStrength > 0.001 && (maxCanvasBottomY - canvasTopY >= 24.0)

        let winStartFrac = max(0, min(1, unionMinX / screenCGFrame.width))
        let winEndFrac = max(winStartFrac, min(1, unionMaxX / screenCGFrame.width))

        // Fast path: lightweight top-strip-only capture when neither wallpaper nor canvas refresh is needed.
        // Match the unified path's ~0.50 px/pt aspect ratio and clamp to renderedW × renderedH so
        // SCScreenshotManager never introduces a black letterbox row (zero brightness jump vs unified).
        if !wantWallpaper && !wantCanvas {
            let desiredScale = min(0.50, 768.0 / Double(stripWidthPt))
            let fastW = max(64, Int(round(Double(stripWidthPt) * desiredScale)))
            let fastH = max(2, min(8, Int(round(Double(stripHeightPt) * desiredScale))))
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: unionMinX, y: stripY, width: stripWidthPt, height: stripHeightPt)
            config.width = fastW
            config.height = fastH
            config.scalesToFit = true
            config.showsCursor = false
            config.capturesAudio = false
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = targetColorSpace.name ?? CGColorSpace.displayP3

            return await withCapturedBuffer(
                displayID: displayID,
                configuration: config,
                targetColorSpace: targetColorSpace,
                activeOverlayPIDs: activeOverlayPIDs
            ) { base, bytesPerRow, w, h, isBGRA, csTag, scratch in
                let actualScale = min(Double(w) / Double(stripWidthPt), Double(h) / Double(stripHeightPt))
                let renderedW = max(16, min(w, Int(round(Double(stripWidthPt) * actualScale))))
                let renderedH = max(2, min(h, Int(floor(Double(stripHeightPt) * actualScale))))
                let appearance = Self.analyzePixelBuffer(
                    baseAddress: base,
                    bytesPerRow: bytesPerRow,
                    width: renderedW,
                    height: renderedH,
                    isBGRA: isBGRA,
                    stripWidthPt: stripWidthPt,
                    xStartFrac: winStartFrac,
                    xEndFrac: winEndFrac,
                    windowFracs: windowFracs,
                    colorSpace: targetColorSpace,
                    colorSpaceTag: csTag,
                    glyphPolarity: glyphPolarity,
                    applyContrastGuard: applyContrastGuard,
                    horizontalSpread: horizontalSpread,
                    brightnessCap: brightnessCap,
                    canvasAnchor: existingCanvasAnchor,
                    canvasAnchorStrength: canvasAnchorStrength,
                    scratch: &scratch
                )
                return UnifiedSampleResult(appearance: appearance, canvasAnchor: nil, wallpaperLuminance: nil)
            }
        }

        // Unified single-shot capture path: crop wallpaper + 6pt top strip + canvas from one CVPixelBuffer.
        // IMPORTANT: SCScreenshotManager ALWAYS scales uniformly preserving sourceRect's
        // aspect ratio (top-left aligned inside width × height). Request exact aspect-matched dimensions
        // at ~0.50 px/pt (<= 1024px wide) so:
        //  1) Zero transparent padding rows exist inside the returned buffer,
        //  2) The 6pt top edge gets 3 exact crisp rows with zero vertical offset or toolbar bleed,
        //  3) Horizontal color contour stays sharp (~756px wide on 14" Retina).
        let capX: CGFloat = wantWallpaper ? 0.0 : unionMinX
        let capW: CGFloat = wantWallpaper ? screenCGFrame.width : stripWidthPt
        let capMinY: CGFloat = wantWallpaper ? 4.0 : stripY
        let capMaxY: CGFloat = wantCanvas ? maxCanvasBottomY : (stripY + stripHeightPt)
        let capH = capMaxY - capMinY
        guard capW >= 80, capH >= stripHeightPt else { return nil }

        let desiredScale = min(0.50, 1024.0 / Double(capW))
        let targetWidth = max(128, Int(round(Double(capW) * desiredScale)))
        let targetHeight = max(4, Int(round(Double(capH) * desiredScale)))

        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: capX, y: capMinY, width: capW, height: capH)
        config.width = targetWidth
        config.height = targetHeight
        config.scalesToFit = true
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = targetColorSpace.name ?? CGColorSpace.displayP3

        return await withCapturedBuffer(
            displayID: displayID,
            configuration: config,
            targetColorSpace: targetColorSpace,
            activeOverlayPIDs: activeOverlayPIDs
        ) { base, bytesPerRow, w, h, isBGRA, csTag, scratch in
            guard w >= 16, h >= 2 else { return nil }

            // Compute actual uniform scale in case ScreenCaptureKit rounded output dimensions.
            let actualScale = min(Double(w) / Double(capW), Double(h) / Double(capH))
            let renderedW = max(16, min(w, Int(round(Double(capW) * actualScale))))
            let renderedH = max(2, min(h, Int(round(Double(capH) * actualScale))))

            let winCol0: Int
            let winCol1: Int
            if wantWallpaper {
                let c0 = max(0, min(renderedW - 16, Int(floor(Double(unionMinX - capX) * actualScale))))
                let c1 = max(c0 + 16, min(renderedW, Int(ceil(Double(unionMaxX - capX) * actualScale))))
                winCol0 = c0
                winCol1 = c1
            } else {
                winCol0 = 0
                winCol1 = renderedW
            }
            let winW = winCol1 - winCol0

            // 1) Optional menu-bar wallpaper luminance (`y = 4 .. menuBarHeight - 4`).
            var wallpaperSample: WallpaperLuminanceSample? = nil
            if wantWallpaper {
                let wallEndPt = max(2.0, (menuBarHeight - 4.0) - capMinY)
                let wallRowEnd = max(1, min(renderedH, Int(floor(Double(wallEndPt) * actualScale))))
                wallpaperSample = Self.analyzeWallpaperBand(
                    baseAddress: base,
                    bytesPerRow: bytesPerRow,
                    width: renderedW,
                    rowStart: 0,
                    rowEnd: wallRowEnd,
                    isBGRA: isBGRA,
                    scratch: &scratch
                )
            }

            // 2) Compute exact top-strip rows (`y = stripY .. stripY + 6pt`) using actualScale.
            let stripStartPt = max(0.0, Double(stripY - capMinY))
            let stripEndPt = min(Double(capH), stripStartPt + Double(stripHeightPt))
            let stripRow0: Int
            if wantWallpaper {
                stripRow0 = max(0, min(renderedH - 2, Int(ceil(stripStartPt * actualScale))))
            } else {
                stripRow0 = 0
            }
            let stripRow1 = max(stripRow0 + 2, min(renderedH, Int(round(stripEndPt * actualScale))))
            let stripRows = stripRow1 - stripRow0

            // 3) Optional canvas anchor downsampled via strided 64×40 read from the rendered region.
            var resolvedAnchor: CanvasColorAnchor? = nil
            if wantCanvas {
                let canvasRow0 = min(renderedH - 1, stripRow1)
                let canvasRows = renderedH - canvasRow0
                if canvasRows >= 6 && winW >= 8 {
                    let cw = min(64, winW)
                    let ch = min(40, canvasRows)
                    AnalysisScratch.resizeUninitialized(&self.canvasDownsampleBuf, to: cw * ch * 4, default: 0)
                    for cy in 0..<ch {
                        let sy = min(renderedH - 1, canvasRow0 + Int((Double(cy) + 0.5) * Double(canvasRows) / Double(ch)))
                        let srcRow = sy * bytesPerRow
                        let dstRow = cy * cw * 4
                        for cx in 0..<cw {
                            let sx = min(winCol1 - 1, winCol0 + Int((Double(cx) + 0.5) * Double(winW) / Double(cw)))
                            let sIdx = srcRow + sx * 4
                            let dIdx = dstRow + cx * 4
                            self.canvasDownsampleBuf[dIdx] = base[sIdx]
                            self.canvasDownsampleBuf[dIdx + 1] = base[sIdx + 1]
                            self.canvasDownsampleBuf[dIdx + 2] = base[sIdx + 2]
                            self.canvasDownsampleBuf[dIdx + 3] = base[sIdx + 3]
                        }
                    }
                    let freshAnchor = self.canvasDownsampleBuf.withUnsafeBufferPointer { cPtr -> CanvasColorAnchor? in
                        guard let cBase = cPtr.baseAddress else { return nil }
                        return Self.analyzeCanvasBuffer(
                            baseAddress: cBase,
                            bytesPerRow: cw * 4,
                            width: cw,
                            height: ch,
                            isBGRA: isBGRA,
                            xStartFrac: winStartFrac,
                            xEndFrac: winEndFrac,
                            windowFracs: windowFracs,
                            scratch: &scratch
                        )
                    }
                    if let freshAnchor {
                        if let prev = existingCanvasAnchor, !isWindowSwitch {
                            resolvedAnchor = prev.blended(toward: freshAnchor, alpha: 0.35)
                        } else {
                            resolvedAnchor = freshAnchor
                        }
                    }
                }
            }

            // 4) Extract 64-stop top-edge contour directly from the buffer slice using the fresh anchor.
            let effectiveAnchor = resolvedAnchor ?? existingCanvasAnchor
            let appearance = Self.analyzePixelBuffer(
                baseAddress: base.advanced(by: stripRow0 * bytesPerRow + winCol0 * 4),
                bytesPerRow: bytesPerRow,
                width: winW,
                height: stripRows,
                isBGRA: isBGRA,
                stripWidthPt: stripWidthPt,
                xStartFrac: winStartFrac,
                xEndFrac: winEndFrac,
                windowFracs: windowFracs,
                colorSpace: targetColorSpace,
                colorSpaceTag: csTag,
                glyphPolarity: glyphPolarity,
                applyContrastGuard: applyContrastGuard,
                horizontalSpread: horizontalSpread,
                brightnessCap: brightnessCap,
                canvasAnchor: effectiveAnchor,
                canvasAnchorStrength: canvasAnchorStrength,
                scratch: &scratch
            )

            return UnifiedSampleResult(
                appearance: appearance,
                canvasAnchor: resolvedAnchor,
                wallpaperLuminance: wallpaperSample
            )
        }
    }

    static func extractAppearance(
        from image: CGImage,
        stripStartFrac: CGFloat,
        stripEndFrac: CGFloat,
        stripWidthPt: CGFloat,
        windowFracs: [ClosedRange<CGFloat>] = [],
        colorSpace: CGColorSpace,
        glyphPolarity: MenuBarGlyphPolarity = .lightText,
        applyContrastGuard: Bool = true,
        horizontalSpread: Double = TuningParameters.defaults.horizontalSpread,
        brightnessCap: Double = TuningParameters.defaults.brightnessCap,
        canvasAnchor: CanvasColorAnchor? = nil,
        canvasAnchorStrength: Double = TuningParameters.defaults.canvasAnchor
    ) -> SampledAppearance? {
        let w = image.width
        let h = image.height
        guard w >= 16, h >= 2 else { return nil }

        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * h)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: &buffer,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let srcCS = (image.colorSpace?.name as String?) ?? "icc"
        let dstCS = (colorSpace.name as String?) ?? "icc"

        return buffer.withUnsafeBufferPointer { ptr -> SampledAppearance? in
            guard let base = ptr.baseAddress else { return nil }
            return analyzePixelBuffer(
                baseAddress: base,
                bytesPerRow: bytesPerRow,
                width: w,
                height: h,
                isBGRA: false,
                stripWidthPt: stripWidthPt,
                xStartFrac: stripStartFrac,
                xEndFrac: stripEndFrac,
                windowFracs: windowFracs,
                colorSpace: colorSpace,
                colorSpaceTag: "src=\(srcCS) dst=\(dstCS)",
                glyphPolarity: glyphPolarity,
                applyContrastGuard: applyContrastGuard,
                horizontalSpread: horizontalSpread,
                brightnessCap: brightnessCap,
                canvasAnchor: canvasAnchor,
                canvasAnchorStrength: canvasAnchorStrength
            )
        }
    }

    /// Zero-copy, zero-`CGColor` 64-stop two-stage localized horizontal color profile analyzer shared by
    /// SCScreenshotManager (32BGRA/RGBA) and LiveColorStream (32BGRA).
    static func analyzePixelBuffer(
        baseAddress: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        width w: Int,
        height h: Int,
        isBGRA: Bool,
        stripWidthPt: CGFloat,
        xStartFrac: CGFloat,
        xEndFrac: CGFloat,
        windowFracs: [ClosedRange<CGFloat>] = [],
        colorSpace: CGColorSpace,
        colorSpaceTag: String = "",
        glyphPolarity: MenuBarGlyphPolarity = .lightText,
        applyContrastGuard: Bool = true,
        horizontalSpread: Double = TuningParameters.defaults.horizontalSpread,
        brightnessCap: Double = TuningParameters.defaults.brightnessCap,
        canvasAnchor: CanvasColorAnchor? = nil,
        canvasAnchorStrength: Double = TuningParameters.defaults.canvasAnchor
    ) -> SampledAppearance? {
        var scratch = AnalysisScratch()
        return analyzePixelBuffer(
            baseAddress: baseAddress,
            bytesPerRow: bytesPerRow,
            width: w,
            height: h,
            isBGRA: isBGRA,
            stripWidthPt: stripWidthPt,
            xStartFrac: xStartFrac,
            xEndFrac: xEndFrac,
            windowFracs: windowFracs,
            colorSpace: colorSpace,
            colorSpaceTag: colorSpaceTag,
            glyphPolarity: glyphPolarity,
            applyContrastGuard: applyContrastGuard,
            horizontalSpread: horizontalSpread,
            brightnessCap: brightnessCap,
            canvasAnchor: canvasAnchor,
            canvasAnchorStrength: canvasAnchorStrength,
            scratch: &scratch
        )
    }

    static func analyzePixelBuffer(
        baseAddress: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        width w: Int,
        height h: Int,
        isBGRA: Bool,
        stripWidthPt: CGFloat,
        xStartFrac: CGFloat,
        xEndFrac: CGFloat,
        windowFracs: [ClosedRange<CGFloat>] = [],
        colorSpace: CGColorSpace,
        colorSpaceTag: String = "",
        glyphPolarity: MenuBarGlyphPolarity = .lightText,
        applyContrastGuard: Bool = true,
        horizontalSpread: Double = TuningParameters.defaults.horizontalSpread,
        brightnessCap: Double = TuningParameters.defaults.brightnessCap,
        canvasAnchor: CanvasColorAnchor? = nil,
        canvasAnchorStrength: Double = TuningParameters.defaults.canvasAnchor,
        scratch: inout AnalysisScratch
    ) -> SampledAppearance? {
        _ = colorSpace
        guard w >= 16, h >= 2, bytesPerRow >= w * 4 else { return nil }

        let rOff = isBGRA ? 2 : 0
        let gOff = 1
        let bOff = isBGRA ? 0 : 2
        let aOff = 3
        let inv255: Float = 1.0 / 255.0

        let pxPerPt = Double(w) / max(1.0, Double(stripWidthPt))
        let rawMargin = max(4, Int(round(20.0 * pxPerPt)))

        // Step 1: Per-column top-weighted vertical anticipation average.
        // Top rows near y = 2..4pt carry ~65% weight; lower anticipation rows y = 5..8pt carry ~35%.
        AnalysisScratch.resizeUninitialized(&scratch.colR, to: w, default: 0)
        AnalysisScratch.resizeUninitialized(&scratch.colG, to: w, default: 0)
        AnalysisScratch.resizeUninitialized(&scratch.colB, to: w, default: 0)
        AnalysisScratch.resize(&scratch.colValid, to: w, filling: false)

        AnalysisScratch.resizeUninitialized(&scratch.rowWeights, to: h, default: 0)
        var rowWeightSum: Float = 0.0
        let invH: Float = 1.0 / Float(max(1, h))
        for y in 0..<h {
            let wy = expf(-Float(y) * invH * 1.4)
            scratch.rowWeights[y] = wy
            rowWeightSum += wy
        }
        let invRowWeightSum: Float = 1.0 / max(1e-9, rowWeightSum)
        for y in 0..<h {
            scratch.rowWeights[y] *= invRowWeightSum
        }

        let spanFrac = max(0.0001, Double(xEndFrac - xStartFrac))
        let startFrac = Double(xStartFrac)

        if windowFracs.count <= 1 {
            // Single-window fast path: trim outer ~20pt rounded-corner margins and clamp outward.
            let xMargin = min(rawMargin, max(1, (w - 4) / 4))
            let xStart = xMargin
            let xEnd = w - xMargin
            guard xStart < xEnd else { return nil }

            for x in xStart..<xEnd {
                var rAcc: Float = 0.0
                var gAcc: Float = 0.0
                var bAcc: Float = 0.0
                var wAcc: Float = 0.0
                for y in 0..<h {
                    let idx = y * bytesPerRow + x * 4
                    if baseAddress[idx + aOff] >= 220 {
                        let wy = scratch.rowWeights[y]
                        rAcc += Float(baseAddress[idx + rOff]) * inv255 * wy
                        gAcc += Float(baseAddress[idx + gOff]) * inv255 * wy
                        bAcc += Float(baseAddress[idx + bOff]) * inv255 * wy
                        wAcc += wy
                    }
                }
                if wAcc > 0 {
                    let invW = 1.0 / wAcc
                    scratch.colR[x] = rAcc * invW
                    scratch.colG[x] = gAcc * invW
                    scratch.colB[x] = bAcc * invW
                    scratch.colValid[x] = true
                }
            }

            var lastValid = -1
            for x in xStart..<xEnd {
                if scratch.colValid[x] {
                    if lastValid == -1 && x > xStart {
                        for fill in xStart..<x {
                            scratch.colR[fill] = scratch.colR[x]
                            scratch.colG[fill] = scratch.colG[x]
                            scratch.colB[fill] = scratch.colB[x]
                            scratch.colValid[fill] = true
                        }
                    }
                    lastValid = x
                } else if lastValid >= 0 {
                    scratch.colR[x] = scratch.colR[lastValid]
                    scratch.colG[x] = scratch.colG[lastValid]
                    scratch.colB[x] = scratch.colB[lastValid]
                    scratch.colValid[x] = true
                }
            }
            guard lastValid >= 0 else { return nil }

            for x in 0..<xStart {
                scratch.colR[x] = scratch.colR[xStart]
                scratch.colG[x] = scratch.colG[xStart]
                scratch.colB[x] = scratch.colB[xStart]
            }
            for x in xEnd..<w {
                scratch.colR[x] = scratch.colR[xEnd - 1]
                scratch.colG[x] = scratch.colG[xEnd - 1]
                scratch.colB[x] = scratch.colB[xEnd - 1]
            }
        } else {
            // Multi-window Split View / tiled path:
            // Assign each column to its frontmost owning window, trim each window's own
            // rounded-corner margins independently (clamping each window's corner to its own
            // interior), and smoothly bridge any inter-window desktop gap without wallpaper contamination.
            struct LocalWindowSpan {
                let pxStart: Int
                let pxEnd: Int
                let innerStart: Int
                let innerEnd: Int
            }

            let localSpans: [LocalWindowSpan] = windowFracs.compactMap { frac in
                let u0 = max(0.0, min(1.0, (Double(frac.lowerBound) - startFrac) / spanFrac))
                let u1 = max(u0, min(1.0, (Double(frac.upperBound) - startFrac) / spanFrac))
                let px0 = max(0, min(w - 1, Int(floor(u0 * Double(w)))))
                let px1 = max(px0, min(w, Int(ceil(u1 * Double(w)))))
                let winW = px1 - px0
                guard winW >= 4 else { return nil }
                let m = min(rawMargin, max(1, (winW - 2) / 4))
                let in0 = min(px1 - 1, px0 + m)
                let in1 = max(in0 + 1, px1 - m)
                return LocalWindowSpan(pxStart: px0, pxEnd: px1, innerStart: in0, innerEnd: in1)
            }
            guard !localSpans.isEmpty else { return nil }

            AnalysisScratch.resize(&scratch.colOwner, to: w, filling: -1)
            AnalysisScratch.resize(&scratch.colIsInterior, to: w, filling: false)
            for x in 0..<w {
                for (winIdx, span) in localSpans.enumerated() {
                    if x >= span.pxStart && x < span.pxEnd {
                        scratch.colOwner[x] = winIdx
                        scratch.colIsInterior[x] = (x >= span.innerStart && x < span.innerEnd)
                        break
                    }
                }
            }

            // Sample valid interior columns per owning window.
            for x in 0..<w where scratch.colOwner[x] >= 0 && scratch.colIsInterior[x] {
                var rAcc: Float = 0.0
                var gAcc: Float = 0.0
                var bAcc: Float = 0.0
                var wAcc: Float = 0.0
                for y in 0..<h {
                    let idx = y * bytesPerRow + x * 4
                    if baseAddress[idx + aOff] >= 220 {
                        let wy = scratch.rowWeights[y]
                        rAcc += Float(baseAddress[idx + rOff]) * inv255 * wy
                        gAcc += Float(baseAddress[idx + gOff]) * inv255 * wy
                        bAcc += Float(baseAddress[idx + bOff]) * inv255 * wy
                        wAcc += wy
                    }
                }
                if wAcc > 0 {
                    let invW = 1.0 / wAcc
                    scratch.colR[x] = rAcc * invW
                    scratch.colG[x] = gAcc * invW
                    scratch.colB[x] = bAcc * invW
                    scratch.colValid[x] = true
                }
            }

            // Fill each window's corner margins strictly from that same window's interior edge.
            for (winIdx, span) in localSpans.enumerated() {
                var firstValid = -1
                for x in span.pxStart..<span.pxEnd where scratch.colOwner[x] == winIdx && scratch.colValid[x] {
                    firstValid = x
                    break
                }
                guard firstValid >= 0 else { continue }

                // Fill forward inside the same window
                var nearest = firstValid
                for x in span.pxStart..<span.pxEnd where scratch.colOwner[x] == winIdx {
                    if scratch.colValid[x] {
                        nearest = x
                    } else if x < firstValid {
                        scratch.colR[x] = scratch.colR[firstValid]
                        scratch.colG[x] = scratch.colG[firstValid]
                        scratch.colB[x] = scratch.colB[firstValid]
                        scratch.colValid[x] = true
                    } else {
                        scratch.colR[x] = scratch.colR[nearest]
                        scratch.colG[x] = scratch.colG[nearest]
                        scratch.colB[x] = scratch.colB[nearest]
                        scratch.colValid[x] = true
                    }
                }
            }

            // Smoothly bridge any inter-window desktop gaps between neighboring valid window edges.
            var anyValid = false
            for x in 0..<w where scratch.colValid[x] {
                anyValid = true
                break
            }
            guard anyValid else { return nil }

            AnalysisScratch.resize(&scratch.leftValid, to: w, filling: -1)
            AnalysisScratch.resize(&scratch.rightValid, to: w, filling: -1)
            var seen = -1
            for x in 0..<w {
                if scratch.colValid[x] { seen = x }
                scratch.leftValid[x] = seen
            }
            seen = -1
            for x in stride(from: w - 1, through: 0, by: -1) {
                if scratch.colValid[x] { seen = x }
                scratch.rightValid[x] = seen
            }
            for x in 0..<w where !scratch.colValid[x] {
                let l = scratch.leftValid[x]
                let r = scratch.rightValid[x]
                if l >= 0 && r >= 0 && r > l {
                    let t = Float(x - l) / Float(r - l)
                    let invT: Float = 1.0 - t
                    scratch.colR[x] = scratch.colR[l] * invT + scratch.colR[r] * t
                    scratch.colG[x] = scratch.colG[l] * invT + scratch.colG[r] * t
                    scratch.colB[x] = scratch.colB[l] * invT + scratch.colB[r] * t
                } else if l >= 0 {
                    scratch.colR[x] = scratch.colR[l]
                    scratch.colG[x] = scratch.colG[l]
                    scratch.colB[x] = scratch.colB[l]
                } else if r >= 0 {
                    scratch.colR[x] = scratch.colR[r]
                    scratch.colG[x] = scratch.colG[r]
                    scratch.colB[x] = scratch.colB[r]
                }
            }
        }

        // Step 2: Bin into 64 evenly spaced display-width anchors (0...1).
        let stopCount = profileStopCount
        AnalysisScratch.resizeUninitialized(&scratch.binR, to: stopCount, default: 0)
        AnalysisScratch.resizeUninitialized(&scratch.binG, to: stopCount, default: 0)
        AnalysisScratch.resizeUninitialized(&scratch.binB, to: stopCount, default: 0)

        let halfBinPx = max(1, Int(round(Double(w) / Double(stopCount * 2))))

        for i in 0..<stopCount {
            let loc = Double(i) / Double(stopCount - 1)
            let localU = max(0.0, min(1.0, (loc - startFrac) / spanFrac))
            let centerPx = Int(round(localU * Double(w - 1)))
            let c0 = max(0, centerPx - halfBinPx)
            let c1 = min(w - 1, centerPx + halfBinPx)
            var sumR: Float = 0.0
            var sumG: Float = 0.0
            var sumB: Float = 0.0
            let invCnt: Float = 1.0 / Float(c1 - c0 + 1)
            for x in c0...c1 {
                sumR += scratch.colR[x]
                sumG += scratch.colG[x]
                sumB += scratch.colB[x]
            }
            scratch.binR[i] = sumR * invCnt
            scratch.binG[i] = sumG * invCnt
            scratch.binB[i] = sumB * invCnt
        }

        let cap = Float(TuningParameters.clamp(
            brightnessCap,
            to: TuningParameters.brightnessCapRange,
            fallback: TuningParameters.defaults.brightnessCap
        ))
        let knee: Float = max(0.28, cap - 0.12)
        let skipCap = (cap >= 0.99)
        let mistR: Float = 0.84
        let mistG: Float = 0.84
        let mistB: Float = 0.86
        let mistLuma: Float = 0.2126 * mistR + 0.7152 * mistG + 0.0722 * mistB

        // Continuous Uniform Solid Top-Bar Factor (0..1) for single-window chrome:
        // Smoothly locks exact solid black/gray/white headers (solidStrength = 1.0) while blending
        // seamlessly into the 64-stop contour (0.0) when colorful content scrolls into the top edge.
        @inline(__always)
        func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
            let t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
            return t * t * (3.0 - 2.0 * t)
        }

        var solidStrength = 0.0
        var solidRawVec = SIMD3<Float>(0, 0, 0)
        var solidBarVec = SIMD3<Float>(0, 0, 0)

        if windowFracs.count <= 1 {
            AnalysisScratch.resizeUninitialized(&scratch.sortedScratch, to: stopCount, default: 0)
            let mid = stopCount / 2

            for i in 0..<stopCount { scratch.sortedScratch[i] = scratch.binR[i] }
            scratch.sortedScratch.sort()
            let medR = max(0.0, min(1.0, (scratch.sortedScratch[mid - 1] + scratch.sortedScratch[mid]) * 0.5))

            for i in 0..<stopCount { scratch.sortedScratch[i] = scratch.binG[i] }
            scratch.sortedScratch.sort()
            let medG = max(0.0, min(1.0, (scratch.sortedScratch[mid - 1] + scratch.sortedScratch[mid]) * 0.5))

            for i in 0..<stopCount { scratch.sortedScratch[i] = scratch.binB[i] }
            scratch.sortedScratch.sort()
            let medB = max(0.0, min(1.0, (scratch.sortedScratch[mid - 1] + scratch.sortedScratch[mid]) * 0.5))

            AnalysisScratch.resizeUninitialized(&scratch.binLumas, to: stopCount, default: 0)
            var inliers = 0
            var curOutlierRun = 0
            var maxOutlierRun = 0
            let inlierRadius: Float = 0.018 // ~4.6/255 per channel so dark gradients & sidebars stay intact
            for i in 0..<stopCount {
                let dr = abs(scratch.binR[i] - medR)
                let dg = abs(scratch.binG[i] - medG)
                let db = abs(scratch.binB[i] - medB)
                if max(dr, max(dg, db)) <= inlierRadius {
                    inliers += 1
                    curOutlierRun = 0
                } else {
                    curOutlierRun += 1
                    if curOutlierRun > maxOutlierRun { maxOutlierRun = curOutlierRun }
                }
                scratch.binLumas[i] = 0.2126 * scratch.binR[i] + 0.7152 * scratch.binG[i] + 0.0722 * scratch.binB[i]
            }
            scratch.binLumas.sort()
            let p05 = Double(scratch.binLumas[min(stopCount - 1, Int(Double(stopCount - 1) * 0.05))])
            let p95 = Double(scratch.binLumas[min(stopCount - 1, Int(Double(stopCount - 1) * 0.95))])
            let spread = p95 - p05
            let inlierRatio = Double(inliers) / Double(stopCount)

            // Reject solid lock whenever a contiguous region (>= 4 stops = 6.25% width, e.g. app sidebar)
            // diverges from the median so left-right spatial continuity is never flattened.
            if maxOutlierRun >= 4 {
                solidStrength = 0.0
            } else {
                let inlierW = smoothstep(0.88, 0.96, inlierRatio)
                let spreadW = 1.0 - smoothstep(0.024, 0.050, spread)
                solidStrength = inlierW * spreadW
            }

            if solidStrength > 0.001 {
                let rawLuma: Float = 0.2126 * medR + 0.7152 * medG + 0.0722 * medB
                let sBarR: Float
                let sBarG: Float
                let sBarB: Float
                if !applyContrastGuard {
                    sBarR = medR; sBarG = medG; sBarB = medB
                } else {
                    switch glyphPolarity {
                    case .lightText:
                        if !skipCap && rawLuma > cap {
                            let (dr, dg, db) = Self.dimPreservingChromaFloat(
                                r: medR, g: medG, b: medB,
                                luma: rawLuma,
                                targetLuma: cap
                            )
                            sBarR = dr; sBarG = dg; sBarB = db
                        } else {
                            sBarR = medR; sBarG = medG; sBarB = medB
                        }
                    case .darkText:
                        if rawLuma < 0.56 {
                            let targetLuma: Float = max(0.56, 0.62 - (0.62 - rawLuma) * 0.12)
                            let t: Float = max(0.0, min(1.0, (targetLuma - rawLuma) / max(0.0001, mistLuma - rawLuma)))
                            sBarR = max(0.0, min(1.0, medR + t * (mistR - medR)))
                            sBarG = max(0.0, min(1.0, medG + t * (mistG - medG)))
                            sBarB = max(0.0, min(1.0, medB + t * (mistB - medB)))
                        } else {
                            sBarR = medR; sBarG = medG; sBarB = medB
                        }
                    }
                }
                solidRawVec = SIMD3<Float>(medR, medG, medB)
                solidBarVec = SIMD3<Float>(sBarR, sBarG, sBarB)

                if solidStrength >= 0.999 {
                    let rawHex = hexString(r: Double(medR), g: Double(medG), b: Double(medB))
                    let appliedHex = hexString(r: Double(sBarR), g: Double(sBarG), b: Double(sBarB))
                    let barSig = quantizedRGBKey(solidBarVec)
                    let rawSig = quantizedRGBKey(solidRawVec)
                    let cornerVec = applyContrastGuard ? solidBarVec : solidRawVec
                    let cornerSig = applyContrastGuard ? barSig : rawSig

                    let debug = String(
                        format: "solid-lock luma=%.3f spread=%.3f raw=%@ applied=%@",
                        Double(rawLuma), spread, rawHex, appliedHex
                    ) + (colorSpaceTag.isEmpty ? "" : " \(colorSpaceTag)")

                    return SampledAppearance(
                        barRGB: Array(repeating: solidBarVec, count: stopCount),
                        cornerRGB: Array(repeating: cornerVec, count: stopCount),
                        barSignature: Array(repeating: barSig, count: stopCount),
                        cornerSignature: Array(repeating: cornerSig, count: stopCount),
                        primaryRGB: solidBarVec,
                        averageLuminance: CGFloat(rawLuma),
                        primaryHex: rawHex,
                        appliedHex: appliedHex,
                        debugSummary: debug,
                        solidStrength: 1.0
                    )
                }
            }
        }

        // Step 3: Two-Stage 64-Stop Continuous Gaussian Ambient Contour Profile.
        let barSigma = Float(TuningParameters.clamp(
            horizontalSpread,
            to: TuningParameters.horizontalSpreadRange,
            fallback: TuningParameters.defaults.horizontalSpread
        ))
        let seamSigma: Float = max(0.4, barSigma * 0.63)

        // Stage 1 (cornerRGB / seamRaw): seamSigma (default 1.89 stops at spread=3.0)
        // so isolated narrow highlights bloom softly and merge with neighbors.
        gaussianSmooth(scratch.binR, into: &scratch.stage1R, kernel: &scratch.gaussianKernel, sigma: seamSigma)
        gaussianSmooth(scratch.binG, into: &scratch.stage1G, kernel: &scratch.gaussianKernel, sigma: seamSigma)
        gaussianSmooth(scratch.binB, into: &scratch.stage1B, kernel: &scratch.gaussianKernel, sigma: seamSigma)

        // Stage 2 (barRGB / menuBar): barSigma (default 3.0 stops)
        // behind menu text/icons before contrast guard.
        gaussianSmooth(scratch.binR, into: &scratch.stage2R, kernel: &scratch.gaussianKernel, sigma: barSigma)
        gaussianSmooth(scratch.binG, into: &scratch.stage2G, kernel: &scratch.gaussianKernel, sigma: barSigma)
        gaussianSmooth(scratch.binB, into: &scratch.stage2B, kernel: &scratch.gaussianKernel, sigma: barSigma)

        // Step 4: Build Stage-1 unclamped cornerRGB + Stage-2 polarity-aware
        // hue-preserving contrast-protected barRGB (zero CGColor allocations).
        var barRGB: [SIMD3<Float>] = []
        var cornerRGB: [SIMD3<Float>] = []
        var barSignature: [UInt32] = []
        var cornerSignature: [UInt32] = []
        barRGB.reserveCapacity(stopCount)
        cornerRGB.reserveCapacity(stopCount)
        barSignature.reserveCapacity(stopCount)
        cornerSignature.reserveCapacity(stopCount)

        var rawLumaSum: Double = 0.0
        var minLuma: Float = 1.0
        var maxLuma: Float = 0.0
        let midIdx = stopCount / 2
        var appliedMidR: Float = 0.0
        var appliedMidG: Float = 0.0
        var appliedMidB: Float = 0.0

        let clampedAnchorStrength = TuningParameters.clamp(
            canvasAnchorStrength,
            to: TuningParameters.canvasAnchorRange,
            fallback: TuningParameters.defaults.canvasAnchor
        )
        let activeAnchor: CanvasColorAnchor? = (canvasAnchor?.stops.count == stopCount && clampedAnchorStrength > 0.001)
            ? canvasAnchor
            : nil
        let dynamicAnchorScale = max(0.0, 1.0 - solidStrength)
        let effectiveBarAnchorStrength = activeAnchor.map { clampedAnchorStrength * $0.confidence * dynamicAnchorScale } ?? 0.0
        let effectiveCornerAnchorStrength = applyContrastGuard
            ? (effectiveBarAnchorStrength * 0.55)
            : effectiveBarAnchorStrength
        let solidStrengthF = Float(solidStrength)

        for i in 0..<stopCount {
            var r1: Float = max(0.0, min(1.0, scratch.stage1R[i]))
            var g1: Float = max(0.0, min(1.0, scratch.stage1G[i]))
            var b1: Float = max(0.0, min(1.0, scratch.stage1B[i]))
            var r2: Float = max(0.0, min(1.0, scratch.stage2R[i]))
            var g2: Float = max(0.0, min(1.0, scratch.stage2G[i]))
            var b2: Float = max(0.0, min(1.0, scratch.stage2B[i]))

            if let anchor = activeAnchor, effectiveBarAnchorStrength > 0.001 {
                let anchorStop = anchor.stops[i]
                let fused1 = Self.fuseStopWithAnchor(
                    edge: SIMD3<Double>(Double(r1), Double(g1), Double(b1)),
                    anchor: anchorStop,
                    strength: effectiveCornerAnchorStrength
                )
                let fused2 = Self.fuseStopWithAnchor(
                    edge: SIMD3<Double>(Double(r2), Double(g2), Double(b2)),
                    anchor: anchorStop,
                    strength: effectiveBarAnchorStrength
                )
                r1 = Float(fused1.x); g1 = Float(fused1.y); b1 = Float(fused1.z)
                r2 = Float(fused2.x); g2 = Float(fused2.y); b2 = Float(fused2.z)
            }

            let luma1: Float = 0.2126 * r1 + 0.7152 * g1 + 0.0722 * b1
            rawLumaSum += Double(luma1)
            if luma1 < minLuma { minLuma = luma1 }
            if luma1 > maxLuma { maxLuma = luma1 }

            let luma2: Float = 0.2126 * r2 + 0.7152 * g2 + 0.0722 * b2

            let barR: Float
            let barG: Float
            let barB: Float
            if !applyContrastGuard {
                barR = r2
                barG = g2
                barB = b2
            } else {
                switch glyphPolarity {
                case .lightText:
                    if !skipCap && luma2 > knee {
                        let targetLuma: Float = min(cap, knee + (luma2 - knee) * 0.22)
                        let (dr, dg, db) = Self.dimPreservingChromaFloat(
                            r: r2,
                            g: g2,
                            b: b2,
                            luma: luma2,
                            targetLuma: targetLuma
                        )
                        barR = dr
                        barG = dg
                        barB = db
                    } else {
                        barR = r2
                        barG = g2
                        barB = b2
                    }
                case .darkText:
                    if luma2 < 0.56 {
                        let targetLuma: Float = max(0.56, 0.62 - (0.62 - luma2) * 0.12)
                        let t: Float = max(0.0, min(1.0, (targetLuma - luma2) / max(0.0001, mistLuma - luma2)))
                        barR = max(0.0, min(1.0, r2 + t * (mistR - r2)))
                        barG = max(0.0, min(1.0, g2 + t * (mistG - g2)))
                        barB = max(0.0, min(1.0, b2 + t * (mistB - b2)))
                    } else {
                        barR = r2
                        barG = g2
                        barB = b2
                    }
                }
            }

            let finalCornerR: Float
            let finalCornerG: Float
            let finalCornerB: Float
            let finalBarR: Float
            let finalBarG: Float
            let finalBarB: Float
            if solidStrength > 0.001 {
                let invS: Float = 1.0 - solidStrengthF
                let targetSolidCorner = applyContrastGuard ? solidBarVec : solidRawVec
                finalCornerR = max(0.0, min(1.0, r1 * invS + targetSolidCorner.x * solidStrengthF))
                finalCornerG = max(0.0, min(1.0, g1 * invS + targetSolidCorner.y * solidStrengthF))
                finalCornerB = max(0.0, min(1.0, b1 * invS + targetSolidCorner.z * solidStrengthF))
                finalBarR = max(0.0, min(1.0, barR * invS + solidBarVec.x * solidStrengthF))
                finalBarG = max(0.0, min(1.0, barG * invS + solidBarVec.y * solidStrengthF))
                finalBarB = max(0.0, min(1.0, barB * invS + solidBarVec.z * solidStrengthF))
            } else {
                finalCornerR = r1; finalCornerG = g1; finalCornerB = b1
                finalBarR = barR; finalBarG = barG; finalBarB = barB
            }

            if i == midIdx {
                appliedMidR = finalBarR
                appliedMidG = finalBarG
                appliedMidB = finalBarB
            }

            let cornerVec = SIMD3<Float>(finalCornerR, finalCornerG, finalCornerB)
            let barVec = SIMD3<Float>(finalBarR, finalBarG, finalBarB)
            cornerRGB.append(cornerVec)
            cornerSignature.append(quantizedRGBKey(cornerVec))
            barRGB.append(barVec)
            barSignature.append(quantizedRGBKey(barVec))
        }

        let rawAverageLuminance = CGFloat(rawLumaSum / Double(stopCount))
        let leftHex = hexString(r: Double(cornerRGB[0].x), g: Double(cornerRGB[0].y), b: Double(cornerRGB[0].z))
        let midHex = hexString(r: Double(cornerRGB[midIdx].x), g: Double(cornerRGB[midIdx].y), b: Double(cornerRGB[midIdx].z))
        let rightHex = hexString(r: Double(cornerRGB[stopCount - 1].x), g: Double(cornerRGB[stopCount - 1].y), b: Double(cornerRGB[stopCount - 1].z))
        let appliedMidHex = hexString(r: Double(appliedMidR), g: Double(appliedMidG), b: Double(appliedMidB))

        let anchorTag = effectiveBarAnchorStrength > 0.001
            ? String(format: " anchor=%d%%", Int(round(effectiveBarAnchorStrength * 100.0)))
            : ""
        let debug = String(
            format: "64-stop minL=%.3f maxL=%.3f left=%@ mid=%@ right=%@",
            Double(minLuma), Double(maxLuma), leftHex, midHex, rightHex
        ) + anchorTag + (colorSpaceTag.isEmpty ? "" : " \(colorSpaceTag)")

        return SampledAppearance(
            barRGB: barRGB,
            cornerRGB: cornerRGB,
            barSignature: barSignature,
            cornerSignature: cornerSignature,
            primaryRGB: barRGB[midIdx],
            averageLuminance: rawAverageLuminance,
            primaryHex: midHex,
            appliedHex: appliedMidHex,
            debugSummary: debug,
            solidStrength: solidStrength
        )
    }

    /// Lowers luminance from `luma` to `targetLuma` while preserving (and gently boosting within
    /// gamut) Rec.709 chroma `(rgb - luma)` so bright pastels/colors stay crisp rather than muddy gray.
    static func dimPreservingChroma(
        r: Double,
        g: Double,
        b: Double,
        luma: Double,
        targetLuma: Double
    ) -> (Double, Double, Double) {
        let clampedTarget = max(0.0, min(1.0, targetLuma))
        let dr = r - luma
        let dg = g - luma
        let db = b - luma
        let scale = clampedTarget / max(1e-6, luma)
        let desiredGain = 1.0 + max(0.0, 1.0 - scale) * 0.35

        var maxGain = desiredGain
        let eps = 1e-6
        if dr > eps {
            maxGain = min(maxGain, (1.0 - clampedTarget) / dr)
        } else if dr < -eps {
            maxGain = min(maxGain, clampedTarget / (-dr))
        }
        if dg > eps {
            maxGain = min(maxGain, (1.0 - clampedTarget) / dg)
        } else if dg < -eps {
            maxGain = min(maxGain, clampedTarget / (-dg))
        }
        if db > eps {
            maxGain = min(maxGain, (1.0 - clampedTarget) / db)
        } else if db < -eps {
            maxGain = min(maxGain, clampedTarget / (-db))
        }
        let gain = max(0.0, maxGain)
        return (
            max(0.0, min(1.0, clampedTarget + dr * gain)),
            max(0.0, min(1.0, clampedTarget + dg * gain)),
            max(0.0, min(1.0, clampedTarget + db * gain))
        )
    }

    @inline(__always)
    private static func dimPreservingChromaFloat(
        r: Float,
        g: Float,
        b: Float,
        luma: Float,
        targetLuma: Float
    ) -> (Float, Float, Float) {
        let clampedTarget: Float = max(0.0, min(1.0, targetLuma))
        let dr = r - luma
        let dg = g - luma
        let db = b - luma
        let scale = clampedTarget / max(1e-6, luma)
        let desiredGain: Float = 1.0 + max(0.0, 1.0 - scale) * 0.35

        var maxGain = desiredGain
        let eps: Float = 1e-6
        if dr > eps {
            maxGain = min(maxGain, (1.0 - clampedTarget) / dr)
        } else if dr < -eps {
            maxGain = min(maxGain, clampedTarget / (-dr))
        }
        if dg > eps {
            maxGain = min(maxGain, (1.0 - clampedTarget) / dg)
        } else if dg < -eps {
            maxGain = min(maxGain, clampedTarget / (-dg))
        }
        if db > eps {
            maxGain = min(maxGain, (1.0 - clampedTarget) / db)
        } else if db < -eps {
            maxGain = min(maxGain, clampedTarget / (-db))
        }
        let gain = max(0.0, maxGain)
        return (
            max(0.0, min(1.0, clampedTarget + dr * gain)),
            max(0.0, min(1.0, clampedTarget + dg * gain)),
            max(0.0, min(1.0, clampedTarget + db * gain))
        )
    }

    private static func gaussianSmooth(
        _ values: [Float],
        into out: inout [Float],
        kernel: inout [Float],
        sigma: Float
    ) {
        let count = values.count
        AnalysisScratch.resizeUninitialized(&out, to: count, default: 0)
        guard count > 0, sigma > 0 else {
            for i in 0..<count { out[i] = values[i] }
            return
        }

        let radius = Int(ceilf(3.0 * sigma))
        let kernelCount = radius * 2 + 1
        AnalysisScratch.resizeUninitialized(&kernel, to: kernelCount, default: 0)
        let denom: Float = 2.0 * sigma * sigma
        var kernelSum: Float = 0.0
        for k in -radius...radius {
            let fk = Float(k)
            let weight = expf(-(fk * fk) / denom)
            kernel[k + radius] = weight
            kernelSum += weight
        }
        let invSum: Float = 1.0 / kernelSum
        for idx in 0..<kernelCount {
            kernel[idx] *= invSum
        }

        for i in 0..<count {
            var acc: Float = 0.0
            for k in -radius...radius {
                let sampleIdx = max(0, min(count - 1, i + k))
                acc += values[sampleIdx] * kernel[k + radius]
            }
            out[i] = acc
        }
    }

    private static func gaussianSmoothDouble(
        _ values: [Double],
        into out: inout [Double],
        kernel: inout [Double],
        sigma: Double
    ) {
        let count = values.count
        AnalysisScratch.resizeUninitialized(&out, to: count, default: 0)
        guard count > 0, sigma > 0 else {
            for i in 0..<count { out[i] = values[i] }
            return
        }

        let radius = Int(ceil(3.0 * sigma))
        let kernelCount = radius * 2 + 1
        AnalysisScratch.resizeUninitialized(&kernel, to: kernelCount, default: 0)
        let denom = 2.0 * sigma * sigma
        var kernelSum = 0.0
        for k in -radius...radius {
            let weight = exp(-Double(k * k) / denom)
            kernel[k + radius] = weight
            kernelSum += weight
        }
        let invSum = 1.0 / kernelSum
        for idx in 0..<kernelCount {
            kernel[idx] *= invSum
        }

        for i in 0..<count {
            var acc = 0.0
            for k in -radius...radius {
                let sampleIdx = max(0, min(count - 1, i + k))
                acc += values[sampleIdx] * kernel[k + radius]
            }
            out[i] = acc
        }
    }

    static func quantizedRGBKey(r: Double, g: Double, b: Double) -> UInt32 {
        let ri = UInt32(max(0, min(255, Int(round(r * 255.0)))) >> 1)
        let gi = UInt32(max(0, min(255, Int(round(g * 255.0)))) >> 1)
        let bi = UInt32(max(0, min(255, Int(round(b * 255.0)))) >> 1)
        return (ri << 14) | (gi << 7) | bi
    }

    static func quantizedRGBKey(_ rgb: SIMD3<Float>) -> UInt32 {
        let ri = UInt32(max(0, min(255, Int(roundf(rgb.x * 255.0)))) >> 1)
        let gi = UInt32(max(0, min(255, Int(roundf(rgb.y * 255.0)))) >> 1)
        let bi = UInt32(max(0, min(255, Int(roundf(rgb.z * 255.0)))) >> 1)
        return (ri << 14) | (gi << 7) | bi
    }

    static func quantizedColorKey(_ color: CGColor) -> UInt32 {
        guard let comps = color.components, !comps.isEmpty else { return 0 }
        let ai = UInt32(max(0, min(255, Int(round(Double(color.alpha) * 255.0)))) >> 1)
        let rgbKey: UInt32
        if comps.count >= 3 {
            rgbKey = quantizedRGBKey(r: Double(comps[0]), g: Double(comps[1]), b: Double(comps[2]))
        } else {
            let g = Double(comps[0])
            rgbKey = quantizedRGBKey(r: g, g: g, b: g)
        }
        return (ai << 21) | rgbKey
    }

    private static func hexString(r: Double, g: Double, b: Double) -> String {
        String(
            format: "#%02X%02X%02X",
            max(0, min(255, Int(round(r * 255.0)))),
            max(0, min(255, Int(round(g * 255.0)))),
            max(0, min(255, Int(round(b * 255.0))))
        )
    }
}
