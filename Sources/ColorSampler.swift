import AppKit
import CoreGraphics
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
    let cgBounds: CGRect
}

struct DisplayWindowSnapshot {
    let topWindows: [TopWindowCandidate]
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

struct SampledAppearance {
    /// 64 evenly spaced stops (0...1) raw RGB channels for temporal EMA blending.
    let barRGB: [SIMD3<Double>]
    let cornerRGB: [SIMD3<Double>]
    /// 64 evenly spaced stops (0...1) with Stage-2 calm smoothing and polarity-aware
    /// hue-preserving contrast protection (or Stage-2 unclamped stops when contrast guard is disabled).
    let barColors: [CGColor]
    /// 64 evenly spaced Stage-1 localized contour stops for exact seam & under-corner continuity.
    let cornerColors: [CGColor]
    /// Quantized (>> 1) 64-stop signatures for O(1) render-state diffing.
    let barSignature: [UInt32]
    let cornerSignature: [UInt32]
    let primaryColor: CGColor
    let averageLuminance: CGFloat
    let primaryHex: String
    let appliedHex: String
    let debugSummary: String

    static func meanLuminance(of stops: [SIMD3<Double>], fallback: CGFloat) -> Double {
        guard !stops.isEmpty else { return Double(fallback) }
        var sum = 0.0
        for rgb in stops {
            sum += 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
        }
        return sum / Double(stops.count)
    }

    /// Returns corner backing colors unified toward `barColors` as `seamRawOpacity` approaches 0,
    /// eliminating the bright-triangle step below a contrast-dimmed menu bar.
    func cornerProfile(
        seamRawOpacity: CGFloat,
        colorSpace: CGColorSpace
    ) -> (rgb: [SIMD3<Double>], colors: [CGColor], signature: [UInt32]) {
        if seamRawOpacity >= 0.995 {
            return (cornerRGB, cornerColors, cornerSignature)
        }
        if seamRawOpacity <= 0.005 || barRGB.count != cornerRGB.count || barRGB.isEmpty {
            return (barRGB, barColors, barSignature)
        }
        let w = Double(max(0.0, min(1.0, seamRawOpacity)))
        let invW = 1.0 - w
        var rgbOut: [SIMD3<Double>] = []
        var colors: [CGColor] = []
        var sig: [UInt32] = []
        rgbOut.reserveCapacity(barRGB.count)
        colors.reserveCapacity(barRGB.count)
        sig.reserveCapacity(barRGB.count)
        for i in 0..<barRGB.count {
            let b = barRGB[i]
            let c = cornerRGB[i]
            let r = max(0.0, min(1.0, b.x * invW + c.x * w))
            let g = max(0.0, min(1.0, b.y * invW + c.y * w))
            let bl = max(0.0, min(1.0, b.z * invW + c.z * w))
            guard let cg = CGColor(
                colorSpace: colorSpace,
                components: [CGFloat(r), CGFloat(g), CGFloat(bl), 1.0]
            ) else {
                return (barRGB, barColors, barSignature)
            }
            rgbOut.append(SIMD3<Double>(r, g, bl))
            colors.append(cg)
            sig.append(ColorSampler.quantizedRGBKey(r: r, g: g, b: bl))
        }
        return (rgbOut, colors, sig)
    }

    func blended(
        toward target: SampledAppearance,
        factor: Double,
        colorSpace: CGColorSpace
    ) -> SampledAppearance {
        let count = barRGB.count
        guard factor < 1.0,
              count > 0,
              count == target.barRGB.count,
              count == cornerRGB.count,
              count == target.cornerRGB.count
        else {
            return target
        }

        let f = max(0.0, min(1.0, factor))
        let oneMinusF = 1.0 - f
        let snapThreshold = 1.5 / 255.0

        var nextBarRGB: [SIMD3<Double>] = []
        var nextCornerRGB: [SIMD3<Double>] = []
        nextBarRGB.reserveCapacity(count)
        nextCornerRGB.reserveCapacity(count)

        var maxDiff = 0.0
        for i in 0..<count {
            let pb = barRGB[i]
            let tb = target.barRGB[i]
            let cb = SIMD3<Double>(
                max(0.0, min(1.0, pb.x * oneMinusF + tb.x * f)),
                max(0.0, min(1.0, pb.y * oneMinusF + tb.y * f)),
                max(0.0, min(1.0, pb.z * oneMinusF + tb.z * f))
            )

            let pc = cornerRGB[i]
            let tc = target.cornerRGB[i]
            let cc = SIMD3<Double>(
                max(0.0, min(1.0, pc.x * oneMinusF + tc.x * f)),
                max(0.0, min(1.0, pc.y * oneMinusF + tc.y * f)),
                max(0.0, min(1.0, pc.z * oneMinusF + tc.z * f))
            )

            maxDiff = max(
                maxDiff,
                abs(tb.x - cb.x), abs(tb.y - cb.y), abs(tb.z - cb.z),
                abs(tc.x - cc.x), abs(tc.y - cc.y), abs(tc.z - cc.z)
            )
            nextBarRGB.append(cb)
            nextCornerRGB.append(cc)
        }

        if maxDiff <= snapThreshold {
            return target
        }

        var nextBarColors: [CGColor] = []
        var nextCornerColors: [CGColor] = []
        var nextBarSig: [UInt32] = []
        var nextCornerSig: [UInt32] = []
        nextBarColors.reserveCapacity(count)
        nextCornerColors.reserveCapacity(count)
        nextBarSig.reserveCapacity(count)
        nextCornerSig.reserveCapacity(count)

        for i in 0..<count {
            let cb = nextBarRGB[i]
            let cc = nextCornerRGB[i]
            guard
                let barCG = CGColor(
                    colorSpace: colorSpace,
                    components: [CGFloat(cb.x), CGFloat(cb.y), CGFloat(cb.z), 1.0]
                ),
                let cornerCG = CGColor(
                    colorSpace: colorSpace,
                    components: [CGFloat(cc.x), CGFloat(cc.y), CGFloat(cc.z), 1.0]
                )
            else {
                return target
            }
            nextBarColors.append(barCG)
            nextCornerColors.append(cornerCG)
            nextBarSig.append(ColorSampler.quantizedRGBKey(r: cb.x, g: cb.y, b: cb.z))
            nextCornerSig.append(ColorSampler.quantizedRGBKey(r: cc.x, g: cc.y, b: cc.z))
        }

        return SampledAppearance(
            barRGB: nextBarRGB,
            cornerRGB: nextCornerRGB,
            barColors: nextBarColors,
            cornerColors: nextCornerColors,
            barSignature: nextBarSig,
            cornerSignature: nextCornerSig,
            primaryColor: target.primaryColor,
            averageLuminance: target.averageLuminance,
            primaryHex: target.primaryHex,
            appliedHex: target.appliedHex,
            debugSummary: target.debugSummary
        )
    }

    static func solid(
        cgColor: CGColor,
        luminance: CGFloat,
        hex: String,
        appliedHex: String? = nil,
        debugSummary: String = "64-stop solid"
    ) -> SampledAppearance {
        let count = ColorSampler.profileStopCount
        let sig = ColorSampler.quantizedColorKey(cgColor)
        let rgb: SIMD3<Double>
        if let comps = cgColor.components, !comps.isEmpty {
            if comps.count >= 3 {
                rgb = SIMD3<Double>(Double(comps[0]), Double(comps[1]), Double(comps[2]))
            } else {
                let g = Double(comps[0])
                rgb = SIMD3<Double>(g, g, g)
            }
        } else {
            rgb = .zero
        }
        return SampledAppearance(
            barRGB: Array(repeating: rgb, count: count),
            cornerRGB: Array(repeating: rgb, count: count),
            barColors: Array(repeating: cgColor, count: count),
            cornerColors: Array(repeating: cgColor, count: count),
            barSignature: Array(repeating: sig, count: count),
            cornerSignature: Array(repeating: sig, count: count),
            primaryColor: cgColor,
            averageLuminance: luminance,
            primaryHex: hex,
            appliedHex: appliedHex ?? hex,
            debugSummary: debugSummary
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

    static func snapshot(on geom: ScreenGeometry) -> DisplayWindowSnapshot {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return DisplayWindowSnapshot(
                topWindows: [],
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

            let candidate = TopWindowCandidate(
                windowID: winID,
                ownerPID: pid,
                ownerName: ownerName.isEmpty ? "App" : ownerName,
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

        return DisplayWindowSnapshot(
            topWindows: topResults,
            bottomWindows: bottomResults,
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
    }

    private var filterCache: [CGDirectDisplayID: CachedFilter] = [:]

    func invalidateFilters() {
        filterCache.removeAll()
    }

    private func getOrBuildFilter(
        for displayID: CGDirectDisplayID,
        activeOverlayPIDs: Set<pid_t>
    ) async throws -> SCContentFilter? {
        if let cached = filterCache[displayID], activeOverlayPIDs.isSubset(of: cached.excludedPIDs) {
            return cached.filter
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
        filterCache[displayID] = CachedFilter(filter: filter, excludedPIDs: excludedPIDs)

        #if DEBUG
        let diagLines = excludedApps
            .map { "\($0.bundleIdentifier) (pid=\($0.processID))" }
            .sorted()
            .joined(separator: "\n") + "\n"
        try? diagLines.write(toFile: "/tmp/melisma_excluded.txt", atomically: true, encoding: .utf8)
        #endif

        return filter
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

    struct WallpaperLuminanceSample: Sendable {
        let mean: CGFloat
        let p85: CGFloat
    }

    /// Lightweight one-shot wallpaper luminance sample inside the menu bar strip (`y = 4 .. menuBarHeight - 4`)
    /// returning both overall mean (for secondary-display polarity) and column p85 (for localized bright-spot bleed).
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
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = targetColorSpace.name ?? CGColorSpace.displayP3

        guard let cgImage = await captureImage(displayID: displayID, configuration: config) else {
            return nil
        }

        let w = cgImage.width
        let h = cgImage.height
        guard w >= 1, h >= 1 else { return nil }

        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * h)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: &buffer,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: targetColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .none
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var lumaSum = 0.0
        var count = 0
        var colLumas: [Double] = []
        colLumas.reserveCapacity(w)
        for x in 0..<w {
            var colSum = 0.0
            var colCount = 0
            for y in 0..<h {
                let idx = y * bytesPerRow + x * 4
                let a = buffer[idx + 3]
                guard a > 0 else { continue }
                let r = Double(buffer[idx]) / 255.0
                let g = Double(buffer[idx + 1]) / 255.0
                let b = Double(buffer[idx + 2]) / 255.0
                let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
                lumaSum += l
                count += 1
                colSum += l
                colCount += 1
            }
            if colCount > 0 {
                colLumas.append(colSum / Double(colCount))
            }
        }
        guard count > 0, !colLumas.isEmpty else { return nil }
        colLumas.sort()
        let p85Idx = min(colLumas.count - 1, max(0, Int(Double(colLumas.count - 1) * 0.85)))
        return WallpaperLuminanceSample(
            mean: CGFloat(lumaSum / Double(count)),
            p85: CGFloat(colLumas[p85Idx])
        )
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
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = targetColorSpace.name ?? CGColorSpace.displayP3

        guard let cgImage = await captureImage(
            displayID: displayID,
            configuration: config,
            activeOverlayPIDs: activeOverlayPIDs
        ) else {
            return nil
        }

        let winStartFrac = max(0, min(1, unionMinX / screenCGFrame.width))
        let winEndFrac = max(winStartFrac, min(1, unionMaxX / screenCGFrame.width))

        return Self.extractCanvasAnchor(
            from: cgImage,
            xStartFrac: winStartFrac,
            xEndFrac: winEndFrac,
            windowFracs: windowFracs,
            colorSpace: targetColorSpace
        )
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
        guard w >= 8, h >= 6, bytesPerRow >= w * 4 else { return nil }

        let rOff = isBGRA ? 2 : 0
        let gOff = 1
        let bOff = isBGRA ? 0 : 2
        let aOff = 3

        let pixelCount = w * h
        var pR = [Double](repeating: 0, count: pixelCount)
        var pG = [Double](repeating: 0, count: pixelCount)
        var pB = [Double](repeating: 0, count: pixelCount)
        var pValid = [Bool](repeating: false, count: pixelCount)

        for y in 0..<h {
            let rowBase = y * bytesPerRow
            let outRow = y * w
            for x in 0..<w {
                let idx = rowBase + x * 4
                if baseAddress[idx + aOff] >= 220 {
                    pR[outRow + x] = Double(baseAddress[idx + rOff]) / 255.0
                    pG[outRow + x] = Double(baseAddress[idx + gOff]) / 255.0
                    pB[outRow + x] = Double(baseAddress[idx + bOff]) / 255.0
                    pValid[outRow + x] = true
                }
            }
        }

        // Per-pixel flatness weight combining 1-step and 2-step 4-neighbor RGB gradients.
        // Solid UI canvas scores ~1.0; smooth photo gradients drop quickly; textured media drops near 0.
        var flatW = [Double](repeating: 0, count: pixelCount)
        for y in 0..<h {
            let yU1 = max(0, y - 1)
            let yD1 = min(h - 1, y + 1)
            let yU2 = max(0, y - 2)
            let yD2 = min(h - 1, y + 2)
            for x in 0..<w {
                let i = y * w + x
                guard pValid[i] else { continue }
                let r = pR[i], g = pG[i], b = pB[i]
                let xL1 = max(0, x - 1)
                let xR1 = min(w - 1, x + 1)
                let xL2 = max(0, x - 2)
                let xR2 = min(w - 1, x + 2)

                @inline(__always)
                func diff(_ nx: Int, _ ny: Int) -> Double {
                    let ni = ny * w + nx
                    return abs(r - pR[ni]) + abs(g - pG[ni]) + abs(b - pB[ni])
                }

                let grad1 = (diff(xL1, y) + diff(xR1, y) + diff(x, yU1) + diff(x, yD1)) * 0.25
                let grad2 = (diff(xL2, y) + diff(xR2, y) + diff(x, yU2) + diff(x, yD2)) * 0.25
                let grad = 0.65 * grad1 + 0.35 * grad2
                flatW[i] = exp(-grad * 28.0)
            }
        }

        let spanFrac = max(0.0001, Double(xEndFrac - xStartFrac))
        let startFrac = Double(xStartFrac)

        // Assign each column to its frontmost owning window (windowFracs is front-to-back Z-order),
        // then build disjoint contiguous column runs per window so background windows never overwrite
        // frontmost windows while Split View panes stay strictly isolated.
        var winRanges: [Range<Int>] = []
        if windowFracs.count > 1 {
            var colOwner = [Int](repeating: -1, count: w)
            for (winIdx, wf) in windowFracs.enumerated() {
                let u0 = max(0.0, min(1.0, (Double(wf.lowerBound) - startFrac) / spanFrac))
                let u1 = max(u0, min(1.0, (Double(wf.upperBound) - startFrac) / spanFrac))
                let x0 = max(0, min(w - 1, Int(floor(u0 * Double(w)))))
                let x1 = max(x0 + 1, min(w, Int(ceil(u1 * Double(w)))))
                for x in x0..<x1 where colOwner[x] == -1 {
                    colOwner[x] = winIdx
                }
            }
            var runStart = 0
            while runStart < w {
                let owner = colOwner[runStart]
                var runEnd = runStart + 1
                while runEnd < w && colOwner[runEnd] == owner {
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

        var colAnchorR = [Double](repeating: 0, count: w)
        var colAnchorG = [Double](repeating: 0, count: w)
        var colAnchorB = [Double](repeating: 0, count: w)
        var colAssigned = [Bool](repeating: false, count: w)

        let bins = 16
        let binTotal = bins * bins * bins
        var histW = [Double](repeating: 0, count: binTotal)
        var histRawW = [Double](repeating: 0, count: binTotal)
        var histR = [Double](repeating: 0, count: binTotal)
        var histG = [Double](repeating: 0, count: binTotal)
        var histB = [Double](repeating: 0, count: binTotal)
        var touchedBins: [Int] = []
        touchedBins.reserveCapacity(256)

        var weightedConfSum = 0.0
        var totalRangeCols = 0

        @inline(__always)
        func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
            let t = max(0.0, min(1.0, (x - edge0) / max(1e-6, edge1 - edge0)))
            return t * t * (3.0 - 2.0 * t)
        }

        for range in winRanges {
            for b in touchedBins {
                histW[b] = 0
                histRawW[b] = 0
                histR[b] = 0
                histG[b] = 0
                histB[b] = 0
            }
            touchedBins.removeAll(keepingCapacity: true)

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
                    guard pValid[i] else { continue }
                    validPixels += 1
                    let fw = flatW[i]
                    guard fw > 0.01 else { continue }
                    // Modest outer-margin tie-breaker so page gutters outvote centered flat posters.
                    let relX = Double(x - rx0) / Double(max(1, rw - 1))
                    let marginBoost = (relX <= 0.18 || relX >= 0.82) ? 1.35 : 1.0
                    let voteW = fw * marginBoost

                    let ri = min(bins - 1, max(0, Int(pR[i] * Double(bins))))
                    let gi = min(bins - 1, max(0, Int(pG[i] * Double(bins))))
                    let bi = min(bins - 1, max(0, Int(pB[i] * Double(bins))))
                    let binIdx = (ri << 8) | (gi << 4) | bi
                    if histW[binIdx] == 0 {
                        touchedBins.append(binIdx)
                    }
                    histW[binIdx] += voteW
                    histRawW[binIdx] += fw
                    histR[binIdx] += pR[i] * voteW
                    histG[binIdx] += pG[i] * voteW
                    histB[binIdx] += pB[i] * voteW
                }
            }

            guard validPixels > 0, !touchedBins.isEmpty else { continue }

            // Find the winning 3×3×3 bin neighborhood to avoid quantization boundary splits.
            var bestCenter = touchedBins[0]
            var bestScore = -1.0
            for center in touchedBins {
                let cr = (center >> 8) & 0xF
                let cg = (center >> 4) & 0xF
                let cb = center & 0xF
                var score = 0.0
                for dr in max(0, cr - 1)...min(bins - 1, cr + 1) {
                    let rShift = dr << 8
                    for dg in max(0, cg - 1)...min(bins - 1, cg + 1) {
                        let rgShift = rShift | (dg << 4)
                        for db in max(0, cb - 1)...min(bins - 1, cb + 1) {
                            score += histW[rgShift | db]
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
                        clusterW += histW[idx]
                        clusterRawW += histRawW[idx]
                        clusterR += histR[idx]
                        clusterG += histG[idx]
                        clusterB += histB[idx]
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
            var localR = [Double](repeating: globalMode.x, count: rw)
            var localG = [Double](repeating: globalMode.y, count: rw)
            var localB = [Double](repeating: globalMode.z, count: rw)

            var colBins: [Int: (w: Double, r: Double, g: Double, b: Double)] = [:]
            colBins.reserveCapacity(32)

            for x in rx0..<rx1 {
                colBins.removeAll(keepingCapacity: true)
                let cx0 = max(rx0, x - 1)
                let cx1 = min(rx1 - 1, x + 1)
                var colValid = 0
                for y in innerY0..<innerY1 {
                    let rowOff = y * w
                    for cx in cx0...cx1 {
                        let i = rowOff + cx
                        guard pValid[i] else { continue }
                        colValid += 1
                        let fw = flatW[i]
                        guard fw > 0.02 else { continue }
                        let ri = min(bins - 1, max(0, Int(pR[i] * Double(bins))))
                        let gi = min(bins - 1, max(0, Int(pG[i] * Double(bins))))
                        let bi = min(bins - 1, max(0, Int(pB[i] * Double(bins))))
                        let key = (ri << 8) | (gi << 4) | bi
                        if var existing = colBins[key] {
                            existing.w += fw
                            existing.r += pR[i] * fw
                            existing.g += pG[i] * fw
                            existing.b += pB[i] * fw
                            colBins[key] = existing
                        } else {
                            colBins[key] = (fw, pR[i] * fw, pG[i] * fw, pB[i] * fw)
                        }
                    }
                }

                guard colValid > 0, !colBins.isEmpty else { continue }
                var bestKey = 0
                var bestColScore = -1.0
                for (key, entry) in colBins {
                    if entry.w > bestColScore {
                        bestColScore = entry.w
                        bestKey = key
                    }
                }
                let kr = (bestKey >> 8) & 0xF
                let kg = (bestKey >> 4) & 0xF
                let kb = bestKey & 0xF
                var cW = 0.0, cR = 0.0, cG = 0.0, cB = 0.0
                for (key, entry) in colBins {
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
                    localR[idx] = blended.x
                    localG[idx] = blended.y
                    localB[idx] = blended.z
                }
            }

            // Smooth within this window span only (zero bleed across Split View seam).
            let smoothR = gaussianSmooth(localR, sigma: 1.6)
            let smoothG = gaussianSmooth(localG, sigma: 1.6)
            let smoothB = gaussianSmooth(localB, sigma: 1.6)
            for offset in 0..<rw {
                let x = rx0 + offset
                colAnchorR[x] = smoothR[offset]
                colAnchorG[x] = smoothG[offset]
                colAnchorB[x] = smoothB[offset]
                colAssigned[x] = true
            }
        }

        guard totalRangeCols > 0 else { return nil }

        // Fill any unassigned gap columns by nearest-neighbor clamp.
        var lastValid = -1
        for x in 0..<w {
            if colAssigned[x] {
                if lastValid == -1 {
                    for fill in 0..<x {
                        colAnchorR[fill] = colAnchorR[x]
                        colAnchorG[fill] = colAnchorG[x]
                        colAnchorB[fill] = colAnchorB[x]
                        colAssigned[fill] = true
                    }
                } else if x - lastValid > 1 {
                    let mid = (lastValid + x) / 2
                    for fill in (lastValid + 1)..<x {
                        let src = (fill <= mid) ? lastValid : x
                        colAnchorR[fill] = colAnchorR[src]
                        colAnchorG[fill] = colAnchorG[src]
                        colAnchorB[fill] = colAnchorB[src]
                        colAssigned[fill] = true
                    }
                }
                lastValid = x
            }
        }
        guard lastValid >= 0 else { return nil }
        if lastValid < w - 1 {
            for fill in (lastValid + 1)..<w {
                colAnchorR[fill] = colAnchorR[lastValid]
                colAnchorG[fill] = colAnchorG[lastValid]
                colAnchorB[fill] = colAnchorB[lastValid]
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
            let r = colAnchorR[x0] * (1.0 - frac) + colAnchorR[x1] * frac
            let g = colAnchorG[x0] * (1.0 - frac) + colAnchorG[x1] * frac
            let b = colAnchorB[x0] * (1.0 - frac) + colAnchorB[x1] * frac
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

        // Smooth luminance anchor (0% -> 0, 40% -> ~48% on dark / 37% on light, 100% -> 95% dark / 92% light).
        let lumaLock = s * 0.92
        let lumaDelta = edgeLuma - anchorLuma
        // Scale dark-canvas compression smoothly with `s` so 0% -> 1% has zero step jump.
        let darkFactor = max(0.0, 1.0 - anchorLuma / 0.18)
        let darkGuard = (lumaDelta > 0)
            ? (1.0 - 0.35 * darkFactor * min(1.0, s * 1.30))
            : 1.0
        var targetLuma = max(0.0, min(1.0, anchorLuma + lumaDelta * (1.0 - lumaLock) * darkGuard))

        let anchorChroma = SIMD3<Double>(anchor.x - anchorLuma, anchor.y - anchorLuma, anchor.z - anchorLuma)
        let edgeChroma = SIMD3<Double>(edge.x - edgeLuma, edge.y - edgeLuma, edge.z - edgeLuma)
        let edgeChromaMag = max(abs(edgeChroma.x), max(abs(edgeChroma.y), abs(edgeChroma.z)))

        // On pure-black (#000) canvases, allow a smooth adaptive floor for saturated media so the
        // real-time chroma wash remains visible as dark tinted glass (achromatic #000 stays #000).
        if anchorLuma < 0.05 && edgeChromaMag > 0.06 {
            let floorBlend = min(1.0, s * 2.5)
            let chromaFloor = min(0.036, anchorLuma + edgeChromaMag * 0.065 * (1.0 - 0.45 * s) * floorBlend)
            targetLuma = max(targetLuma, chromaFloor)
        }

        // Quadratic chroma anchor preserves vibrant Liquid Glass tint across 0..50% (86% live chroma at 40%)
        // before tapering smoothly toward strong canvas lock near 100%.
        let chromaAnchorWeight = s * s * 0.85
        let desiredChroma = anchorChroma * chromaAnchorWeight + edgeChroma * (1.0 - chromaAnchorWeight)

        var gain = 1.0
        let eps = 1e-6
        for d in [desiredChroma.x, desiredChroma.y, desiredChroma.z] {
            if d > eps {
                gain = min(gain, (1.0 - targetLuma) / d)
            } else if d < -eps {
                gain = min(gain, targetLuma / (-d))
            }
        }
        gain = max(0.0, gain)

        return SIMD3<Double>(
            max(0.0, min(1.0, targetLuma + desiredChroma.x * gain)),
            max(0.0, min(1.0, targetLuma + desiredChroma.y * gain)),
            max(0.0, min(1.0, targetLuma + desiredChroma.z * gain))
        )
    }

    /// Captures the composited top-edge band (`2.0pt .. 8.0pt` inside the active top window(s),
    /// strictly below the 1pt specular rim with gentle vertical anticipation above toolbar
    /// controls) in the display's native color space and computes a 64-stop Gaussian contour profile.
    /// Supports both single windows and side-by-side Split View / tiled window layouts in one capture.
    func sampleCompositedTopAppearance(
        displayID: CGDirectDisplayID,
        screenCGFrame: CGRect,
        windowBoundsListCG: [CGRect],
        targetColorSpace: CGColorSpace,
        backingScale: CGFloat,
        activeOverlayPIDs: Set<pid_t> = [],
        glyphPolarity: MenuBarGlyphPolarity = .lightText,
        applyContrastGuard: Bool = true,
        horizontalSpread: Double = TuningParameters.defaults.horizontalSpread,
        brightnessCap: Double = TuningParameters.defaults.brightnessCap,
        canvasAnchor: CanvasColorAnchor? = nil,
        canvasAnchorStrength: Double = TuningParameters.defaults.canvasAnchor
    ) async -> SampledAppearance? {
        guard screenCGFrame.width > 0, !windowBoundsListCG.isEmpty else { return nil }

        var unionMinX = CGFloat.greatestFiniteMagnitude
        var unionMaxX: CGFloat = -CGFloat.greatestFiniteMagnitude
        var windowFracs: [ClosedRange<CGFloat>] = []
        windowFracs.reserveCapacity(windowBoundsListCG.count)

        for bounds in windowBoundsListCG {
            let localMinX = max(0, bounds.minX - screenCGFrame.minX)
            let localMaxX = min(screenCGFrame.width, bounds.maxX - screenCGFrame.minX)
            guard localMaxX - localMinX >= 40 else { continue }
            unionMinX = min(unionMinX, localMinX)
            unionMaxX = max(unionMaxX, localMaxX)
            let f0 = max(0, min(1, localMinX / screenCGFrame.width))
            let f1 = max(f0, min(1, localMaxX / screenCGFrame.width))
            windowFracs.append(f0...f1)
        }

        let stripWidthPt = unionMaxX - unionMinX
        guard !windowFracs.isEmpty, stripWidthPt >= 80 else { return nil }

        let referenceMinY = windowBoundsListCG[0].minY
        let stripY = max(0, (referenceMinY - screenCGFrame.minY) + 2.0)
        let stripHeightPt: CGFloat = 6.0
        guard stripY + stripHeightPt <= screenCGFrame.height else { return nil }

        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: unionMinX, y: stripY, width: stripWidthPt, height: stripHeightPt)
        config.width = max(64, Int(min(ceil(stripWidthPt), 384)))
        config.height = 8
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        if let csName = targetColorSpace.name {
            config.colorSpaceName = csName
        } else {
            config.colorSpaceName = CGColorSpace.displayP3
        }

        guard let cgImage = await captureImage(
            displayID: displayID,
            configuration: config,
            activeOverlayPIDs: activeOverlayPIDs
        ) else {
            return nil
        }

        let winStartFrac = max(0, min(1, unionMinX / screenCGFrame.width))
        let winEndFrac = max(winStartFrac, min(1, unionMaxX / screenCGFrame.width))

        return Self.extractAppearance(
            from: cgImage,
            stripStartFrac: winStartFrac,
            stripEndFrac: winEndFrac,
            stripWidthPt: stripWidthPt,
            windowFracs: windowFracs,
            colorSpace: targetColorSpace,
            glyphPolarity: glyphPolarity,
            applyContrastGuard: applyContrastGuard,
            horizontalSpread: horizontalSpread,
            brightnessCap: brightnessCap,
            canvasAnchor: canvasAnchor,
            canvasAnchorStrength: canvasAnchorStrength
        )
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

    /// Zero-copy 64-stop two-stage localized horizontal color profile analyzer shared by
    /// SCScreenshotManager (RGBA) and LiveColorStream (32BGRA).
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
        guard w >= 16, h >= 2, bytesPerRow >= w * 4 else { return nil }

        let rOff = isBGRA ? 2 : 0
        let gOff = 1
        let bOff = isBGRA ? 0 : 2
        let aOff = 3

        let pxPerPt = Double(w) / max(1.0, Double(stripWidthPt))
        let rawMargin = max(4, Int(round(20.0 * pxPerPt)))

        // Step 1: Per-column top-weighted vertical anticipation average.
        // Top rows near y = 2..4pt carry ~65% weight; lower anticipation rows y = 5..8pt carry ~35%.
        var colR = [Double](repeating: 0, count: w)
        var colG = [Double](repeating: 0, count: w)
        var colB = [Double](repeating: 0, count: w)
        var colValid = [Bool](repeating: false, count: w)

        let rawRowWeights = (0..<h).map { exp(-Double($0) / Double(max(1, h)) * 1.4) }
        let rowWeightSum = max(1e-9, rawRowWeights.reduce(0, +))
        let rowWeights = rawRowWeights.map { $0 / rowWeightSum }

        let spanFrac = max(0.0001, Double(xEndFrac - xStartFrac))
        let startFrac = Double(xStartFrac)

        if windowFracs.count <= 1 {
            // Single-window fast path: trim outer ~20pt rounded-corner margins and clamp outward.
            let xMargin = min(rawMargin, max(1, (w - 4) / 4))
            let xStart = xMargin
            let xEnd = w - xMargin
            guard xStart < xEnd else { return nil }

            for x in xStart..<xEnd {
                var rAcc = 0.0
                var gAcc = 0.0
                var bAcc = 0.0
                var wAcc = 0.0
                for y in 0..<h {
                    let idx = y * bytesPerRow + x * 4
                    if baseAddress[idx + aOff] >= 220 {
                        let wy = rowWeights[y]
                        rAcc += (Double(baseAddress[idx + rOff]) / 255.0) * wy
                        gAcc += (Double(baseAddress[idx + gOff]) / 255.0) * wy
                        bAcc += (Double(baseAddress[idx + bOff]) / 255.0) * wy
                        wAcc += wy
                    }
                }
                if wAcc > 0 {
                    colR[x] = rAcc / wAcc
                    colG[x] = gAcc / wAcc
                    colB[x] = bAcc / wAcc
                    colValid[x] = true
                }
            }

            var lastValid = -1
            for x in xStart..<xEnd {
                if colValid[x] {
                    if lastValid == -1 && x > xStart {
                        for fill in xStart..<x {
                            colR[fill] = colR[x]
                            colG[fill] = colG[x]
                            colB[fill] = colB[x]
                            colValid[fill] = true
                        }
                    }
                    lastValid = x
                } else if lastValid >= 0 {
                    colR[x] = colR[lastValid]
                    colG[x] = colG[lastValid]
                    colB[x] = colB[lastValid]
                    colValid[x] = true
                }
            }
            guard lastValid >= 0 else { return nil }

            for x in 0..<xStart {
                colR[x] = colR[xStart]
                colG[x] = colG[xStart]
                colB[x] = colB[xStart]
            }
            for x in xEnd..<w {
                colR[x] = colR[xEnd - 1]
                colG[x] = colG[xEnd - 1]
                colB[x] = colB[xEnd - 1]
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

            var colOwner = [Int](repeating: -1, count: w)
            var colIsInterior = [Bool](repeating: false, count: w)
            for x in 0..<w {
                for (winIdx, span) in localSpans.enumerated() {
                    if x >= span.pxStart && x < span.pxEnd {
                        colOwner[x] = winIdx
                        colIsInterior[x] = (x >= span.innerStart && x < span.innerEnd)
                        break
                    }
                }
            }

            // Sample valid interior columns per owning window.
            for x in 0..<w where colOwner[x] >= 0 && colIsInterior[x] {
                var rAcc = 0.0
                var gAcc = 0.0
                var bAcc = 0.0
                var wAcc = 0.0
                for y in 0..<h {
                    let idx = y * bytesPerRow + x * 4
                    if baseAddress[idx + aOff] >= 220 {
                        let wy = rowWeights[y]
                        rAcc += (Double(baseAddress[idx + rOff]) / 255.0) * wy
                        gAcc += (Double(baseAddress[idx + gOff]) / 255.0) * wy
                        bAcc += (Double(baseAddress[idx + bOff]) / 255.0) * wy
                        wAcc += wy
                    }
                }
                if wAcc > 0 {
                    colR[x] = rAcc / wAcc
                    colG[x] = gAcc / wAcc
                    colB[x] = bAcc / wAcc
                    colValid[x] = true
                }
            }

            // Fill each window's corner margins strictly from that same window's interior edge.
            for (winIdx, span) in localSpans.enumerated() {
                var firstValid = -1
                for x in span.pxStart..<span.pxEnd where colOwner[x] == winIdx && colValid[x] {
                    firstValid = x
                    break
                }
                guard firstValid >= 0 else { continue }

                // Fill forward inside the same window
                var nearest = firstValid
                for x in span.pxStart..<span.pxEnd where colOwner[x] == winIdx {
                    if colValid[x] {
                        nearest = x
                    } else if x < firstValid {
                        colR[x] = colR[firstValid]
                        colG[x] = colG[firstValid]
                        colB[x] = colB[firstValid]
                        colValid[x] = true
                    } else {
                        colR[x] = colR[nearest]
                        colG[x] = colG[nearest]
                        colB[x] = colB[nearest]
                        colValid[x] = true
                    }
                }
            }

            // Smoothly bridge any inter-window desktop gaps between neighboring valid window edges.
            var anyValid = false
            for x in 0..<w where colValid[x] {
                anyValid = true
                break
            }
            guard anyValid else { return nil }

            var leftValid = [Int](repeating: -1, count: w)
            var rightValid = [Int](repeating: -1, count: w)
            var seen = -1
            for x in 0..<w {
                if colValid[x] { seen = x }
                leftValid[x] = seen
            }
            seen = -1
            for x in stride(from: w - 1, through: 0, by: -1) {
                if colValid[x] { seen = x }
                rightValid[x] = seen
            }
            for x in 0..<w where !colValid[x] {
                let l = leftValid[x]
                let r = rightValid[x]
                if l >= 0 && r >= 0 && r > l {
                    let t = Double(x - l) / Double(r - l)
                    colR[x] = colR[l] * (1.0 - t) + colR[r] * t
                    colG[x] = colG[l] * (1.0 - t) + colG[r] * t
                    colB[x] = colB[l] * (1.0 - t) + colB[r] * t
                } else if l >= 0 {
                    colR[x] = colR[l]
                    colG[x] = colG[l]
                    colB[x] = colB[l]
                } else if r >= 0 {
                    colR[x] = colR[r]
                    colG[x] = colG[r]
                    colB[x] = colB[r]
                }
            }
        }

        // Step 2: Bin into 64 evenly spaced display-width anchors (0...1).
        let stopCount = profileStopCount
        var binR = [Double](repeating: 0, count: stopCount)
        var binG = [Double](repeating: 0, count: stopCount)
        var binB = [Double](repeating: 0, count: stopCount)

        let halfBinPx = max(1, Int(round(Double(w) / Double(stopCount * 2))))

        for i in 0..<stopCount {
            let loc = Double(i) / Double(stopCount - 1)
            let localU = max(0.0, min(1.0, (loc - startFrac) / spanFrac))
            let centerPx = Int(round(localU * Double(w - 1)))
            let c0 = max(0, centerPx - halfBinPx)
            let c1 = min(w - 1, centerPx + halfBinPx)
            var sumR = 0.0
            var sumG = 0.0
            var sumB = 0.0
            let cnt = Double(c1 - c0 + 1)
            for x in c0...c1 {
                sumR += colR[x]
                sumG += colG[x]
                sumB += colB[x]
            }
            binR[i] = sumR / cnt
            binG[i] = sumG / cnt
            binB[i] = sumB / cnt
        }

        // Step 3: Two-Stage 64-Stop Continuous Gaussian Ambient Contour Profile.
        let barSigma = TuningParameters.clamp(
            horizontalSpread,
            to: TuningParameters.horizontalSpreadRange,
            fallback: TuningParameters.defaults.horizontalSpread
        )
        let seamSigma = max(0.4, barSigma * 0.63)

        // Stage 1 (cornerColors / seamRawLayer): seamSigma (default 1.89 stops at spread=3.0)
        // so isolated narrow highlights bloom softly and merge with neighbors.
        let stage1R = gaussianSmooth(binR, sigma: seamSigma)
        let stage1G = gaussianSmooth(binG, sigma: seamSigma)
        let stage1B = gaussianSmooth(binB, sigma: seamSigma)

        // Stage 2 (barColors / menuBarLayer): barSigma (default 3.0 stops)
        // behind menu text/icons before contrast guard.
        let stage2R = gaussianSmooth(binR, sigma: barSigma)
        let stage2G = gaussianSmooth(binG, sigma: barSigma)
        let stage2B = gaussianSmooth(binB, sigma: barSigma)

        let cap = TuningParameters.clamp(
            brightnessCap,
            to: TuningParameters.brightnessCapRange,
            fallback: TuningParameters.defaults.brightnessCap
        )
        let knee = max(0.28, cap - 0.12)
        let skipCap = (cap >= 0.99)

        // Step 4: Build Stage-1 unclamped cornerColors + Stage-2 polarity-aware
        // hue-preserving contrast-protected barColors.
        var barRGB: [SIMD3<Double>] = []
        var cornerRGB: [SIMD3<Double>] = []
        var barColors: [CGColor] = []
        var cornerColors: [CGColor] = []
        var barSignature: [UInt32] = []
        var cornerSignature: [UInt32] = []
        barRGB.reserveCapacity(stopCount)
        cornerRGB.reserveCapacity(stopCount)
        barColors.reserveCapacity(stopCount)
        cornerColors.reserveCapacity(stopCount)
        barSignature.reserveCapacity(stopCount)
        cornerSignature.reserveCapacity(stopCount)

        var rawLumaSum = 0.0
        var minLuma = 1.0
        var maxLuma = 0.0
        let midIdx = stopCount / 2
        var appliedMidR = 0.0
        var appliedMidG = 0.0
        var appliedMidB = 0.0

        let mistR = 0.84
        let mistG = 0.84
        let mistB = 0.86
        let mistLuma = 0.2126 * mistR + 0.7152 * mistG + 0.0722 * mistB

        let clampedAnchorStrength = TuningParameters.clamp(
            canvasAnchorStrength,
            to: TuningParameters.canvasAnchorRange,
            fallback: TuningParameters.defaults.canvasAnchor
        )
        let activeAnchor: CanvasColorAnchor? = (canvasAnchor?.stops.count == stopCount && clampedAnchorStrength > 0.001)
            ? canvasAnchor
            : nil
        let effectiveBarAnchorStrength = activeAnchor.map { clampedAnchorStrength * $0.confidence } ?? 0.0
        let effectiveCornerAnchorStrength = applyContrastGuard
            ? (effectiveBarAnchorStrength * 0.55)
            : effectiveBarAnchorStrength

        for i in 0..<stopCount {
            var r1 = max(0.0, min(1.0, stage1R[i]))
            var g1 = max(0.0, min(1.0, stage1G[i]))
            var b1 = max(0.0, min(1.0, stage1B[i]))
            var r2 = max(0.0, min(1.0, stage2R[i]))
            var g2 = max(0.0, min(1.0, stage2G[i]))
            var b2 = max(0.0, min(1.0, stage2B[i]))

            if let anchor = activeAnchor, effectiveBarAnchorStrength > 0.001 {
                let anchorStop = anchor.stops[i]
                let fused1 = Self.fuseStopWithAnchor(
                    edge: SIMD3<Double>(r1, g1, b1),
                    anchor: anchorStop,
                    strength: effectiveCornerAnchorStrength
                )
                let fused2 = Self.fuseStopWithAnchor(
                    edge: SIMD3<Double>(r2, g2, b2),
                    anchor: anchorStop,
                    strength: effectiveBarAnchorStrength
                )
                r1 = fused1.x; g1 = fused1.y; b1 = fused1.z
                r2 = fused2.x; g2 = fused2.y; b2 = fused2.z
            }

            let luma1 = 0.2126 * r1 + 0.7152 * g1 + 0.0722 * b1
            rawLumaSum += luma1
            if luma1 < minLuma { minLuma = luma1 }
            if luma1 > maxLuma { maxLuma = luma1 }

            guard let rawCG = CGColor(
                colorSpace: colorSpace,
                components: [CGFloat(r1), CGFloat(g1), CGFloat(b1), 1.0]
            ) else {
                return nil
            }
            let rawKey = quantizedRGBKey(r: r1, g: g1, b: b1)
            cornerRGB.append(SIMD3<Double>(r1, g1, b1))
            cornerColors.append(rawCG)
            cornerSignature.append(rawKey)

            let luma2 = 0.2126 * r2 + 0.7152 * g2 + 0.0722 * b2

            let barR: Double
            let barG: Double
            let barB: Double
            if !applyContrastGuard {
                barR = r2
                barG = g2
                barB = b2
            } else {
                switch glyphPolarity {
                case .lightText:
                    if !skipCap && luma2 > knee {
                        let targetLuma = min(cap, knee + (luma2 - knee) * 0.22)
                        let (dr, dg, db) = Self.dimPreservingChroma(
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
                        let targetLuma = max(0.56, 0.62 - (0.62 - luma2) * 0.12)
                        let t = max(0.0, min(1.0, (targetLuma - luma2) / max(0.0001, mistLuma - luma2)))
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

            if i == midIdx {
                appliedMidR = barR
                appliedMidG = barG
                appliedMidB = barB
            }

            guard let barCG = CGColor(
                colorSpace: colorSpace,
                components: [CGFloat(barR), CGFloat(barG), CGFloat(barB), 1.0]
            ) else {
                return nil
            }
            barRGB.append(SIMD3<Double>(barR, barG, barB))
            barColors.append(barCG)
            barSignature.append(quantizedRGBKey(r: barR, g: barG, b: barB))
        }

        let rawAverageLuminance = CGFloat(rawLumaSum / Double(stopCount))
        let leftHex = hexString(r: cornerRGB[0].x, g: cornerRGB[0].y, b: cornerRGB[0].z)
        let midHex = hexString(r: cornerRGB[midIdx].x, g: cornerRGB[midIdx].y, b: cornerRGB[midIdx].z)
        let rightHex = hexString(r: cornerRGB[stopCount - 1].x, g: cornerRGB[stopCount - 1].y, b: cornerRGB[stopCount - 1].z)
        let appliedMidHex = hexString(r: appliedMidR, g: appliedMidG, b: appliedMidB)

        let anchorTag = effectiveBarAnchorStrength > 0.001
            ? String(format: " anchor=%d%%", Int(round(effectiveBarAnchorStrength * 100.0)))
            : ""
        let debug = String(
            format: "64-stop minL=%.3f maxL=%.3f left=%@ mid=%@ right=%@",
            minLuma, maxLuma, leftHex, midHex, rightHex
        ) + anchorTag + (colorSpaceTag.isEmpty ? "" : " \(colorSpaceTag)")

        return SampledAppearance(
            barRGB: barRGB,
            cornerRGB: cornerRGB,
            barColors: barColors,
            cornerColors: cornerColors,
            barSignature: barSignature,
            cornerSignature: cornerSignature,
            primaryColor: barColors[midIdx],
            averageLuminance: rawAverageLuminance,
            primaryHex: midHex,
            appliedHex: appliedMidHex,
            debugSummary: debug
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
        for d in [dr, dg, db] {
            if d > eps {
                maxGain = min(maxGain, (1.0 - clampedTarget) / d)
            } else if d < -eps {
                maxGain = min(maxGain, clampedTarget / (-d))
            }
        }
        let gain = max(0.0, maxGain)
        return (
            max(0.0, min(1.0, clampedTarget + dr * gain)),
            max(0.0, min(1.0, clampedTarget + dg * gain)),
            max(0.0, min(1.0, clampedTarget + db * gain))
        )
    }

    private static func gaussianSmooth(
        _ values: [Double],
        sigma: Double
    ) -> [Double] {
        let count = values.count
        guard count > 0, sigma > 0 else { return values }

        let radius = Int(ceil(3.0 * sigma))
        let denom = 2.0 * sigma * sigma
        var kernel = [Double](repeating: 0, count: radius * 2 + 1)
        var kernelSum = 0.0
        for k in -radius...radius {
            let weight = exp(-Double(k * k) / denom)
            kernel[k + radius] = weight
            kernelSum += weight
        }
        for idx in kernel.indices {
            kernel[idx] /= kernelSum
        }

        var out = [Double](repeating: 0, count: count)
        for i in 0..<count {
            var acc = 0.0
            for k in -radius...radius {
                let sampleIdx = max(0, min(count - 1, i + k))
                acc += values[sampleIdx] * kernel[k + radius]
            }
            out[i] = acc
        }
        return out
    }

    static func quantizedRGBKey(r: Double, g: Double, b: Double) -> UInt32 {
        let ri = UInt32(max(0, min(255, Int(round(r * 255.0)))) >> 1)
        let gi = UInt32(max(0, min(255, Int(round(g * 255.0)))) >> 1)
        let bi = UInt32(max(0, min(255, Int(round(b * 255.0)))) >> 1)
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
