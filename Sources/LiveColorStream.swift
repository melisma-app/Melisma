import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import os

/// Lean 24fps (15fps LPM) pure-color SCStream capturing only the clean 6pt top-edge anticipation strip
/// (`y = menuBarHeight + 2.0`, `384x8` 32BGRA) with zero Metal/CoreImage/blur and zero per-frame allocations.
final class LiveColorStream: NSObject, SCStreamOutput, @unchecked Sendable {
    private struct ControlState {
        var frozen: Bool = false
        var mainBusy: Bool = false
        var running: Bool = false
        var activeFPS: Int = 24
        var winStartFrac: CGFloat = 0.0
        var winEndFrac: CGFloat = 1.0
        var windowFracs: [ClosedRange<CGFloat>] = []
        var glyphPolarity: MenuBarGlyphPolarity = .lightText
        var applyContrastGuard: Bool = true
        var horizontalSpread: Double = TuningParameters.defaults.horizontalSpread
        var brightnessCap: Double = TuningParameters.defaults.brightnessCap
        var canvasAnchor: CanvasColorAnchor? = nil
        var canvasAnchorStrength: Double = TuningParameters.defaults.canvasAnchor
        var lastRawStripHash: UInt64 = 0
        var hasLastRawStripHash: Bool = false
        var lastEmittedBarSig: [UInt32] = []
        var lastEmittedCornerSig: [UInt32] = []
        var stream: SCStream? = nil
    }

    private let geom: ScreenGeometry
    private let targetColorSpace: CGColorSpace
    private let onSample: @MainActor @Sendable (SampledAppearance) -> Void
    private let streamQueue = DispatchQueue(label: "app.melisma.Melisma.livecolorstream", qos: .userInteractive)
    private let stateLock = OSAllocatedUnfairLock(initialState: ControlState())
    /// Accessed strictly on `streamQueue` inside `stream(_:didOutputSampleBuffer:of:)` — zero locks, zero per-frame allocations.
    private var analysisScratch = ColorSampler.AnalysisScratch()

    init(
        geom: ScreenGeometry,
        targetColorSpace: CGColorSpace,
        onSample: @escaping @MainActor @Sendable (SampledAppearance) -> Void
    ) {
        self.geom = geom
        self.targetColorSpace = targetColorSpace
        self.onSample = onSample
        super.init()
    }

    func setFrozen(_ frozen: Bool) {
        stateLock.withLock { $0.frozen = frozen }
    }

    func updateState(
        frozen: Bool,
        winStartFrac: CGFloat = 0.0,
        winEndFrac: CGFloat = 1.0,
        windowFracs: [ClosedRange<CGFloat>] = [],
        glyphPolarity: MenuBarGlyphPolarity = .lightText,
        applyContrastGuard: Bool = true,
        horizontalSpread: Double = TuningParameters.defaults.horizontalSpread,
        brightnessCap: Double = TuningParameters.defaults.brightnessCap,
        canvasAnchor: CanvasColorAnchor? = nil,
        canvasAnchorStrength: Double = TuningParameters.defaults.canvasAnchor
    ) {
        let clampedStart = max(0, min(1, winStartFrac))
        let clampedEnd = max(clampedStart, min(1, winEndFrac))
        let clampedFracs = windowFracs.map { f -> ClosedRange<CGFloat> in
            let lo = max(0, min(1, f.lowerBound))
            let hi = max(lo, min(1, f.upperBound))
            return lo...hi
        }
        let clampedSpread = TuningParameters.clamp(
            horizontalSpread,
            to: TuningParameters.horizontalSpreadRange,
            fallback: TuningParameters.defaults.horizontalSpread
        )
        let clampedCap = TuningParameters.clamp(
            brightnessCap,
            to: TuningParameters.brightnessCapRange,
            fallback: TuningParameters.defaults.brightnessCap
        )
        let clampedAnchorStrength = TuningParameters.clamp(
            canvasAnchorStrength,
            to: TuningParameters.canvasAnchorRange,
            fallback: TuningParameters.defaults.canvasAnchor
        )
        stateLock.withLock {
            let paramsChanged = $0.winStartFrac != clampedStart
                || $0.winEndFrac != clampedEnd
                || $0.windowFracs != clampedFracs
                || $0.glyphPolarity != glyphPolarity
                || $0.applyContrastGuard != applyContrastGuard
                || $0.horizontalSpread != clampedSpread
                || $0.brightnessCap != clampedCap
                || $0.canvasAnchor != canvasAnchor
                || $0.canvasAnchorStrength != clampedAnchorStrength
            $0.frozen = frozen
            $0.winStartFrac = clampedStart
            $0.winEndFrac = clampedEnd
            $0.windowFracs = clampedFracs
            $0.glyphPolarity = glyphPolarity
            $0.applyContrastGuard = applyContrastGuard
            $0.horizontalSpread = clampedSpread
            $0.brightnessCap = clampedCap
            $0.canvasAnchor = canvasAnchor
            $0.canvasAnchorStrength = clampedAnchorStrength
            if paramsChanged {
                $0.hasLastRawStripHash = false
                $0.lastEmittedBarSig.removeAll(keepingCapacity: true)
                $0.lastEmittedCornerSig.removeAll(keepingCapacity: true)
            }
        }
    }

    func updateCanvasAnchor(_ anchor: CanvasColorAnchor?, strength: Double) {
        let clampedStrength = TuningParameters.clamp(
            strength,
            to: TuningParameters.canvasAnchorRange,
            fallback: TuningParameters.defaults.canvasAnchor
        )
        stateLock.withLock {
            if $0.canvasAnchor != anchor || $0.canvasAnchorStrength != clampedStrength {
                $0.canvasAnchor = anchor
                $0.canvasAnchorStrength = clampedStrength
                $0.hasLastRawStripHash = false
                $0.lastEmittedBarSig.removeAll(keepingCapacity: true)
                $0.lastEmittedCornerSig.removeAll(keepingCapacity: true)
            }
        }
    }

    func start() {
        guard geom.menuBarHeight > 0 else { return }
        let alreadyRunning = stateLock.withLock { state -> Bool in
            if state.running { return true }
            state.running = true
            state.mainBusy = false
            state.hasLastRawStripHash = false
            state.lastEmittedBarSig.removeAll(keepingCapacity: true)
            state.lastEmittedCornerSig.removeAll(keepingCapacity: true)
            return false
        }
        guard !alreadyRunning else { return }

        Task { [weak self] in
            guard let self else { return }
            var createdStream: SCStream?
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: false
                )
                guard self.stateLock.withLock({ $0.running }) else { return }

                guard let scDisplay = content.displays.first(where: { $0.displayID == self.geom.displayID }) else {
                    self.stateLock.withLock { $0.running = false }
                    return
                }

                let myPID = ProcessInfo.processInfo.processIdentifier
                let excludedApps = content.applications.filter {
                    $0.processID == myPID || ColorSampler.excludedOverlayBundleIDs.contains($0.bundleIdentifier)
                }
                let filter = SCContentFilter(
                    display: scDisplay,
                    excludingApplications: excludedApps,
                    exceptingWindows: []
                )

                let stripY = min(max(0, self.geom.menuBarHeight + 2.0), max(0, self.geom.cgFrame.height - 6.0))
                let config = SCStreamConfiguration()
                config.sourceRect = CGRect(x: 0, y: stripY, width: self.geom.cgFrame.width, height: 6.0)
                config.width = 384
                config.height = 8
                config.scalesToFit = true
                config.preservesAspectRatio = false
                let targetFPS: CMTimeScale = ProcessInfo.processInfo.isLowPowerModeEnabled ? 15 : 24
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.minimumFrameInterval = CMTime(value: 1, timescale: targetFPS)
                config.queueDepth = 2
                config.showsCursor = false
                config.capturesAudio = false
                config.colorSpaceName = self.targetColorSpace.name ?? CGColorSpace.displayP3

                let newStream = SCStream(filter: filter, configuration: config, delegate: nil)
                try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.streamQueue)

                let shouldStart = self.stateLock.withLock { state -> Bool in
                    guard state.running else { return false }
                    state.activeFPS = Int(targetFPS)
                    state.stream = newStream
                    return true
                }
                guard shouldStart else { return }
                createdStream = newStream

                try await newStream.startCapture()

                // Re-check after await: if stop() ran while startCapture() was suspended, stop immediately.
                let stillRunning = self.stateLock.withLock { state -> Bool in
                    if !state.running {
                        if state.stream === newStream {
                            state.stream = nil
                        }
                        return false
                    }
                    return true
                }
                if !stillRunning {
                    try? await newStream.stopCapture()
                }
            } catch {
                let failedStream = createdStream
                self.stateLock.withLock { state in
                    state.running = false
                    if state.stream === failedStream {
                        state.stream = nil
                    }
                }
            }
        }
    }

    func stop() {
        let activeStream = stateLock.withLock { state -> SCStream? in
            state.running = false
            state.mainBusy = false
            state.hasLastRawStripHash = false
            state.lastEmittedBarSig.removeAll(keepingCapacity: true)
            state.lastEmittedCornerSig.removeAll(keepingCapacity: true)
            let existing = state.stream
            state.stream = nil
            return existing
        }
        if let activeStream {
            Task {
                try? await activeStream.stopCapture()
            }
        }
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer) else { return }

        // Skip idle/blank/suspended frames emitted by ScreenCaptureKit when display content didn't change.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete
        {
            return
        }

        let (shouldProcess, activeFPS, winStartFrac, winEndFrac, windowFracs, glyphPolarity, applyContrastGuard, horizontalSpread, brightnessCap, canvasAnchor, canvasAnchorStrength) = stateLock.withLock { state -> (Bool, Int, CGFloat, CGFloat, [ClosedRange<CGFloat>], MenuBarGlyphPolarity, Bool, Double, Double, CanvasColorAnchor?, Double) in
            guard state.running, !state.frozen, !state.mainBusy else {
                return (
                    false,
                    state.activeFPS,
                    state.winStartFrac,
                    state.winEndFrac,
                    state.windowFracs,
                    state.glyphPolarity,
                    state.applyContrastGuard,
                    state.horizontalSpread,
                    state.brightnessCap,
                    state.canvasAnchor,
                    state.canvasAnchorStrength
                )
            }
            return (
                true,
                state.activeFPS,
                state.winStartFrac,
                state.winEndFrac,
                state.windowFracs,
                state.glyphPolarity,
                state.applyContrastGuard,
                state.horizontalSpread,
                state.brightnessCap,
                state.canvasAnchor,
                state.canvasAnchorStrength
            )
        }
        guard shouldProcess else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let rawAddr = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let baseAddress = rawAddr.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width >= 16, height >= 2, bytesPerRow >= width * 4 else { return }

        // Slice strictly to the active top window union span so non-fullscreen windows don't bleed wallpaper.
        let col0 = max(0, min(width - 1, Int(floor(winStartFrac * CGFloat(width)))))
        let col1 = max(col0, min(width, Int(ceil(winEndFrac * CGFloat(width)))))
        let sliceWidth = col1 - col0
        guard sliceWidth >= 16 else { return }

        // Fast FNV-1a hash of quantized (>>1) strip pixels before full Gaussian analysis.
        let sliceBase = baseAddress.advanced(by: col0 * 4)
        var rawHash: UInt64 = 14695981039346656037
        let rowStep = max(1, height / 4)
        let colStep = max(1, sliceWidth / 96)
        var ry = 0
        while ry < height {
            let rowPtr = sliceBase.advanced(by: ry * bytesPerRow)
            var rx = 0
            while rx < sliceWidth {
                let px = rx * 4
                let packed = (UInt64(rowPtr[px] >> 1) << 16)
                    | (UInt64(rowPtr[px + 1] >> 1) << 8)
                    | UInt64(rowPtr[px + 2] >> 1)
                rawHash = (rawHash ^ packed) &* 1099511628211
                rx += colStep
            }
            ry += rowStep
        }
        let stripHash = rawHash
        let rawUnchanged = stateLock.withLock { state -> Bool in
            if state.hasLastRawStripHash && state.lastRawStripHash == stripHash {
                return true
            }
            state.lastRawStripHash = stripHash
            state.hasLastRawStripHash = true
            return false
        }
        guard !rawUnchanged else { return }

        let sliceWidthPt = geom.cgFrame.width * max(0.01, winEndFrac - winStartFrac)
        guard let appearance = ColorSampler.analyzePixelBuffer(
            baseAddress: sliceBase,
            bytesPerRow: bytesPerRow,
            width: sliceWidth,
            height: height,
            isBGRA: true,
            stripWidthPt: sliceWidthPt,
            xStartFrac: winStartFrac,
            xEndFrac: winEndFrac,
            windowFracs: windowFracs,
            colorSpace: targetColorSpace,
            colorSpaceTag: "stream=\(activeFPS)fps",
            glyphPolarity: glyphPolarity,
            applyContrastGuard: applyContrastGuard,
            horizontalSpread: horizontalSpread,
            brightnessCap: brightnessCap,
            canvasAnchor: canvasAnchor,
            canvasAnchorStrength: canvasAnchorStrength,
            scratch: &analysisScratch
        ) else {
            return
        }

        let acquired = stateLock.withLock { state -> Bool in
            guard state.running, !state.mainBusy else { return false }
            if state.lastEmittedBarSig == appearance.barSignature &&
               state.lastEmittedCornerSig == appearance.cornerSignature
            {
                return false
            }
            state.lastEmittedBarSig = appearance.barSignature
            state.lastEmittedCornerSig = appearance.cornerSignature
            state.mainBusy = true
            return true
        }
        guard acquired else { return }

        let callback = onSample
        Task { @MainActor [weak self] in
            callback(appearance)
            self?.stateLock.withLock { $0.mainBusy = false }
        }
    }
}
