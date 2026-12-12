import AppKit
import CoreGraphics
import ServiceManagement
import SwiftUI
import os

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private struct DisplayOverlay {
        let topWindow: MelismaWindow?
        let topView: MelismaBackingView?
        let bottomWindow: MelismaWindow
        let bottomView: MelismaBackingView
        let geom: ScreenGeometry
    }

    private struct DisplayRenderContext {
        let appearance: SampledAppearance
        let ownerName: String
        let glyphPolarity: MenuBarGlyphPolarity
        let overlap: CGFloat
        let spans: [ClosedRange<CGFloat>]
        let bottomSpans: [ClosedRange<CGFloat>]
        let targetCS: CGColorSpace
    }

    private struct TopLayoutKey: Hashable {
        let visibleSegments: [VisibleWindowSegment]

        init(snapshot: DisplayWindowSnapshot) {
            self.visibleSegments = snapshot.topVisibleSegments
        }
    }

    private enum SampleTriggerReason {
        case poll
        case workspace
        case windowSettle
        case titleChange
        case clickProbe
        case clickSettle
        case scrollMid
        case scrollSettle(sawChangeInGesture: Bool)
    }

    private struct CachedWindowSnapshot {
        let snapshot: DisplayWindowSnapshot
        let capturedAt: Date
        let generation: UInt64
    }

    private let sampler = ColorSampler()
    private let settingsStore = SettingsStore()
    private let updateChecker = UpdateChecker()
    private let popoverModel = PopoverViewModel()
    private var updateTask: Task<Void, Never>?
    private var upToDateResetTask: Task<Void, Never>?
    private var controlPopover: NSPopover?
    private var overlays: [CGDirectDisplayID: DisplayOverlay] = [:]
    private var liveStreams: [CGDirectDisplayID: LiveColorStream] = [:]
    private var statusItem: NSStatusItem!

    private var fillMode: FillMode = .ambient
    private var lastActiveFillMode: FillMode = .ambient
    private var syncEngine: SyncEngine = .scrollBurst
    private var contrastPolicy: ContrastPolicy = .adaptiveContrast
    private var fillCornerSeam: Bool = true
    private var fillBottomSeam: Bool = true
    private var tuning: TuningParameters = .defaults
    private let cornerOverlapPt: CGFloat = 28.0
    private let bottomStripHeightPt: CGFloat = 32.0
    private let lightLuminanceThreshold: CGFloat = 0.52

    private var pollTimer: Timer?
    private var currentPollInterval: TimeInterval = 0
    private var fastPollUntil: Date = .distantPast
    private var lastUserActivityTime: Date = Date()
    private var isMouseDragging: Bool = false
    private var mouseDownAt: Date = .distantPast
    private var globalEventMonitor: Any?
    private let scrollEventThrottleLock = OSAllocatedUnfairLock(initialState: TimeInterval(0))
    private var appearanceObservation: NSKeyValueObservation?
    private var knobPreviewUntil: Date = .distantPast
    private var themeTransitionUntil: Date = .distantPast
    private var lastKnobResampleTime: Date = .distantPast
    private var pendingResampleWorkItem: DispatchWorkItem?
    private var pendingWorkspaceRefreshWorkItem: DispatchWorkItem?
    private var pendingClickProbeWorkItem: DispatchWorkItem?
    private var pendingClickSettleWorkItem: DispatchWorkItem?
    private var pendingScrollInitialWorkItem: DispatchWorkItem?
    private var pendingScrollSettleWorkItem: DispatchWorkItem?
    private var themeCaptureWorkItems: [DispatchWorkItem] = []
    private var newWindowSettleWorkItems: [CGDirectDisplayID: [DispatchWorkItem]] = [:]
    private var layoutGeneration: UInt64 = 0
    private var latestSnapshots: [CGDirectDisplayID: CachedWindowSnapshot] = [:]
    private var lastSampledLayout: [CGDirectDisplayID: [CGWindowID]] = [:]
    private var lastSampledBounds: [CGDirectDisplayID: [CGRect]] = [:]
    private var lastSampledTitles: [CGDirectDisplayID: [String]] = [:]
    private var titleTriggerCooldownUntil: [CGWindowID: Date] = [:]
    private var titleUnchangedStreak: [CGWindowID: Int] = [:]
    private var lastBoundsCaptureTime: [CGDirectDisplayID: Date] = [:]
    private var lastSampleTime: [CGDirectDisplayID: Date] = [:]
    private var lastWorkspaceActivateTime: Date = .distantPast
    private var scrollGestureActive: Bool = false
    private var scrollGestureSawChange: Bool = false
    private var scrollUnchangedInGesture: Int = 0
    private var lastScrollCaptureTime: Date = .distantPast
    private var lastStaticScrollProbeTime: [CGWindowID: Date] = [:]
    private var lastStaticClickProbeTime: [CGWindowID: Date] = [:]
    private var layoutStaticScrollStreak: [CGWindowID: Int] = [:]
    private var lastPermCheckTime: Date = .distantPast
    private var cachedAppearances: [CGDirectDisplayID: SampledAppearance] = [:]
    private var displayedAppearance: [CGDirectDisplayID: SampledAppearance] = [:]
    private var lastRenderContext: [CGDirectDisplayID: DisplayRenderContext] = [:]
    private var windowColorCache: [TopLayoutKey: SampledAppearance] = [:]
    private var windowColorCacheOrder: [TopLayoutKey] = []
    private let maxWindowCacheEntries: Int = 32
    private var canvasAnchors: [CGDirectDisplayID: CanvasColorAnchor] = [:]
    private var canvasAnchorCache: [TopLayoutKey: CanvasColorAnchor] = [:]
    private var canvasAnchorCacheOrder: [TopLayoutKey] = []
    private var lastCanvasSampleTime: [CGDirectDisplayID: Date] = [:]
    private var inFlightCanvasDisplays: Set<CGDirectDisplayID> = []
    private var inFlightDisplays: Set<CGDirectDisplayID> = []
    private var displayPolarities: [CGDirectDisplayID: MenuBarGlyphPolarity] = [:]
    private var displayWallpaperLuminance: [CGDirectDisplayID: Double] = [:]
    private var wallpaperNeedsSample: Set<CGDirectDisplayID> = []
    private var lastDesktopImageURLs: [CGDirectDisplayID: URL] = [:]
    private var inFlightWallpaperDisplays: Set<CGDirectDisplayID> = []
    private var lastHasPermission: Bool = false
    private var isScreenSleeping: Bool = false
    private var isScreenLocked: Bool = false
    private var isSessionInactive: Bool = false
    #if DEBUG
    private var lastLoggedState: String = ""
    #endif
    private static let defaultColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    private static let cachedOledBlack: CGColor = CGColor(gray: 0, alpha: 1)
    private static let cachedClearColor: CGColor = CGColor(gray: 0, alpha: 0)
    private static let pureBlackAppearance = SampledAppearance.solid(
        rgb: SIMD3<Float>(0, 0, 0),
        luminance: 0,
        hex: "#000000"
    )
    private static let permissionFallbackAppearance = SampledAppearance.solid(
        rgb: SIMD3<Float>(0.08, 0.08, 0.09),
        luminance: 0.08,
        hex: "#141417"
    )
    private static let darkTintAppearance = SampledAppearance.solid(
        rgb: SIMD3<Float>(0.078, 0.078, 0.086),
        luminance: 0.08,
        hex: "#141416"
    )

    private var activeSummary: String = L("status.idle")
    private var activeSwatchRGB: SIMD3<Float> = SIMD3<Float>(0.08, 0.08, 0.08)
    private var activeSwatchColorSpace: CGColorSpace = AppController.defaultColorSpace
    private var activeSwatchColorKey: UInt32 = ColorSampler.quantizedRGBKey(SIMD3<Float>(0.08, 0.08, 0.08))
    private var activeSwatchIsTransparent: Bool = false
    private var publishedSwatchColorKey: UInt32 = ColorSampler.quantizedRGBKey(SIMD3<Float>(0.08, 0.08, 0.08))

    private var isSuspended: Bool {
        isScreenSleeping || isScreenLocked || isSessionInactive
    }

    private var applyContrastGuard: Bool {
        contrastPolicy != .exactRaw
    }

    private var needsColorSampling: Bool {
        fillMode == .ambient
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard enforceSingleInstance() else {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        loadSettings()
        lastHasPermission = CGPreflightScreenCaptureAccess()
        setupMenuBar()
        rebuildOverlays()
        registerNotifications()
        registerPassiveScrollMonitor()
        refreshDisplayPolarities(forceSecondary: true)
        syncLiveStreams()

        if !lastHasPermission {
            CGRequestScreenCaptureAccess()
        }

        extendFastPoll(for: 2.5, reschedule: false)
        startPollTimerIfNeeded()
        refreshAllDisplays(forceSample: true)
    }

    /// Prevents duplicate menu-bar icons and double overlays:
    /// - Re-launching the exact same bundle path quietly exits the new instance.
    /// - Launching from a new location (e.g. copied from DMG to `/Applications`) or via `--relaunch`
    ///   cleanly replaces the older instance.
    private func enforceSingleInstance() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return true }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let isRelaunch = CommandLine.arguments.contains("--relaunch")
        let myBundleURL = Bundle.main.bundleURL.standardizedFileURL
        let others = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != myPID && !$0.isTerminated }

        guard !others.isEmpty else { return true }

        if !isRelaunch,
           others.count == 1,
           others[0].bundleURL?.standardizedFileURL == myBundleURL
        {
            return false
        }

        for app in others {
            app.terminate()
        }
        let deadline = Date().addingTimeInterval(0.45)
        while Date() < deadline && others.contains(where: { !$0.isTerminated }) {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        for app in others where !app.isTerminated {
            app.forceTerminate()
        }
        return true
    }

    private func desiredPollInterval(now: Date) -> TimeInterval {
        if isMouseDragging && now.timeIntervalSince(mouseDownAt) < 10.0 {
            return 0.06
        }
        if now < fastPollUntil || now < knobPreviewUntil || now < themeTransitionUntil {
            return 0.08
        }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if now.timeIntervalSince(lastUserActivityTime) < 30.0 {
            return lowPower ? 0.45 : 0.22
        }
        return lowPower ? 1.40 : 0.75
    }

    private func extendFastPoll(for duration: TimeInterval = 2.5, reschedule: Bool = true) {
        let now = Date()
        lastUserActivityTime = now
        let nextUntil = now.addingTimeInterval(duration)
        if nextUntil > fastPollUntil {
            fastPollUntil = nextUntil
        }
        if reschedule {
            reschedulePollTimerIfNeeded(now: now)
        }
    }

    private func startPollTimerIfNeeded() {
        guard !isSuspended, fillMode != .paused else { return }
        reschedulePollTimerIfNeeded(now: Date())
    }

    private func stopPollTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
        currentPollInterval = 0
    }

    private func reschedulePollTimerIfNeeded(now: Date) {
        guard !isSuspended, fillMode != .paused else {
            stopPollTimer()
            return
        }
        let target = desiredPollInterval(now: now)
        if pollTimer != nil && abs(currentPollInterval - target) < 0.01 {
            return
        }
        pollTimer?.invalidate()
        currentPollInterval = target
        let timer = Timer.scheduledTimer(withTimeInterval: target, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAllDisplays(forceSample: false)
            }
        }
        if target <= 0.10 {
            timer.tolerance = 0.012
        } else if target <= 0.50 {
            timer.tolerance = 0.04
        } else {
            timer.tolerance = 0.15
        }
        pollTimer = timer
    }

    private func cancelAllPendingSamples() {
        pendingResampleWorkItem?.cancel()
        pendingResampleWorkItem = nil
        pendingWorkspaceRefreshWorkItem?.cancel()
        pendingWorkspaceRefreshWorkItem = nil
        pendingClickProbeWorkItem?.cancel()
        pendingClickProbeWorkItem = nil
        pendingClickSettleWorkItem?.cancel()
        pendingClickSettleWorkItem = nil
        pendingScrollInitialWorkItem?.cancel()
        pendingScrollInitialWorkItem = nil
        pendingScrollSettleWorkItem?.cancel()
        pendingScrollSettleWorkItem = nil
        for item in themeCaptureWorkItems {
            item.cancel()
        }
        themeCaptureWorkItems.removeAll()
        for items in newWindowSettleWorkItems.values {
            for item in items { item.cancel() }
        }
        newWindowSettleWorkItems.removeAll()
        scrollGestureActive = false
        scrollGestureSawChange = false
        scrollUnchangedInGesture = 0
        isMouseDragging = false
    }

    private func suspendProcessing() {
        stopPollTimer()
        cancelAllPendingSamples()
        fastPollUntil = .distantPast
        latestSnapshots.removeAll()
        stopAllLiveStreams()
    }

    private func resumeProcessingIfActive() {
        guard !isSuspended else { return }
        extendFastPoll(for: 1.8, reschedule: false)
        startPollTimerIfNeeded()
        refreshDisplayPolarities(forceSecondary: true)
        syncLiveStreams()
        refreshAllDisplays(forceSample: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        suspendProcessing()
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
    }

    private func registerPassiveScrollMonitor() {
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self else { return }
            let eventType = event.type
            if eventType == .scrollWheel {
                let phase = event.phase
                let momentumPhase = event.momentumPhase
                let hasMovement = abs(event.scrollingDeltaY) >= 0.5 || abs(event.scrollingDeltaX) >= 0.5
                let isEndBoundary = phase == .ended || phase == .cancelled
                    || momentumPhase == .ended || momentumPhase == .cancelled
                // Ignore zero-delta trackpad touch `.began` events so we never burn a capture on
                // un-scrolled pixels and accidentally trigger premature backoff.
                guard hasMovement || isEndBoundary else { return }

                if !isEndBoundary {
                    let uptime = ProcessInfo.processInfo.systemUptime
                    let allow = self.scrollEventThrottleLock.withLock { last -> Bool in
                        if uptime - last < 0.025 {
                            return false
                        }
                        last = uptime
                        return true
                    }
                    guard allow else { return }
                }
                Task { @MainActor [weak self] in
                    self?.handleScrollEvent(hasMovement: hasMovement)
                }
                return
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                if eventType == .leftMouseDown {
                    self.isMouseDragging = true
                    self.mouseDownAt = Date()
                    self.extendFastPoll(for: 2.0)
                } else if eventType == .leftMouseUp {
                    self.handleClickEvent()
                }
            }
        }
    }

    private func isCursorInAnyMenuBar(_ mouseLoc: NSPoint) -> Bool {
        overlays.values.contains { entry in
            guard entry.geom.menuBarHeight > 0 else { return false }
            let frame = entry.geom.screen.frame
            return mouseLoc.y >= frame.maxY - entry.geom.menuBarHeight - 4 &&
                mouseLoc.x >= frame.minX &&
                mouseLoc.x <= frame.maxX
        }
    }

    private func cursorDisplayID(for mouseLoc: NSPoint) -> CGDirectDisplayID? {
        for (displayID, entry) in overlays where entry.geom.screen.frame.contains(mouseLoc) {
            return displayID
        }
        return overlays.keys.first
    }

    private func handleClickEvent() {
        let now = Date()
        let dragDuration = isMouseDragging ? now.timeIntervalSince(mouseDownAt) : 0
        isMouseDragging = false
        extendFastPoll(for: 1.5)

        guard !isSuspended, syncEngine == .scrollBurst, fillMode == .ambient, lastHasPermission else { return }
        let mouseLoc = NSEvent.mouseLocation
        guard !isCursorInAnyMenuBar(mouseLoc) else { return }

        // Skip redundant click probe when clicking a window just triggered app activation
        // (unless the user performed a drag/resize lasting >= 0.25s).
        if dragDuration < 0.25 && now.timeIntervalSince(lastWorkspaceActivateTime) < 0.28 {
            return
        }

        // On proven static-solid chrome apps, throttle rapid repeated unchanged clicks (tab clicks
        // still trigger instantly via kCGWindowName title change).
        if let activeDisplayID = cursorDisplayID(for: mouseLoc),
           let frontWinID = latestSnapshots[activeDisplayID]?.snapshot.topWindows.first?.windowID,
           (layoutStaticScrollStreak[frontWinID] ?? 0) >= 2,
           cachedAppearances[activeDisplayID]?.isUniformSolid == true,
           now.timeIntervalSince(lastStaticClickProbeTime[frontWinID] ?? .distantPast) < BurstBackoff.staticClickCooldown
        {
            return
        }

        pendingClickProbeWorkItem?.cancel()
        pendingClickSettleWorkItem?.cancel()
        pendingClickSettleWorkItem = nil

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingClickProbeWorkItem = nil
                self.performTargetedSample(reason: .clickProbe, onlyCursorDisplay: true)
            }
        }
        pendingClickProbeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + BurstBackoff.clickProbeDelay, execute: work)
    }

    private func handleScrollEvent(hasMovement: Bool) {
        guard !isSuspended, syncEngine == .scrollBurst, fillMode == .ambient, lastHasPermission else { return }
        let mouseLoc = NSEvent.mouseLocation
        guard !isCursorInAnyMenuBar(mouseLoc) else { return }
        guard let activeDisplayID = cursorDisplayID(for: mouseLoc) else { return }

        let now = Date()
        guard let frontWindowID = latestSnapshots[activeDisplayID]?.snapshot.topWindows.first?.windowID else { return }
        let staticStreak = layoutStaticScrollStreak[frontWindowID] ?? 0

        // Proven static-titlebar windows (e.g. solid chrome IDE/browser/Terminal): skip mid-scroll
        // churn completely and run at most one quiet safety probe every 2.5s (3.5s LPM).
        if staticStreak >= 2 {
            guard hasMovement else { return }
            let cooldown = BurstBackoff.scrollInterval(
                unchangedInGesture: 0,
                staticStreak: staticStreak,
                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
            )
            let lastStatic = lastStaticScrollProbeTime[frontWindowID] ?? .distantPast
            guard now.timeIntervalSince(lastStatic) >= cooldown else { return }
            lastStaticScrollProbeTime[frontWindowID] = now
            lastScrollCaptureTime = now
            performTargetedSample(reason: .scrollSettle(sawChangeInGesture: false), onlyCursorDisplay: true)
            return
        }

        // Dynamic / unverified window: debounce scroll-end settle so momentum collapses to one check.
        pendingScrollSettleWorkItem?.cancel()
        let settleWork = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleScrollGestureSettled(displayID: activeDisplayID, frontWindowID: frontWindowID)
            }
        }
        pendingScrollSettleWorkItem = settleWork
        DispatchQueue.main.asyncAfter(deadline: .now() + BurstBackoff.scrollSettleDelay, execute: settleWork)

        guard hasMovement else { return }

        if !scrollGestureActive {
            scrollGestureActive = true
            scrollGestureSawChange = false
            scrollUnchangedInGesture = 0

            // Wait 35ms after the very first scroll movement so the app renders 1-2 scrolled frames
            // before our first probe fires (maximizing first-hit accuracy with zero wasted capture).
            pendingScrollInitialWorkItem?.cancel()
            let initial = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.scrollGestureActive else { return }
                    self.pendingScrollInitialWorkItem = nil
                    self.lastScrollCaptureTime = Date()
                    self.performTargetedSample(reason: .scrollMid, onlyCursorDisplay: true)
                }
            }
            pendingScrollInitialWorkItem = initial
            DispatchQueue.main.asyncAfter(deadline: .now() + BurstBackoff.scrollInitialProbeDelay, execute: initial)
            return
        }

        guard pendingScrollInitialWorkItem == nil else { return }
        let interval = BurstBackoff.scrollInterval(
            unchangedInGesture: scrollUnchangedInGesture,
            staticStreak: staticStreak,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        guard now.timeIntervalSince(lastScrollCaptureTime) >= interval else { return }

        lastScrollCaptureTime = now
        performTargetedSample(reason: .scrollMid, onlyCursorDisplay: true)
    }

    private func handleScrollGestureSettled(displayID: CGDirectDisplayID, frontWindowID: CGWindowID) {
        pendingScrollSettleWorkItem = nil
        pendingScrollInitialWorkItem?.cancel()
        pendingScrollInitialWorkItem = nil
        let sawChange = scrollGestureSawChange
        let unchangedCount = scrollUnchangedInGesture
        scrollGestureActive = false
        scrollGestureSawChange = false
        scrollUnchangedInGesture = 0

        guard !isSuspended, syncEngine == .scrollBurst, fillMode == .ambient, lastHasPermission else { return }
        let now = Date()

        // If a mid-scroll probe already confirmed zero color change right before stopping, skip redundant capture.
        if !sawChange && unchangedCount > 0 && now.timeIntervalSince(lastScrollCaptureTime) < 0.25 {
            layoutStaticScrollStreak[frontWindowID] = min(4, (layoutStaticScrollStreak[frontWindowID] ?? 0) + 1)
            lastStaticScrollProbeTime[frontWindowID] = now
            return
        }

        lastScrollCaptureTime = now
        performTargetedSample(reason: .scrollSettle(sawChangeInGesture: sawChange), onlyCursorDisplay: true)
    }

    private func performTargetedSample(reason: SampleTriggerReason, onlyCursorDisplay: Bool) {
        guard !isSuspended, syncEngine == .scrollBurst, fillMode == .ambient, lastHasPermission else { return }
        let mouseLoc = NSEvent.mouseLocation
        let targetDisplayID: CGDirectDisplayID? = onlyCursorDisplay ? cursorDisplayID(for: mouseLoc) : nil
        let now = Date()

        for (displayID, entry) in overlays {
            if let targetDisplayID, displayID != targetDisplayID { continue }
            guard entry.topView != nil, entry.geom.menuBarHeight > 0 else { continue }
            guard !inFlightDisplays.contains(displayID) else { continue }

            let geom = entry.geom
            let cursorInMenuBar =
                mouseLoc.y >= geom.screen.frame.maxY - geom.menuBarHeight - 4 &&
                mouseLoc.x >= geom.screen.frame.minX &&
                mouseLoc.x <= geom.screen.frame.maxX
            guard !cursorInMenuBar else { continue }

            let snapshot: DisplayWindowSnapshot
            if let cached = latestSnapshots[displayID],
               cached.generation == layoutGeneration,
               now.timeIntervalSince(cached.capturedAt) < 0.50
            {
                snapshot = cached.snapshot
            } else {
                snapshot = WindowInspector.snapshot(on: geom)
                latestSnapshots[displayID] = CachedWindowSnapshot(
                    snapshot: snapshot,
                    capturedAt: now,
                    generation: layoutGeneration
                )
            }

            guard !snapshot.missionControlActive,
                  !snapshot.overlayBlocksCapture,
                  !snapshot.topWindows.isEmpty
            else {
                continue
            }

            let topWindows = snapshot.topWindows
            let orderedIDs = topWindows.map(\.windowID)
            let layoutKey = TopLayoutKey(snapshot: snapshot)
            let boundsList = topWindows.map(\.cgBounds)
            let titles = topWindows.map(\.windowTitle)
            let ownerLabel = combinedOwnerName(for: topWindows)
            let spans: [ClosedRange<CGFloat>] = topWindows.compactMap { win in
                let x0 = max(0, win.cgBounds.minX - geom.cgFrame.minX)
                let x1 = min(geom.cgFrame.width, win.cgBounds.maxX - geom.cgFrame.minX)
                return (x1 - x0 > 4) ? (x0...x1) : nil
            }
            let bottomSpans: [ClosedRange<CGFloat>] = snapshot.bottomWindows.compactMap { win in
                let x0 = max(0, win.cgBounds.minX - geom.cgFrame.minX)
                let x1 = min(geom.cgFrame.width, win.cgBounds.maxX - geom.cgFrame.minX)
                return (x1 - x0 > 4) ? (x0...x1) : nil
            }
            let targetCS = geom.screen.colorSpace?.cgColorSpace
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpaceCreateDeviceRGB()

            // Piggyback fresh canvas anchor on settle captures after a color change so the body/center
            // color updates immediately (zero extra SCScreenshotManager calls).
            let refreshCanvasOnSettle: Bool
            switch reason {
            case .clickSettle, .windowSettle:
                refreshCanvasOnSettle = true
            case .scrollSettle(let sawChange):
                refreshCanvasOnSettle = sawChange
            default:
                refreshCanvasOnSettle = false
            }

            launchUnifiedSample(
                displayID: displayID,
                entry: entry,
                layoutKey: layoutKey,
                orderedIDs: orderedIDs,
                boundsList: boundsList,
                titles: titles,
                ownerLabel: ownerLabel,
                spans: spans,
                bottomSpans: bottomSpans,
                activeOverlayPIDs: snapshot.activeSystemOverlayPIDs,
                targetCS: targetCS,
                isWindowSwitch: lastSampledLayout[displayID] != orderedIDs,
                forceCanvasAnchor: refreshCanvasOnSettle,
                reason: reason
            )
        }
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let img = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Melisma")
            img?.isTemplate = true
            button.image = img
            button.target = self
            button.action = #selector(togglePopover(_:))
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refreshDisplayPolarities(forceSecondary: false)
                }
            }
        }
        setupPopover()
    }

    private func setupPopover() {
        syncPopoverModelState()

        popoverModel.onToggleActive = { [weak self] in
            self?.toggleActiveMode()
        }
        popoverModel.onFillModeChange = { [weak self] mode in
            self?.setFillMode(mode, forceSample: mode == .ambient)
        }
        popoverModel.onSyncEngineChange = { [weak self] engine in
            self?.setSyncEngine(engine)
        }
        popoverModel.onTuningChange = { [weak self] newTuning, knob in
            self?.handleTuningChange(newTuning, knob: knob)
        }
        popoverModel.onContrastPolicyChange = { [weak self] policy in
            self?.setContrastPolicy(policy)
        }
        popoverModel.onCornerSeamChange = { [weak self] flag in
            self?.setCornerSeam(flag)
        }
        popoverModel.onBottomSeamChange = { [weak self] flag in
            self?.setBottomSeam(flag)
        }
        popoverModel.onToggleLaunchAtLogin = { [weak self] in
            self?.toggleLaunchAtLogin()
        }
        popoverModel.onRequestPermission = { [weak self] in
            self?.requestPermission()
        }
        popoverModel.onRestartApp = { [weak self] in
            self?.relaunchApp()
        }
        popoverModel.onCheckForUpdates = { [weak self] in
            self?.checkForUpdates()
        }
        popoverModel.onInstallUpdate = { [weak self] release in
            self?.installUpdate(release)
        }
        popoverModel.onOpenReleases = { [weak self] in
            self?.openReleasesPage()
        }
        popoverModel.onResetDefaults = { [weak self] in
            self?.resetToDefaults()
        }
        popoverModel.onQuit = { [weak self] in
            self?.quitApp()
        }

        let hosting = NSHostingController(rootView: ControlPopoverView(model: popoverModel))
        hosting.sizingOptions = .preferredContentSize

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = hosting
        popover.delegate = self
        controlPopover = popover
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button, let popover = controlPopover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            syncPopoverModelState()
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func popoverWillShow(_ notification: Notification) {
        syncPopoverModelState()
    }

    private func syncPopoverModelState() {
        if popoverModel.fillMode != fillMode { popoverModel.fillMode = fillMode }
        if popoverModel.syncEngine != syncEngine { popoverModel.syncEngine = syncEngine }
        if popoverModel.contrastPolicy != contrastPolicy { popoverModel.contrastPolicy = contrastPolicy }
        if popoverModel.fillCornerSeam != fillCornerSeam { popoverModel.fillCornerSeam = fillCornerSeam }
        if popoverModel.fillBottomSeam != fillBottomSeam { popoverModel.fillBottomSeam = fillBottomSeam }
        if popoverModel.tuning != tuning { popoverModel.tuning = tuning }
        if popoverModel.hasPermission != lastHasPermission { popoverModel.hasPermission = lastHasPermission }
        let loginEnabled = (SMAppService.mainApp.status == .enabled)
        if popoverModel.launchAtLogin != loginEnabled { popoverModel.launchAtLogin = loginEnabled }
        if popoverModel.liveSubtitle != activeSummary { popoverModel.liveSubtitle = activeSummary }
        if publishedSwatchColorKey != activeSwatchColorKey {
            publishedSwatchColorKey = activeSwatchColorKey
            popoverModel.liveSwatchColor = Self.makeSwatchCGColor(
                rgb: activeSwatchRGB,
                colorSpace: activeSwatchColorSpace,
                isTransparent: activeSwatchIsTransparent
            )
        }
        if popoverModel.isTransparentSwatch != activeSwatchIsTransparent {
            popoverModel.isTransparentSwatch = activeSwatchIsTransparent
        }
    }

    private func loadSettings() {
        let snapshot = settingsStore.load()
        fillMode = snapshot.fillMode
        if fillMode != .paused {
            lastActiveFillMode = fillMode
        }
        syncEngine = snapshot.syncEngine
        contrastPolicy = snapshot.contrastPolicy
        fillCornerSeam = snapshot.fillCornerSeam
        fillBottomSeam = snapshot.fillBottomSeam
        tuning = snapshot.tuning.clamped()
    }

    private func saveSettings() {
        settingsStore.save(
            SettingsStore.Snapshot(
                fillMode: fillMode,
                syncEngine: syncEngine,
                contrastPolicy: contrastPolicy,
                fillCornerSeam: fillCornerSeam,
                fillBottomSeam: fillBottomSeam,
                tuning: tuning
            )
        )
    }

    private func requestPermission() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func relaunchApp() {
        stopAllLiveStreams()
        cancelAllPendingSamples()
        stopPollTimer()
        for (_, entry) in overlays {
            entry.topWindow?.orderOut(nil)
            entry.bottomWindow.orderOut(nil)
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = ["--relaunch"]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            Task { @MainActor in
                if error == nil {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.1"
    }

    private func checkForUpdates() {
        switch popoverModel.updateState {
        case .checking, .downloading, .verifying, .installing:
            return
        default:
            break
        }
        upToDateResetTask?.cancel()
        upToDateResetTask = nil
        popoverModel.updateState = .checking
        let version = currentAppVersion
        let checker = updateChecker
        updateTask?.cancel()
        updateTask = Task { [weak self] in
            do {
                let nextState = try await checker.checkForUpdates(currentVersion: version)
                await MainActor.run {
                    guard let self else { return }
                    self.popoverModel.updateState = nextState
                    if nextState == .upToDate {
                        self.upToDateResetTask?.cancel()
                        self.upToDateResetTask = Task { @MainActor [weak self] in
                            try? await Task.sleep(nanoseconds: 4_000_000_000)
                            guard let self, !Task.isCancelled else { return }
                            if self.popoverModel.updateState == .upToDate {
                                self.popoverModel.updateState = .idle
                            }
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.popoverModel.updateState = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func installUpdate(_ release: UpdateRelease) {
        switch popoverModel.updateState {
        case .downloading, .verifying, .installing:
            return
        default:
            break
        }
        upToDateResetTask?.cancel()
        upToDateResetTask = nil
        let version = currentAppVersion
        let checker = updateChecker
        updateTask?.cancel()
        updateTask = Task { [weak self] in
            await checker.downloadAndInstall(release, currentVersion: version) { @MainActor state in
                self?.popoverModel.updateState = state
            }
        }
    }

    private func openReleasesPage() {
        let targetURL: URL
        if case .available(let release) = popoverModel.updateState {
            targetURL = release.releasePageURL
        } else {
            targetURL = UpdateChecker.fallbackReleasesPageURL
        }
        NSWorkspace.shared.open(targetURL)
    }

    private func toggleActiveMode() {
        if fillMode == .paused {
            setFillMode(lastActiveFillMode, forceSample: lastActiveFillMode == .ambient)
        } else {
            setFillMode(.paused, forceSample: false)
        }
    }

    private func setFillMode(_ mode: FillMode, forceSample: Bool) {
        fillMode = mode
        if mode != .paused {
            lastActiveFillMode = mode
        }
        if mode != .ambient {
            cancelAllPendingSamples()
        }
        displayedAppearance.removeAll()
        lastRenderContext.removeAll()
        saveSettings()
        syncPopoverModelState()
        syncLiveStreams()
        if mode == .paused {
            stopPollTimer()
        } else {
            extendFastPoll(for: 1.8, reschedule: false)
            startPollTimerIfNeeded()
        }
        refreshAllDisplays(forceSample: forceSample)
    }

    private func setSyncEngine(_ engine: SyncEngine) {
        guard syncEngine != engine else { return }
        syncEngine = engine
        if engine != .scrollBurst {
            cancelAllPendingSamples()
        }
        displayedAppearance.removeAll()
        saveSettings()
        syncPopoverModelState()
        syncLiveStreams()
        refreshAllDisplays(forceSample: true)
    }

    private func handleTuningChange(_ newTuning: TuningParameters, knob: TuningKnob) {
        tuning = newTuning.clamped()
        saveSettings()

        switch knob {
        case .topOpacity:
            if fillMode == .ambient {
                reapplyDisplayedTopOpacity()
            }

        case .horizontalSpread, .brightnessCap, .canvasAnchor:
            knobPreviewUntil = Date().addingTimeInterval(0.45)
            invalidateColorCaches()
            if syncEngine == .realtimeStream {
                refreshAllDisplays(forceSample: false)
            } else {
                scheduleThrottledKnobResample()
            }

        case .emaFactor, .transitionDuration:
            break
        }
    }

    private func reapplyDisplayedTopOpacity() {
        guard !lastRenderContext.isEmpty else {
            refreshAllDisplays(forceSample: false)
            return
        }
        for (displayID, entry) in overlays {
            guard entry.topView != nil, entry.geom.menuBarHeight > 0 else { continue }
            guard let ctx = lastRenderContext[displayID] else {
                refreshAllDisplays(forceSample: false)
                return
            }
            var summary = activeSummary
            var swatchRGB = ctx.appearance.primaryRGB
            var isTransparent = false
            applySampledAppearance(
                ctx.appearance,
                ownerName: ctx.ownerName,
                glyphPolarity: ctx.glyphPolarity,
                entry: entry,
                overlap: ctx.overlap,
                spans: ctx.spans,
                bottomSpans: ctx.bottomSpans,
                targetCS: ctx.targetCS,
                colorCrossfadeDuration: 0,
                summary: &summary,
                swatchRGB: &swatchRGB,
                isTransparentSwatch: &isTransparent
            )
        }
    }

    private func scheduleThrottledKnobResample() {
        pendingResampleWorkItem?.cancel()
        pendingResampleWorkItem = nil

        let now = Date()
        let minInterval: TimeInterval = 0.18
        let elapsed = now.timeIntervalSince(lastKnobResampleTime)
        if elapsed >= minInterval {
            lastKnobResampleTime = now
            refreshAllDisplays(forceSample: true)
            return
        }

        let delay = max(0.02, minInterval - elapsed)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.lastKnobResampleTime = Date()
                self.pendingResampleWorkItem = nil
                self.refreshAllDisplays(forceSample: true)
            }
        }
        pendingResampleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func setContrastPolicy(_ policy: ContrastPolicy) {
        guard contrastPolicy != policy else { return }
        contrastPolicy = policy
        saveSettings()
        syncPopoverModelState()
        invalidateColorCaches()
        refreshAllDisplays(forceSample: true)
    }

    private func setCornerSeam(_ flag: Bool) {
        fillCornerSeam = flag
        saveSettings()
        syncPopoverModelState()
        refreshAllDisplays(forceSample: false)
    }

    private func setBottomSeam(_ flag: Bool) {
        fillBottomSeam = flag
        saveSettings()
        syncPopoverModelState()
        refreshAllDisplays(forceSample: false)
    }

    private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Melisma: failed to toggle Launch at Login: %@", error.localizedDescription)
        }
        popoverModel.launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    private func resetToDefaults() {
        cancelAllPendingSamples()
        let defaults = SettingsStore.Snapshot()
        fillMode = defaults.fillMode
        lastActiveFillMode = defaults.fillMode
        syncEngine = defaults.syncEngine
        contrastPolicy = defaults.contrastPolicy
        fillCornerSeam = defaults.fillCornerSeam
        fillBottomSeam = defaults.fillBottomSeam
        tuning = defaults.tuning
        knobPreviewUntil = Date().addingTimeInterval(0.35)
        saveSettings()
        invalidateColorCaches()
        syncPopoverModelState()
        syncLiveStreams()
        extendFastPoll(for: 1.8, reschedule: false)
        startPollTimerIfNeeded()
        refreshAllDisplays(forceSample: true)
    }

    private func quitApp() {
        stopAllLiveStreams()
        NSApp.terminate(nil)
    }

    private func invalidateColorCaches() {
        cachedAppearances.removeAll()
        displayedAppearance.removeAll()
        lastRenderContext.removeAll()
        windowColorCache.removeAll()
        windowColorCacheOrder.removeAll()
        layoutStaticScrollStreak.removeAll()
        titleUnchangedStreak.removeAll()
        titleTriggerCooldownUntil.removeAll()
    }

    private func buttonGlyphPolarity() -> MenuBarGlyphPolarity {
        let match = statusItem?.button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        return (match == .aqua) ? .darkText : .lightText
    }

    private func isButtonScreen(_ screen: NSScreen) -> Bool {
        if let btnScreen = statusItem?.button?.window?.screen {
            return btnScreen == screen
        }
        let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first
        return screen == primary
    }

    private func polarity(for displayID: CGDirectDisplayID) -> MenuBarGlyphPolarity {
        if let cached = displayPolarities[displayID] {
            return cached
        }
        return buttonGlyphPolarity()
    }

    private func primaryPolarity() -> MenuBarGlyphPolarity {
        for (displayID, entry) in overlays where isButtonScreen(entry.geom.screen) {
            return polarity(for: displayID)
        }
        return buttonGlyphPolarity()
    }

    @discardableResult
    private func applyWallpaperSample(
        _ sample: ColorSampler.WallpaperLuminanceSample,
        for displayID: CGDirectDisplayID,
        isPrimary: Bool,
        allowResample: Bool
    ) -> Bool {
        wallpaperNeedsSample.remove(displayID)
        let nextBgLuma = Double(sample.p85)
        let prevBgLuma = displayWallpaperLuminance[displayID]
        let bgLumaChanged = prevBgLuma.map { abs($0 - nextBgLuma) > 0.005 } ?? true
        displayWallpaperLuminance[displayID] = nextBgLuma

        if !isPrimary {
            let resolved: MenuBarGlyphPolarity = (sample.mean > 0.58) ? .darkText : .lightText
            if displayPolarities[displayID] != resolved {
                displayPolarities[displayID] = resolved
                if allowResample {
                    invalidateColorCaches()
                    refreshAllDisplays(forceSample: true)
                }
                return true
            }
        }

        if bgLumaChanged && fillMode == .ambient && allowResample {
            reapplyDisplayedTopOpacity()
        }
        return false
    }

    /// Marks displays needing a wallpaper luminance update (piggybacked onto the next unified
    /// capture when a window is present, eliminating standalone wallpaper captures).
    private func refreshDisplayPolarities(forceSecondary: Bool) {
        let btnPolarity = buttonGlyphPolarity()
        var primaryChanged = false

        for (displayID, entry) in overlays {
            guard entry.geom.menuBarHeight > 0 else { continue }
            let isPrimary = isButtonScreen(entry.geom.screen)
            if isPrimary {
                let hadPrevious = (displayPolarities[displayID] != nil)
                if displayPolarities[displayID] != btnPolarity {
                    displayPolarities[displayID] = btnPolarity
                    if hadPrevious {
                        primaryChanged = true
                    }
                }
            } else if displayPolarities[displayID] == nil {
                displayPolarities[displayID] = .lightText
            }

            // Cheap zero-IPC check: mark dirty if the user changed desktop wallpaper image.
            if let currentURL = NSWorkspace.shared.desktopImageURL(for: entry.geom.screen) {
                if lastDesktopImageURLs[displayID] != currentURL {
                    lastDesktopImageURLs[displayID] = currentURL
                    wallpaperNeedsSample.insert(displayID)
                }
            }
            if forceSecondary || displayWallpaperLuminance[displayID] == nil {
                wallpaperNeedsSample.insert(displayID)
            }
        }

        if primaryChanged {
            invalidateColorCaches()
            refreshAllDisplays(forceSample: true)
        }
    }

    private func sampleWallpaperFallbackIfNeeded(displayID: CGDirectDisplayID, entry: DisplayOverlay) {
        guard lastHasPermission,
              wallpaperNeedsSample.contains(displayID),
              !inFlightWallpaperDisplays.contains(displayID),
              entry.geom.menuBarHeight > 0
        else {
            return
        }
        inFlightWallpaperDisplays.insert(displayID)
        let geom = entry.geom
        let isPrimary = isButtonScreen(geom.screen)
        let targetCS = geom.screen.colorSpace?.cgColorSpace
            ?? CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpaceCreateDeviceRGB()

        Task {
            let sample = await sampler.sampleMenuBarWallpaperLuminance(
                displayID: displayID,
                screenCGFrame: geom.cgFrame,
                menuBarHeight: geom.menuBarHeight,
                targetColorSpace: targetCS
            )
            await MainActor.run {
                self.inFlightWallpaperDisplays.remove(displayID)
                guard let sample else { return }
                self.applyWallpaperSample(sample, for: displayID, isPrimary: isPrimary, allowResample: true)
            }
        }
    }

    private func registerNotifications() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(self, selector: #selector(handleAppLaunch), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleWorkspaceChange), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleWorkspaceTopologyChange), name: NSWorkspace.didHideApplicationNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleWorkspaceTopologyChange), name: NSWorkspace.didUnhideApplicationNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleWorkspaceTopologyChange), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleSpaceChange), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleScreensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleScreensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleScreensDidSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleWake), name: NSWorkspace.didWakeNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleSessionResignActive), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleSessionBecomeActive), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleScreenChange), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handlePowerStateChange), name: .NSProcessInfoPowerStateDidChange, object: nil)
        let distCenter = DistributedNotificationCenter.default()
        distCenter.addObserver(
            self,
            selector: #selector(handleThemeChange),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil
        )
        distCenter.addObserver(
            self,
            selector: #selector(handleScreenLocked),
            name: Notification.Name("com.apple.screenIsLocked"),
            object: nil
        )
        distCenter.addObserver(
            self,
            selector: #selector(handleScreenUnlocked),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )
    }

    @objc nonisolated private func handlePowerStateChange() {
        Task { @MainActor [weak self] in
            self?.reschedulePollTimerIfNeeded(now: Date())
        }
    }

    @objc private func handleScreensDidSleep() {
        isScreenSleeping = true
        suspendProcessing()
    }

    @objc private func handleScreensDidWake() {
        isScreenSleeping = false
        resumeProcessingIfActive()
    }

    @objc private func handleScreenLocked() {
        isScreenLocked = true
        suspendProcessing()
    }

    @objc private func handleScreenUnlocked() {
        isScreenLocked = false
        isScreenSleeping = false
        resumeProcessingIfActive()
    }

    @objc private func handleSessionResignActive() {
        isSessionInactive = true
        suspendProcessing()
    }

    @objc private func handleSessionBecomeActive() {
        isSessionInactive = false
        resumeProcessingIfActive()
    }

    @objc private func handleAppLaunch() {
        guard !isSuspended else { return }
        // Cold-launched apps (e.g. Safari) take ~0.2–2.0s to create and paint their first window;
        // keep zero-capture window-list polling responsive during launch so window birth is caught immediately.
        extendFastPoll(for: 3.0)
    }

    @objc private func handleWorkspaceChange() {
        guard !isSuspended else { return }
        layoutGeneration &+= 1
        lastWorkspaceActivateTime = Date()
        extendFastPoll(for: 3.0)

        // Paint cached per-layout appearance immediately (< 5ms). If the target layout is already
        // cached, wait 40ms so AppKit finishes drawing the active titlebar before the single refresh;
        // if uncached (first visit), capture immediately at 0ms for instant responsiveness.
        pendingWorkspaceRefreshWorkItem?.cancel()
        pendingWorkspaceRefreshWorkItem = nil
        refreshAllDisplays(forceSample: false, deferCapture: true)

        let allCached = overlays.keys.allSatisfy { displayID in
            guard let snap = latestSnapshots[displayID]?.snapshot, !snap.topWindows.isEmpty else { return true }
            return windowColorCache[TopLayoutKey(snapshot: snap)] != nil
        }

        if !allCached {
            refreshAllDisplays(forceSample: true)
            return
        }

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingWorkspaceRefreshWorkItem = nil
                self.refreshAllDisplays(forceSample: true)
            }
        }
        pendingWorkspaceRefreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025, execute: work)
    }

    @objc private func handleWorkspaceTopologyChange() {
        guard !isSuspended else { return }
        layoutGeneration &+= 1
        extendFastPoll(for: 1.5)
        refreshAllDisplays(forceSample: false)
    }

    @objc private func handleWake() {
        isScreenSleeping = false
        resumeProcessingIfActive()
    }

    @objc private func handleSpaceChange() {
        guard !isSuspended else { return }
        layoutGeneration &+= 1
        cancelAllPendingSamples()
        extendFastPoll(for: 1.8)
        invalidateColorCaches()
        canvasAnchors.removeAll()
        lastCanvasSampleTime.removeAll()
        lastSampledLayout.removeAll()
        lastSampledTitles.removeAll()
        refreshDisplayPolarities(forceSecondary: true)
        refreshAllDisplays(forceSample: true)
    }

    @objc private func handleThemeChange() {
        layoutGeneration &+= 1
        cancelAllPendingSamples()
        themeTransitionUntil = Date().addingTimeInterval(1.1)
        extendFastPoll(for: 1.8)
        // Drop stale per-window/cached colors while keeping `displayedAppearance` as the smooth
        // crossfade starting point so the menu bar transitions seamlessly rather than flashing.
        cachedAppearances.removeAll()
        windowColorCache.removeAll()
        windowColorCacheOrder.removeAll()
        canvasAnchors.removeAll()
        canvasAnchorCache.removeAll()
        canvasAnchorCacheOrder.removeAll()
        lastCanvasSampleTime.removeAll()
        layoutStaticScrollStreak.removeAll()
        titleUnchangedStreak.removeAll()
        titleTriggerCooldownUntil.removeAll()

        refreshDisplayPolarities(forceSecondary: true)
        // Track macOS's ~0.75s Light/Dark crossfade with 3 unified captures (instead of a 30fps burst).
        let delays: [TimeInterval] = [0.06, 0.42, 0.85]
        for (idx, delay) in delays.enumerated() {
            let isFinal = (idx == delays.count - 1)
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isSuspended else { return }
                    if isFinal {
                        self.refreshDisplayPolarities(forceSecondary: true)
                    }
                    self.refreshAllDisplays(forceSample: true)
                }
            }
            themeCaptureWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    @objc private func handleScreenChange() {
        layoutGeneration &+= 1
        cancelAllPendingSamples()
        stopAllLiveStreams()
        extendFastPoll(for: 1.8)
        Task {
            await sampler.invalidateFilters()
        }
        latestSnapshots.removeAll()
        displayPolarities.removeAll()
        displayWallpaperLuminance.removeAll()
        wallpaperNeedsSample.removeAll()
        lastDesktopImageURLs.removeAll()
        displayedAppearance.removeAll()
        canvasAnchors.removeAll()
        lastCanvasSampleTime.removeAll()
        inFlightCanvasDisplays.removeAll()
        inFlightWallpaperDisplays.removeAll()
        rebuildOverlays()
        refreshDisplayPolarities(forceSecondary: true)
        syncLiveStreams()
        refreshAllDisplays(forceSample: true)
    }

    private func stopAllLiveStreams() {
        for (_, stream) in liveStreams {
            stream.stop()
        }
        liveStreams.removeAll()
    }

    private func syncLiveStreams() {
        let shouldRun = !isSuspended && (syncEngine == .realtimeStream) && lastHasPermission && needsColorSampling
        guard shouldRun else {
            stopAllLiveStreams()
            return
        }

        let activeIDs = Set(overlays.compactMap { ($0.value.geom.menuBarHeight > 0 && $0.value.topView != nil) ? $0.key : nil })
        for (displayID, stream) in liveStreams where !activeIDs.contains(displayID) {
            stream.stop()
            liveStreams.removeValue(forKey: displayID)
        }

        for (displayID, entry) in overlays where entry.geom.menuBarHeight > 0 && entry.topView != nil {
            guard liveStreams[displayID] == nil else { continue }
            let targetCS = entry.geom.screen.colorSpace?.cgColorSpace
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpaceCreateDeviceRGB()

            let stream = LiveColorStream(
                geom: entry.geom,
                targetColorSpace: targetCS
            ) { [weak self] sampled in
                self?.handleLiveStreamSample(sampled, for: displayID, targetCS: targetCS)
            }
            liveStreams[displayID] = stream
            stream.start()
        }
    }

    private static func makeSwatchCGColor(
        rgb: SIMD3<Float>,
        colorSpace: CGColorSpace,
        isTransparent: Bool
    ) -> CGColor {
        if isTransparent {
            return cachedClearColor
        }
        return CGColor(
            colorSpace: colorSpace,
            components: [
                CGFloat(max(0, min(1, rgb.x))),
                CGFloat(max(0, min(1, rgb.y))),
                CGFloat(max(0, min(1, rgb.z))),
                1.0
            ]
        ) ?? cachedOledBlack
    }

    private func updateLiveReadout(
        summary: String,
        swatchRGB: SIMD3<Float>,
        colorSpace: CGColorSpace,
        isTransparent: Bool = false
    ) {
        let colorKey = isTransparent ? UInt32.max : ColorSampler.quantizedRGBKey(swatchRGB)
        activeSummary = summary
        activeSwatchRGB = swatchRGB
        activeSwatchColorSpace = colorSpace
        activeSwatchColorKey = colorKey
        activeSwatchIsTransparent = isTransparent

        guard controlPopover?.isShown == true else { return }
        if popoverModel.liveSubtitle != summary {
            popoverModel.liveSubtitle = summary
        }
        if publishedSwatchColorKey != colorKey {
            publishedSwatchColorKey = colorKey
            popoverModel.liveSwatchColor = Self.makeSwatchCGColor(
                rgb: swatchRGB,
                colorSpace: colorSpace,
                isTransparent: isTransparent
            )
        }
        if popoverModel.isTransparentSwatch != isTransparent {
            popoverModel.isTransparentSwatch = isTransparent
        }
    }

    private func combinedOwnerName(for windows: [TopWindowCandidate]) -> String {
        var unique: [String] = []
        unique.reserveCapacity(windows.count)
        for win in windows {
            if !unique.contains(win.ownerName) {
                unique.append(win.ownerName)
            }
        }
        switch unique.count {
        case 0: return "App"
        case 1: return unique[0]
        case 2: return "\(unique[0]) + \(unique[1])"
        default: return "\(unique[0]) + \(unique[1]) +\(unique.count - 2)"
        }
    }

    private func windowFracs(for windows: [TopWindowCandidate], on geom: ScreenGeometry) -> [ClosedRange<CGFloat>] {
        let screenW = max(1, geom.cgFrame.width)
        return windows.compactMap { win in
            let x0 = max(0, win.cgBounds.minX - geom.cgFrame.minX)
            let x1 = min(geom.cgFrame.width, win.cgBounds.maxX - geom.cgFrame.minX)
            guard x1 - x0 >= 40 else { return nil }
            let f0 = max(0, min(1, x0 / screenW))
            let f1 = max(f0, min(1, x1 / screenW))
            return f0...f1
        }
    }

    private func handleLiveStreamSample(
        _ sampled: SampledAppearance,
        for displayID: CGDirectDisplayID,
        targetCS: CGColorSpace
    ) {
        guard !isSuspended,
              syncEngine == .realtimeStream,
              needsColorSampling,
              let entry = overlays[displayID],
              entry.topView != nil,
              entry.geom.menuBarHeight > 0
        else { return }

        let mouseLoc = NSEvent.mouseLocation
        let cursorInMenuBar =
            mouseLoc.y >= entry.geom.screen.frame.maxY - entry.geom.menuBarHeight - 4 &&
            mouseLoc.x >= entry.geom.screen.frame.minX &&
            mouseLoc.x <= entry.geom.screen.frame.maxX
        guard !cursorInMenuBar else { return }

        let now = Date()
        let freshSnap: DisplayWindowSnapshot
        if let cached = latestSnapshots[displayID],
           cached.generation == layoutGeneration,
           now.timeIntervalSince(cached.capturedAt) < 0.75
        {
            freshSnap = cached.snapshot
        } else {
            freshSnap = WindowInspector.snapshot(on: entry.geom)
            latestSnapshots[displayID] = CachedWindowSnapshot(
                snapshot: freshSnap,
                capturedAt: now,
                generation: layoutGeneration
            )
        }
        guard !freshSnap.missionControlActive,
              !freshSnap.overlayBlocksCapture,
              !freshSnap.topWindows.isEmpty
        else {
            return
        }

        let topWindows = freshSnap.topWindows
        let orderedIDs = topWindows.map(\.windowID)
        let layoutKey = TopLayoutKey(snapshot: freshSnap)
        let ownerLabel = combinedOwnerName(for: topWindows)
        let isWindowSwitch = lastSampledLayout[displayID] != orderedIDs
        lastSampledLayout[displayID] = orderedIDs
        lastSampledBounds[displayID] = topWindows.map(\.cgBounds)
        lastSampleTime[displayID] = now

        cachedAppearances[displayID] = sampled
        storeWindowColor(sampled, for: layoutKey)
        displayedAppearance[displayID] = sampled

        let freshSpans: [ClosedRange<CGFloat>] = topWindows.compactMap { win in
            let x0 = max(0, win.cgBounds.minX - entry.geom.cgFrame.minX)
            let x1 = min(entry.geom.cgFrame.width, win.cgBounds.maxX - entry.geom.cgFrame.minX)
            return (x1 - x0 > 4) ? (x0...x1) : nil
        }
        let freshBottomSpans: [ClosedRange<CGFloat>] = freshSnap.bottomWindows.compactMap { win in
            let x0 = max(0, win.cgBounds.minX - entry.geom.cgFrame.minX)
            let x1 = min(entry.geom.cgFrame.width, win.cgBounds.maxX - entry.geom.cgFrame.minX)
            return (x1 - x0 > 4) ? (x0...x1) : nil
        }

        let overlap = fillCornerSeam ? cornerOverlapPt : 0
        let displayPolarity = polarity(for: displayID)
        lastRenderContext[displayID] = DisplayRenderContext(
            appearance: sampled,
            ownerName: ownerLabel,
            glyphPolarity: displayPolarity,
            overlap: overlap,
            spans: freshSpans,
            bottomSpans: freshBottomSpans,
            targetCS: targetCS
        )

        let isThemeTransition = (now < themeTransitionUntil)
        let emaGlideScale = 0.72 + (1.0 - tuning.emaFactor) * 0.65
        let smoothDuration = max(0.14, tuning.transitionDuration * emaGlideScale)
        let crossfade = (now < knobPreviewUntil)
            ? 0.04
            : (isThemeTransition
                ? max(0.24, smoothDuration)
                : (isWindowSwitch ? min(0.24, smoothDuration * 0.85) : smoothDuration))
        var updatedSummary = activeSummary
        var swatchRGB = sampled.primaryRGB
        var isTransparent = false
        applySampledAppearance(
            sampled,
            ownerName: ownerLabel,
            glyphPolarity: displayPolarity,
            entry: entry,
            overlap: overlap,
            spans: freshSpans,
            bottomSpans: freshBottomSpans,
            targetCS: targetCS,
            colorCrossfadeDuration: crossfade,
            summary: &updatedSummary,
            swatchRGB: &swatchRGB,
            isTransparentSwatch: &isTransparent
        )
        if isButtonScreen(entry.geom.screen) || overlays.count == 1 {
            updateLiveReadout(
                summary: updatedSummary,
                swatchRGB: swatchRGB,
                colorSpace: targetCS,
                isTransparent: isTransparent
            )
        }
    }

    private func storeWindowColor(_ appearance: SampledAppearance, for layoutKey: TopLayoutKey) {
        windowColorCache[layoutKey] = appearance
        if let idx = windowColorCacheOrder.firstIndex(of: layoutKey) {
            windowColorCacheOrder.remove(at: idx)
        }
        windowColorCacheOrder.append(layoutKey)
        while windowColorCacheOrder.count > maxWindowCacheEntries {
            let oldest = windowColorCacheOrder.removeFirst()
            windowColorCache.removeValue(forKey: oldest)
        }
    }

    private func storeCanvasAnchor(_ anchor: CanvasColorAnchor, for layoutKey: TopLayoutKey) {
        canvasAnchorCache[layoutKey] = anchor
        if let idx = canvasAnchorCacheOrder.firstIndex(of: layoutKey) {
            canvasAnchorCacheOrder.remove(at: idx)
        }
        canvasAnchorCacheOrder.append(layoutKey)
        while canvasAnchorCacheOrder.count > maxWindowCacheEntries {
            let oldest = canvasAnchorCacheOrder.removeFirst()
            canvasAnchorCache.removeValue(forKey: oldest)
        }
    }

    /// On-demand canvas anchor capture used exclusively by `realtimeStream` (`SCStream`) mode
    /// on window switches, bounds changes, or explicit resets — never on an idle periodic timer.
    private func scheduleRealtimeCanvasAnchorIfNeeded(
        displayID: CGDirectDisplayID,
        layoutKey: TopLayoutKey,
        boundsList: [CGRect],
        screenCGFrame: CGRect,
        targetCS: CGColorSpace,
        activeOverlayPIDs: Set<pid_t>,
        force: Bool,
        isWindowSwitch: Bool
    ) {
        guard !isSuspended,
              syncEngine == .realtimeStream,
              fillMode == .ambient,
              lastHasPermission,
              tuning.canvasAnchor > 0.001,
              !inFlightCanvasDisplays.contains(displayID)
        else {
            return
        }

        let now = Date()
        guard force || isWindowSwitch || canvasAnchors[displayID] == nil else {
            return
        }

        inFlightCanvasDisplays.insert(displayID)
        lastCanvasSampleTime[displayID] = now

        Task {
            let sampledAnchor = await sampler.sampleCanvasAnchor(
                displayID: displayID,
                screenCGFrame: screenCGFrame,
                windowBoundsListCG: boundsList,
                targetColorSpace: targetCS,
                activeOverlayPIDs: activeOverlayPIDs
            )
            await MainActor.run {
                self.inFlightCanvasDisplays.remove(displayID)
                guard !self.isSuspended,
                      self.syncEngine == .realtimeStream,
                      self.fillMode == .ambient,
                      self.tuning.canvasAnchor > 0.001,
                      let sampledAnchor
                else {
                    return
                }

                if let cached = self.latestSnapshots[displayID],
                   (cached.snapshot.missionControlActive
                    || cached.snapshot.topWindows.isEmpty
                    || TopLayoutKey(snapshot: cached.snapshot) != layoutKey)
                {
                    return
                }

                let previous = self.canvasAnchors[displayID]
                let merged: CanvasColorAnchor
                if let previous, !isWindowSwitch {
                    merged = previous.blended(toward: sampledAnchor, alpha: 0.35)
                } else {
                    merged = sampledAnchor
                }

                self.canvasAnchors[displayID] = merged
                self.storeCanvasAnchor(merged, for: layoutKey)
                self.liveStreams[displayID]?.updateCanvasAnchor(merged, strength: self.tuning.canvasAnchor)
            }
        }
    }

    private func rebuildOverlays() {
        for (_, entry) in overlays {
            entry.topWindow?.orderOut(nil)
            entry.bottomWindow.orderOut(nil)
        }
        overlays.removeAll()

        let geoms = ScreenGeometry.allScreens()
        let backingLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.normalWindow)) - 1)

        func makeBackingWindow(
            frame: NSRect,
            screenCS: NSColorSpace?,
            menuBarHeight: CGFloat,
            isBottomStrip: Bool
        ) -> (MelismaWindow, MelismaBackingView) {
            let win = MelismaWindow(
                contentRect: frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.level = backingLevel
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.ignoresMouseEvents = true
            win.hidesOnDeactivate = false
            // Keep default .readOnly sharingType so macOS screenshots & screen-sharing preserve
            // Melisma's menu-bar fusion (SCContentFilter already excludes Melisma's own PID).
            if let screenCS {
                win.colorSpace = screenCS
            }
            win.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
            win.setFrame(frame, display: true)

            let view = MelismaBackingView(
                frame: NSRect(origin: .zero, size: frame.size),
                menuBarHeight: menuBarHeight,
                isBottomStrip: isBottomStrip
            )
            win.contentView = view
            win.orderFrontRegardless()
            return (win, view)
        }

        for geom in geoms {
            var topWin: MelismaWindow?
            var topView: MelismaBackingView?
            if geom.menuBarHeight > 0 {
                let totalTopHeight = geom.menuBarHeight + cornerOverlapPt
                let topFrame = NSRect(
                    x: geom.screen.frame.minX,
                    y: geom.screen.frame.maxY - totalTopHeight,
                    width: geom.screen.frame.width,
                    height: totalTopHeight
                )
                let created = makeBackingWindow(
                    frame: topFrame,
                    screenCS: geom.screen.colorSpace,
                    menuBarHeight: geom.menuBarHeight,
                    isBottomStrip: false
                )
                topWin = created.0
                topView = created.1
            }

            let bottomFrame = NSRect(
                x: geom.screen.frame.minX,
                y: geom.screen.frame.minY + geom.bottomDockInset,
                width: geom.screen.frame.width,
                height: bottomStripHeightPt
            )
            let (bottomWin, bottomView) = makeBackingWindow(
                frame: bottomFrame,
                screenCS: geom.screen.colorSpace,
                menuBarHeight: 0,
                isBottomStrip: true
            )

            overlays[geom.displayID] = DisplayOverlay(
                topWindow: topWin,
                topView: topView,
                bottomWindow: bottomWin,
                bottomView: bottomView,
                geom: geom
            )
        }
    }

    private func refreshAllDisplays(forceSample: Bool, deferCapture: Bool = false) {
        guard !isSuspended else { return }
        let now = Date()
        if !lastHasPermission && now.timeIntervalSince(lastPermCheckTime) >= 2.0 {
            lastPermCheckTime = now
            let freshPerm = CGPreflightScreenCaptureAccess()
            if freshPerm != lastHasPermission {
                lastHasPermission = freshPerm
                popoverModel.hasPermission = freshPerm
                refreshDisplayPolarities(forceSecondary: true)
                syncLiveStreams()
            }
        }
        let hasPerm = lastHasPermission

        if fillMode == .paused {
            cancelAllPendingSamples()
            displayedAppearance.removeAll()
            lastRenderContext.removeAll()
            let pausedText = "\(L("status.paused")) · \(primaryPolarity().label)"
            updateLiveReadout(
                summary: pausedText,
                swatchRGB: SIMD3<Float>(0.25, 0.25, 0.25),
                colorSpace: Self.defaultColorSpace,
                isTransparent: true
            )
            for (_, entry) in overlays {
                entry.topView?.updateTop(
                    menuBarHeight: entry.geom.menuBarHeight,
                    cornerOverlap: 0,
                    seamSpans: [],
                    barRGB: [],
                    cornerRGB: [],
                    barSignature: [],
                    cornerSignature: [],
                    topOpacity: 1.0,
                    visible: false,
                    fadeDuration: 0.07
                )
                entry.bottomView.updateBottom(
                    seamSpans: [],
                    color: Self.cachedClearColor,
                    visible: false,
                    fadeDuration: 0.07
                )
            }
            return
        }

        let mouseLoc = NSEvent.mouseLocation
        // Fetch the window list ONCE per tick and share across all displays (cuts WindowServer IPC by 1/N).
        let sharedRawWindowList = WindowInspector.fetchRawWindowList()
        var primarySummary = "\(L("status.noTopWindow")) · \(primaryPolarity().label)"
        var primarySwatchRGB = SIMD3<Float>(0.14, 0.14, 0.14)
        var primarySwatchCS = Self.defaultColorSpace
        var primaryTransparent = true

        for (displayID, entry) in overlays {
            let geom = entry.geom
            let snapshot = WindowInspector.snapshot(on: geom, rawList: sharedRawWindowList)
            latestSnapshots[displayID] = CachedWindowSnapshot(
                snapshot: snapshot,
                capturedAt: now,
                generation: layoutGeneration
            )
            let displayPolarity = polarity(for: displayID)
            let isPrimaryScreen = isButtonScreen(geom.screen) || overlays.count == 1

            if snapshot.missionControlActive {
                extendFastPoll(for: 1.8, reschedule: false)
                liveStreams[displayID]?.setFrozen(true)
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: 0,
                    seamSpans: [],
                    barRGB: [],
                    cornerRGB: [],
                    barSignature: [],
                    cornerSignature: [],
                    topOpacity: CGFloat(tuning.topOpacity),
                    visible: false,
                    fadeDuration: 0.06
                )
                entry.bottomView.updateBottom(
                    seamSpans: [],
                    color: Self.cachedClearColor,
                    visible: false,
                    fadeDuration: 0.06
                )
                if isPrimaryScreen {
                    primarySummary = "Mission Control · \(displayPolarity.label)"
                    primarySwatchCS = geom.screen.colorSpace?.cgColorSpace ?? Self.defaultColorSpace
                    primaryTransparent = true
                }
                continue
            }

            let topWindows = snapshot.topWindows
            let spans: [ClosedRange<CGFloat>] = topWindows.compactMap { win in
                let x0 = max(0, win.cgBounds.minX - geom.cgFrame.minX)
                let x1 = min(geom.cgFrame.width, win.cgBounds.maxX - geom.cgFrame.minX)
                return (x1 - x0 > 4) ? (x0...x1) : nil
            }
            let bottomSpans: [ClosedRange<CGFloat>] = snapshot.bottomWindows.compactMap { win in
                let x0 = max(0, win.cgBounds.minX - geom.cgFrame.minX)
                let x1 = min(geom.cgFrame.width, win.cgBounds.maxX - geom.cgFrame.minX)
                return (x1 - x0 > 4) ? (x0...x1) : nil
            }
            let overlap = fillCornerSeam ? cornerOverlapPt : 0
            let targetCS = geom.screen.colorSpace?.cgColorSpace ?? Self.defaultColorSpace

            // Barless display ("Displays have separate Spaces = OFF" on secondary, or auto-hidden
            // menu bar on non-notched display): never paint over the top strip or run menu-bar sampling.
            if geom.menuBarHeight <= 0 || entry.topView == nil {
                liveStreams[displayID]?.setFrozen(true)
                let showBottom = (fillMode == .pureBlack) && fillBottomSeam && !bottomSpans.isEmpty
                entry.bottomView.updateBottom(
                    seamSpans: showBottom ? bottomSpans : [],
                    color: Self.cachedOledBlack,
                    visible: showBottom
                )
                if isPrimaryScreen {
                    primarySummary = "\(L("status.menuBarHidden")) · \(displayPolarity.label)"
                    primarySwatchCS = targetCS
                    primaryTransparent = true
                }
                continue
            }

            if fillMode == .pureBlack {
                displayedAppearance.removeValue(forKey: displayID)
                lastRenderContext.removeValue(forKey: displayID)
                let blackAppearance = Self.pureBlackAppearance
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans.isEmpty ? [0...geom.cgFrame.width] : spans,
                    barRGB: blackAppearance.barRGB,
                    cornerRGB: blackAppearance.cornerRGB,
                    barSignature: blackAppearance.barSignature,
                    cornerSignature: blackAppearance.cornerSignature,
                    colorSpace: targetCS,
                    topOpacity: 1.0,
                    maskMenuBarToSpans: false,
                    visible: true
                )
                let showBottom = fillBottomSeam && !bottomSpans.isEmpty
                entry.bottomView.updateBottom(
                    seamSpans: showBottom ? bottomSpans : [],
                    color: Self.cachedOledBlack,
                    visible: showBottom
                )
                if isPrimaryScreen {
                    primarySummary = "\(L("fillMode.pureBlack.title")) · #000000 · \(displayPolarity.label)"
                    primarySwatchRGB = blackAppearance.primaryRGB
                    primarySwatchCS = targetCS
                    primaryTransparent = false
                }
                continue
            }

            guard !topWindows.isEmpty else {
                liveStreams[displayID]?.setFrozen(true)
                lastSampledLayout.removeValue(forKey: displayID)
                lastSampledBounds.removeValue(forKey: displayID)
                lastSampledTitles.removeValue(forKey: displayID)
                displayedAppearance.removeValue(forKey: displayID)
                lastRenderContext.removeValue(forKey: displayID)
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: 0,
                    seamSpans: [],
                    barRGB: [],
                    cornerRGB: [],
                    barSignature: [],
                    cornerSignature: [],
                    topOpacity: CGFloat(tuning.topOpacity),
                    visible: false,
                    fadeDuration: 0.07
                )
                entry.bottomView.updateBottom(
                    seamSpans: [],
                    color: Self.cachedOledBlack,
                    visible: false,
                    fadeDuration: 0.07
                )
                sampleWallpaperFallbackIfNeeded(displayID: displayID, entry: entry)
                continue
            }

            let ownerLabel = combinedOwnerName(for: topWindows)
            let orderedIDs = topWindows.map(\.windowID)
            let layoutKey = TopLayoutKey(snapshot: snapshot)
            let boundsList = topWindows.map(\.cgBounds)
            let titles = topWindows.map(\.windowTitle)

            if !hasPerm {
                let fbAppearance = Self.permissionFallbackAppearance
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: fbAppearance.barRGB,
                    cornerRGB: fbAppearance.cornerRGB,
                    barSignature: fbAppearance.barSignature,
                    cornerSignature: fbAppearance.cornerSignature,
                    colorSpace: targetCS,
                    topOpacity: CGFloat(tuning.topOpacity),
                    visible: true
                )
                let showBottom = fillBottomSeam && !bottomSpans.isEmpty
                entry.bottomView.updateBottom(
                    seamSpans: showBottom ? bottomSpans : [],
                    color: Self.cachedOledBlack,
                    visible: showBottom
                )
                if isPrimaryScreen {
                    primarySummary = "\(ownerLabel) · \(L("status.waitingPermission"))"
                    primarySwatchRGB = fbAppearance.primaryRGB
                    primarySwatchCS = targetCS
                    primaryTransparent = false
                }
                continue
            }

            let changedWindow = lastSampledLayout[displayID] != orderedIDs
            let changedBounds = !changedWindow && lastSampledBounds[displayID] != boundsList
            let hadPriorTitles = (lastSampledTitles[displayID] != nil)
            let changedTitle = !changedWindow && !changedBounds && hadPriorTitles && lastSampledTitles[displayID] != titles
            if changedWindow || changedBounds {
                extendFastPoll(for: 1.5, reschedule: false)
            }
            if changedWindow {
                canvasAnchors[displayID] = canvasAnchorCache[layoutKey]
            }

            // Instant Per-Layout Cache (< 5ms on Cmd+Tab / Split View focus switch) while background refresh confirms.
            if let immediate = (!changedWindow ? (displayedAppearance[displayID] ?? cachedAppearances[displayID]) : windowColorCache[layoutKey]) {
                if changedWindow {
                    cachedAppearances[displayID] = immediate
                    displayedAppearance[displayID] = immediate
                } else if displayedAppearance[displayID] == nil {
                    displayedAppearance[displayID] = immediate
                }
                lastRenderContext[displayID] = DisplayRenderContext(
                    appearance: immediate,
                    ownerName: ownerLabel,
                    glyphPolarity: displayPolarity,
                    overlap: overlap,
                    spans: spans,
                    bottomSpans: bottomSpans,
                    targetCS: targetCS
                )
                let crossfade = changedWindow
                    ? min(0.24, max(0.18, tuning.transitionDuration * 0.62))
                    : tuning.transitionDuration
                var displaySummary = primarySummary
                var swatchRGB = immediate.primaryRGB
                var isTransparent = false
                applySampledAppearance(
                    immediate,
                    ownerName: ownerLabel,
                    glyphPolarity: displayPolarity,
                    entry: entry,
                    overlap: overlap,
                    spans: spans,
                    bottomSpans: bottomSpans,
                    targetCS: targetCS,
                    colorCrossfadeDuration: crossfade,
                    summary: &displaySummary,
                    swatchRGB: &swatchRGB,
                    isTransparentSwatch: &isTransparent
                )
                if isPrimaryScreen {
                    primarySummary = displaySummary
                    primarySwatchRGB = swatchRGB
                    primarySwatchCS = targetCS
                    primaryTransparent = isTransparent
                }
            } else if isPrimaryScreen {
                primarySummary = "\(ownerLabel) · \(L("status.sampling")) · \(displayPolarity.label)"
                primarySwatchCS = targetCS
            }

            // Hover / Menu Sampling Freeze: avoid sampling while cursor is in menu bar or a popup menu is open.
            let cursorInMenuBar =
                mouseLoc.y >= geom.screen.frame.maxY - geom.menuBarHeight - 4 &&
                mouseLoc.x >= geom.screen.frame.minX &&
                mouseLoc.x <= geom.screen.frame.maxX
            let samplingFrozen = snapshot.overlayBlocksCapture || cursorInMenuBar

            if syncEngine == .realtimeStream {
                if !samplingFrozen {
                    scheduleRealtimeCanvasAnchorIfNeeded(
                        displayID: displayID,
                        layoutKey: layoutKey,
                        boundsList: boundsList,
                        screenCGFrame: geom.cgFrame,
                        targetCS: targetCS,
                        activeOverlayPIDs: snapshot.activeSystemOverlayPIDs,
                        force: forceSample || changedBounds || changedTitle,
                        isWindowSwitch: changedWindow
                    )
                }
                if wallpaperNeedsSample.contains(displayID) {
                    sampleWallpaperFallbackIfNeeded(displayID: displayID, entry: entry)
                }
                let fracs = windowFracs(for: topWindows, on: geom)
                let unionStartFrac = fracs.map(\.lowerBound).min() ?? 0.0
                let unionEndFrac = fracs.map(\.upperBound).max() ?? 1.0
                liveStreams[displayID]?.updateState(
                    frozen: samplingFrozen,
                    winStartFrac: unionStartFrac,
                    winEndFrac: unionEndFrac,
                    windowFracs: fracs,
                    glyphPolarity: displayPolarity,
                    applyContrastGuard: applyContrastGuard,
                    horizontalSpread: tuning.horizontalSpread,
                    brightnessCap: tuning.brightnessCap,
                    canvasAnchor: (tuning.canvasAnchor > 0.001) ? canvasAnchors[displayID] : nil,
                    canvasAnchorStrength: tuning.canvasAnchor
                )
                lastSampledLayout[displayID] = orderedIDs
                lastSampledBounds[displayID] = boundsList
                lastSampledTitles[displayID] = titles
                continue
            }

            guard !deferCapture && (forceSample || pendingWorkspaceRefreshWorkItem == nil) else { continue }

            // Strictly event-driven Smart Burst: 0 idle captures/sec when window layout, bounds, and
            // titles are static. Captures only fire on real topology/title/theme/user events.
            let frontWindowID = orderedIDs[0]
            var shouldSample = false
            var reason: SampleTriggerReason = .poll
            var forceCanvasAnchor = false

            if changedWindow && windowColorCache[layoutKey] == nil {
                scheduleNewWindowSettle(displayID: displayID, expectedOrderedIDs: orderedIDs)
            }

            if forceSample {
                shouldSample = true
                reason = .workspace
                forceCanvasAnchor = (canvasAnchors[displayID] == nil)
                    || (now.timeIntervalSince(lastCanvasSampleTime[displayID] ?? .distantPast) >= 15.0)
            } else if changedWindow {
                shouldSample = true
                reason = .workspace
                forceCanvasAnchor = (canvasAnchors[displayID] == nil)
            } else if changedBounds {
                let lastBoundsCap = lastBoundsCaptureTime[displayID] ?? .distantPast
                if !isMouseDragging || now.timeIntervalSince(lastBoundsCap) >= BurstBackoff.dragCaptureMinInterval {
                    shouldSample = true
                    reason = .poll
                    lastBoundsCaptureTime[displayID] = now
                    forceCanvasAnchor = (now.timeIntervalSince(lastCanvasSampleTime[displayID] ?? .distantPast) >= 10.0)
                }
            } else if changedTitle {
                lastSampledTitles[displayID] = titles
                let cooldownUntil = titleTriggerCooldownUntil[frontWindowID] ?? .distantPast
                if now >= cooldownUntil {
                    shouldSample = true
                    reason = .titleChange
                    // Refresh canvas anchor atomically in the same single capture on tab/page switch.
                    forceCanvasAnchor = true
                }
            } else if cachedAppearances[displayID] == nil {
                shouldSample = true
                reason = .poll
                forceCanvasAnchor = (canvasAnchors[displayID] == nil)
            }

            if !samplingFrozen && shouldSample && !inFlightDisplays.contains(displayID) {
                launchUnifiedSample(
                    displayID: displayID,
                    entry: entry,
                    layoutKey: layoutKey,
                    orderedIDs: orderedIDs,
                    boundsList: boundsList,
                    titles: titles,
                    ownerLabel: ownerLabel,
                    spans: spans,
                    bottomSpans: bottomSpans,
                    activeOverlayPIDs: snapshot.activeSystemOverlayPIDs,
                    targetCS: targetCS,
                    isWindowSwitch: changedWindow,
                    forceCanvasAnchor: forceCanvasAnchor,
                    reason: reason
                )
            }
        }

        updateLiveReadout(
            summary: primarySummary,
            swatchRGB: primarySwatchRGB,
            colorSpace: primarySwatchCS,
            isTransparent: primaryTransparent
        )
        reschedulePollTimerIfNeeded(now: now)
    }

    private func scheduleNewWindowSettle(
        displayID: CGDirectDisplayID,
        expectedOrderedIDs: [CGWindowID]
    ) {
        if let existing = newWindowSettleWorkItems.removeValue(forKey: displayID) {
            for item in existing { item.cancel() }
        }
        // Cold-launched apps (e.g. Safari Start Page / restored tabs) often show an empty skeleton
        // on their first frame and finish painting background contours 200–750ms later without changing
        // window bounds or title. Run two bounded settle captures only for brand-new uncached windows.
        var items: [DispatchWorkItem] = []
        for delay in [0.25, 0.75] {
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self,
                          !self.isSuspended,
                          self.syncEngine == .scrollBurst,
                          self.fillMode == .ambient,
                          let snap = self.latestSnapshots[displayID]?.snapshot,
                          snap.topWindows.map(\.windowID) == expectedOrderedIDs
                    else {
                        return
                    }
                    self.performTargetedSample(reason: .windowSettle, onlyCursorDisplay: false)
                }
            }
            items.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
        newWindowSettleWorkItems[displayID] = items
    }

    private func launchUnifiedSample(
        displayID: CGDirectDisplayID,
        entry: DisplayOverlay,
        layoutKey: TopLayoutKey,
        orderedIDs: [CGWindowID],
        boundsList: [CGRect],
        titles: [String],
        ownerLabel: String,
        spans: [ClosedRange<CGFloat>],
        bottomSpans: [ClosedRange<CGFloat>],
        activeOverlayPIDs: Set<pid_t>,
        targetCS: CGColorSpace,
        isWindowSwitch: Bool,
        forceCanvasAnchor: Bool,
        reason: SampleTriggerReason
    ) {
        let now = Date()
        inFlightDisplays.insert(displayID)

        let screenCGFrame = entry.geom.cgFrame
        let menuBarHeight = entry.geom.menuBarHeight
        let isPrimary = isButtonScreen(entry.geom.screen)
        let capturedPolarity = polarity(for: displayID)
        let capturedGuard = applyContrastGuard
        let capturedSpread = tuning.horizontalSpread
        let capturedCap = tuning.brightnessCap
        let capturedAnchorStrength = tuning.canvasAnchor
        let existingAnchor = (capturedAnchorStrength > 0.001) ? canvasAnchors[displayID] : nil

        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let canvasStaleInterval: TimeInterval = lowPower ? 30.0 : 20.0
        let canvasAge = now.timeIntervalSince(lastCanvasSampleTime[displayID] ?? .distantPast)
        let includeCanvasAnchor = (capturedAnchorStrength > 0.001)
            && (forceCanvasAnchor || existingAnchor == nil || canvasAge >= canvasStaleInterval)
        let includeWallpaper = wallpaperNeedsSample.contains(displayID)
        let capturedGeneration = layoutGeneration

        let resetCanvasAnchor: Bool
        switch reason {
        case .titleChange, .windowSettle:
            resetCanvasAnchor = true
        default:
            resetCanvasAnchor = isWindowSwitch
        }

        Task {
            let result = await sampler.sampleUnified(
                displayID: displayID,
                screenCGFrame: screenCGFrame,
                menuBarHeight: menuBarHeight,
                windowBoundsListCG: boundsList,
                targetColorSpace: targetCS,
                activeOverlayPIDs: activeOverlayPIDs,
                glyphPolarity: capturedPolarity,
                applyContrastGuard: capturedGuard,
                horizontalSpread: capturedSpread,
                brightnessCap: capturedCap,
                existingCanvasAnchor: existingAnchor,
                canvasAnchorStrength: capturedAnchorStrength,
                includeCanvasAnchor: includeCanvasAnchor,
                includeWallpaper: includeWallpaper,
                isWindowSwitch: resetCanvasAnchor
            )
            await MainActor.run {
                self.inFlightDisplays.remove(displayID)
                let completedAt = Date()
                self.lastSampleTime[displayID] = completedAt

                guard !self.isSuspended,
                      self.syncEngine == .scrollBurst,
                      self.fillMode == .ambient,
                      let currentEntry = self.overlays[displayID],
                      let result
                else {
                    return
                }

                var secondaryPolarityChanged = false
                if let wallSample = result.wallpaperLuminance {
                    secondaryPolarityChanged = self.applyWallpaperSample(
                        wallSample,
                        for: displayID,
                        isPrimary: isPrimary,
                        allowResample: false
                    )
                }

                if let freshAnchor = result.canvasAnchor {
                    self.canvasAnchors[displayID] = freshAnchor
                    self.storeCanvasAnchor(freshAnchor, for: layoutKey)
                    self.lastCanvasSampleTime[displayID] = completedAt
                }

                if secondaryPolarityChanged {
                    self.invalidateColorCaches()
                    self.refreshAllDisplays(forceSample: true)
                    return
                }

                // Reuse cached window snapshot when topology hasn't changed, avoiding a redundant
                // post-capture CGWindowListCopyWindowInfo IPC to WindowServer.
                let resolvedSpans: [ClosedRange<CGFloat>]
                let resolvedBottomSpans: [ClosedRange<CGFloat>]
                if let cached = self.latestSnapshots[displayID],
                   cached.generation == capturedGeneration,
                   completedAt.timeIntervalSince(cached.capturedAt) < 0.35
                {
                    guard !cached.snapshot.missionControlActive,
                          !cached.snapshot.topWindows.isEmpty,
                          TopLayoutKey(snapshot: cached.snapshot) == layoutKey
                    else {
                        return
                    }
                    resolvedSpans = spans
                    resolvedBottomSpans = bottomSpans
                } else {
                    let freshSnap = WindowInspector.snapshot(on: currentEntry.geom)
                    self.latestSnapshots[displayID] = CachedWindowSnapshot(
                        snapshot: freshSnap,
                        capturedAt: completedAt,
                        generation: self.layoutGeneration
                    )
                    guard !freshSnap.missionControlActive,
                          !freshSnap.topWindows.isEmpty,
                          TopLayoutKey(snapshot: freshSnap) == layoutKey
                    else {
                        return
                    }
                    resolvedSpans = freshSnap.topWindows.compactMap { win in
                        let x0 = max(0, win.cgBounds.minX - currentEntry.geom.cgFrame.minX)
                        let x1 = min(currentEntry.geom.cgFrame.width, win.cgBounds.maxX - currentEntry.geom.cgFrame.minX)
                        return (x1 - x0 > 4) ? (x0...x1) : nil
                    }
                    resolvedBottomSpans = freshSnap.bottomWindows.compactMap { win in
                        let x0 = max(0, win.cgBounds.minX - currentEntry.geom.cgFrame.minX)
                        let x1 = min(currentEntry.geom.cgFrame.width, win.cgBounds.maxX - currentEntry.geom.cgFrame.minX)
                        return (x1 - x0 > 4) ? (x0...x1) : nil
                    }
                }

                guard self.polarity(for: displayID) == capturedPolarity,
                      self.applyContrastGuard == capturedGuard,
                      self.tuning.horizontalSpread == capturedSpread,
                      self.tuning.brightnessCap == capturedCap,
                      self.tuning.canvasAnchor == capturedAnchorStrength,
                      let sampled = result.appearance
                else {
                    return
                }

                self.lastSampledLayout[displayID] = orderedIDs
                self.lastSampledBounds[displayID] = boundsList
                self.lastSampledTitles[displayID] = titles

                self.finishOneShotSample(
                    sampled,
                    displayID: displayID,
                    layoutKey: layoutKey,
                    frontWindowID: orderedIDs[0],
                    ownerName: ownerLabel,
                    entry: currentEntry,
                    spans: resolvedSpans,
                    bottomSpans: resolvedBottomSpans,
                    capturedPolarity: capturedPolarity,
                    targetCS: targetCS,
                    isWindowSwitch: isWindowSwitch,
                    reason: reason
                )
            }
        }
    }

    private func finishOneShotSample(
        _ sampled: SampledAppearance,
        displayID: CGDirectDisplayID,
        layoutKey: TopLayoutKey,
        frontWindowID: CGWindowID,
        ownerName: String,
        entry: DisplayOverlay,
        spans: [ClosedRange<CGFloat>],
        bottomSpans: [ClosedRange<CGFloat>],
        capturedPolarity: MenuBarGlyphPolarity,
        targetCS: CGColorSpace,
        isWindowSwitch: Bool,
        reason: SampleTriggerReason
    ) {
        let previous = cachedAppearances[displayID]
        let perceptuallyChanged = previous.map {
            sampled.maxRGBDelta(to: $0) >= BurstBackoff.perceptualDeltaThreshold
        } ?? true

        cachedAppearances[displayID] = sampled
        storeWindowColor(sampled, for: layoutKey)
        displayedAppearance[displayID] = sampled

        let now = Date()
        let isThemeTransition = (now < themeTransitionUntil)

        // Update bounded adaptive state per trigger reason (zero runaway bursts).
        switch reason {
        case .titleChange:
            // New tab/document may have scrollable dynamic banners even if initial top edge matches.
            layoutStaticScrollStreak[frontWindowID] = 0
            lastStaticScrollProbeTime.removeValue(forKey: frontWindowID)
            if perceptuallyChanged {
                titleUnchangedStreak[frontWindowID] = 0
                titleTriggerCooldownUntil[frontWindowID] = now.addingTimeInterval(0.4)
            } else {
                let streak = min(4, (titleUnchangedStreak[frontWindowID] ?? 0) + 1)
                titleUnchangedStreak[frontWindowID] = streak
                let backoff: TimeInterval = (streak == 1) ? 2.0 : (streak == 2 ? 5.0 : 12.0)
                titleTriggerCooldownUntil[frontWindowID] = now.addingTimeInterval(backoff)
            }

        case .clickProbe:
            if perceptuallyChanged {
                layoutStaticScrollStreak[frontWindowID] = 0
                lastStaticClickProbeTime.removeValue(forKey: frontWindowID)
                pendingClickSettleWorkItem?.cancel()
                let settle = DispatchWorkItem { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.pendingClickSettleWorkItem = nil
                        self.performTargetedSample(reason: .clickSettle, onlyCursorDisplay: true)
                    }
                }
                pendingClickSettleWorkItem = settle
                DispatchQueue.main.asyncAfter(deadline: .now() + BurstBackoff.clickSettleDelay, execute: settle)
            } else {
                lastStaticClickProbeTime[frontWindowID] = now
            }

        case .scrollMid:
            if perceptuallyChanged {
                scrollGestureSawChange = true
                scrollUnchangedInGesture = 0
                layoutStaticScrollStreak[frontWindowID] = 0
            } else {
                // Smoothly step down mid-scroll cadence (0.16s -> 0.55s -> 1.20s) without going blind.
                scrollUnchangedInGesture = min(6, scrollUnchangedInGesture + 1)
            }

        case .scrollSettle(let sawChangeInGesture):
            if perceptuallyChanged || sawChangeInGesture {
                layoutStaticScrollStreak[frontWindowID] = 0
                lastStaticScrollProbeTime.removeValue(forKey: frontWindowID)
            } else {
                layoutStaticScrollStreak[frontWindowID] = min(4, (layoutStaticScrollStreak[frontWindowID] ?? 0) + 1)
                lastStaticScrollProbeTime[frontWindowID] = now
            }

        case .poll, .workspace, .clickSettle, .windowSettle:
            break
        }

        let currentOverlap = fillCornerSeam ? cornerOverlapPt : 0
        lastRenderContext[displayID] = DisplayRenderContext(
            appearance: sampled,
            ownerName: ownerName,
            glyphPolarity: capturedPolarity,
            overlap: currentOverlap,
            spans: spans,
            bottomSpans: bottomSpans,
            targetCS: targetCS
        )

        let emaGlideScale = 0.72 + (1.0 - tuning.emaFactor) * 0.65
        let smoothDuration = max(0.14, tuning.transitionDuration * emaGlideScale)
        // Keep crossfade duration longer than the active ~65ms motion cadence so consecutive frames
        // continuously bend the 60fps OKLab spring velocity (fluid liquid glide, zero slideshow).
        let crossfade: CFTimeInterval
        if now < knobPreviewUntil {
            crossfade = 0.04
        } else if isThemeTransition {
            crossfade = max(0.26, smoothDuration * 0.95)
        } else if isWindowSwitch {
            crossfade = min(0.24, max(0.18, smoothDuration * 0.62))
        } else {
            switch reason {
            case .scrollMid:
                crossfade = min(0.30, max(0.22, smoothDuration * 0.76))
            case .scrollSettle:
                crossfade = min(0.28, max(0.20, smoothDuration * 0.72))
            case .clickProbe, .clickSettle, .titleChange, .windowSettle:
                crossfade = min(0.26, max(0.20, smoothDuration * 0.68))
            default:
                crossfade = min(0.30, max(0.20, smoothDuration * 0.75))
            }
        }
        var updatedSummary = activeSummary
        var swatchRGB = sampled.primaryRGB
        var isTransparent = false
        applySampledAppearance(
            sampled,
            ownerName: ownerName,
            glyphPolarity: capturedPolarity,
            entry: entry,
            overlap: currentOverlap,
            spans: spans,
            bottomSpans: bottomSpans,
            targetCS: targetCS,
            colorCrossfadeDuration: crossfade,
            summary: &updatedSummary,
            swatchRGB: &swatchRGB,
            isTransparentSwatch: &isTransparent
        )
        if isButtonScreen(entry.geom.screen) || overlays.count == 1 {
            updateLiveReadout(
                summary: updatedSummary,
                swatchRGB: swatchRGB,
                colorSpace: targetCS,
                isTransparent: isTransparent
            )
        }
    }

    #if DEBUG
    private func recordDiagnosticState(
        ownerName: String,
        sampled: SampledAppearance,
        polarity: MenuBarGlyphPolarity,
        appliedHex: String,
        appliedOpacity: CGFloat,
        wallpaperLuminance: Double?,
        seamRawOpacity: CGFloat
    ) {
        let bgStr = wallpaperLuminance.map { String(format: "%.3f", $0) } ?? "nil"
        let diagLine = "\(ownerName) | polarity=\(polarity.label) | applied=\(appliedHex) | raw=\(sampled.primaryHex) | luma=\(String(format: "%.3f", sampled.averageLuminance)) | bg=\(bgStr) | op=\(String(format: "%.2f->%.3f", tuning.topOpacity, appliedOpacity)) | seamRaw=\(String(format: "%.2f", seamRawOpacity)) | \(sampled.debugSummary)\n"
        if diagLine != lastLoggedState {
            lastLoggedState = diagLine
            try? diagLine.write(toFile: "/tmp/melisma_state.txt", atomically: true, encoding: .utf8)
        }
    }
    #endif

    private func applySampledAppearance(
        _ sampled: SampledAppearance,
        ownerName: String,
        glyphPolarity: MenuBarGlyphPolarity,
        entry: DisplayOverlay,
        overlap: CGFloat,
        spans: [ClosedRange<CGFloat>],
        bottomSpans: [ClosedRange<CGFloat>],
        targetCS: CGColorSpace,
        colorCrossfadeDuration: CFTimeInterval = 0.36,
        summary: inout String,
        swatchRGB: inout SIMD3<Float>,
        isTransparentSwatch: inout Bool
    ) {
        let geom = entry.geom
        let oledBlack = Self.cachedOledBlack
        let baseOpacity = CGFloat(tuning.topOpacity)
        let bgLuma = displayWallpaperLuminance[geom.displayID]
        let barLuminance = SampledAppearance.meanLuminance(of: sampled.barRGB, fallback: sampled.averageLuminance)
        let cornerLuminance = SampledAppearance.meanLuminance(of: sampled.cornerRGB, fallback: sampled.averageLuminance)
        let solidS = CGFloat(max(0.0, min(1.0, sampled.solidStrength)))
        let dynamicBarOpacity = CGFloat(TuningParameters.effectiveTopOpacity(
            baseOpacity: tuning.topOpacity,
            appliedLuminance: min(barLuminance, cornerLuminance),
            wallpaperLuminance: bgLuma
        ))
        let dynamicRawOpacity = CGFloat(TuningParameters.effectiveTopOpacity(
            baseOpacity: tuning.topOpacity,
            appliedLuminance: cornerLuminance,
            wallpaperLuminance: bgLuma
        ))
        let barOpacity = dynamicBarOpacity + (1.0 - dynamicBarOpacity) * solidS
        let rawOpacity = dynamicRawOpacity + (1.0 - dynamicRawOpacity) * solidS
        // Corner and bar stops already converge smoothly to solidBarVec as solidStrength -> 1.0,
        // so keep full legibility veil strength (1.0) across intermediate 0 < solidS < 1 states.
        let scrimVeilOpacity: CGFloat = 1.0
        let isContrastConflict = (glyphPolarity == .lightText)
            ? (sampled.averageLuminance > lightLuminanceThreshold)
            : (sampled.averageLuminance < 0.45)
        let showBottomDarkOnly = fillBottomSeam && !bottomSpans.isEmpty && sampled.averageLuminance <= lightLuminanceThreshold

        let appliedHex: String
        let appliedOpacity: CGFloat
        var appliedSeamRawOpacity: CGFloat = scrimVeilOpacity

        switch contrastPolicy {
        case .adaptiveContrast:
            entry.topView?.updateTop(
                menuBarHeight: geom.menuBarHeight,
                cornerOverlap: overlap,
                seamSpans: spans,
                barRGB: sampled.barRGB,
                cornerRGB: sampled.cornerRGB,
                barSignature: sampled.barSignature,
                cornerSignature: sampled.cornerSignature,
                colorSpace: targetCS,
                topOpacity: barOpacity,
                seamRawOpacity: scrimVeilOpacity,
                visible: true,
                colorCrossfadeDuration: colorCrossfadeDuration
            )
            entry.bottomView.updateBottom(
                seamSpans: showBottomDarkOnly ? bottomSpans : [],
                color: oledBlack,
                visible: showBottomDarkOnly
            )
            appliedHex = sampled.appliedHex
            appliedOpacity = barOpacity
            swatchRGB = sampled.primaryRGB
            isTransparentSwatch = false
            summary = "\(ownerName) · \(appliedHex) · \(glyphPolarity.label)"

        case .exactRaw:
            entry.topView?.updateTop(
                menuBarHeight: geom.menuBarHeight,
                cornerOverlap: overlap,
                seamSpans: spans,
                barRGB: sampled.cornerRGB,
                cornerRGB: sampled.cornerRGB,
                barSignature: sampled.cornerSignature,
                cornerSignature: sampled.cornerSignature,
                colorSpace: targetCS,
                topOpacity: rawOpacity,
                seamRawOpacity: 0.0,
                visible: true,
                colorCrossfadeDuration: colorCrossfadeDuration
            )
            entry.bottomView.updateBottom(
                seamSpans: showBottomDarkOnly ? bottomSpans : [],
                color: oledBlack,
                visible: showBottomDarkOnly
            )
            appliedHex = sampled.primaryHex
            appliedOpacity = rawOpacity
            appliedSeamRawOpacity = 0.0
            let midIdx = min(max(0, sampled.cornerRGB.count - 1), ColorSampler.profileStopCount / 2)
            swatchRGB = sampled.cornerRGB.isEmpty ? sampled.primaryRGB : sampled.cornerRGB[midIdx]
            isTransparentSwatch = false
            summary = "\(ownerName) · \(appliedHex) · \(glyphPolarity.label)"

        case .transparent:
            if isContrastConflict {
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: 0,
                    seamSpans: [],
                    barRGB: [],
                    cornerRGB: [],
                    barSignature: [],
                    cornerSignature: [],
                    topOpacity: baseOpacity,
                    seamRawOpacity: 0.0,
                    visible: false,
                    fadeDuration: 0.10
                )
                entry.bottomView.updateBottom(
                    seamSpans: [],
                    color: oledBlack,
                    visible: false,
                    fadeDuration: 0.10
                )
                let transparentLabel = L("contrastPolicy.transparent")
                appliedHex = transparentLabel
                appliedOpacity = 0.0
                appliedSeamRawOpacity = 0.0
                swatchRGB = .zero
                isTransparentSwatch = true
                summary = "\(ownerName) · \(transparentLabel) · \(glyphPolarity.label)"
            } else {
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: sampled.barRGB,
                    cornerRGB: sampled.cornerRGB,
                    barSignature: sampled.barSignature,
                    cornerSignature: sampled.cornerSignature,
                    colorSpace: targetCS,
                    topOpacity: barOpacity,
                    seamRawOpacity: scrimVeilOpacity,
                    visible: true,
                    colorCrossfadeDuration: colorCrossfadeDuration
                )
                entry.bottomView.updateBottom(
                    seamSpans: showBottomDarkOnly ? bottomSpans : [],
                    color: oledBlack,
                    visible: showBottomDarkOnly
                )
                appliedHex = sampled.appliedHex
                appliedOpacity = barOpacity
                swatchRGB = sampled.primaryRGB
                isTransparentSwatch = false
                summary = "\(ownerName) · \(appliedHex) · \(glyphPolarity.label)"
            }

        case .darkTint:
            if isContrastConflict {
                let tintAppearance = Self.darkTintAppearance
                let tintOpacity = CGFloat(TuningParameters.effectiveTopOpacity(
                    baseOpacity: tuning.topOpacity,
                    appliedLuminance: 0.08,
                    wallpaperLuminance: bgLuma
                ))
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: tintAppearance.barRGB,
                    cornerRGB: tintAppearance.cornerRGB,
                    barSignature: tintAppearance.barSignature,
                    cornerSignature: tintAppearance.cornerSignature,
                    colorSpace: targetCS,
                    topOpacity: tintOpacity,
                    seamRawOpacity: 0.0,
                    visible: true,
                    colorCrossfadeDuration: colorCrossfadeDuration
                )
                let showBottom = fillBottomSeam && !bottomSpans.isEmpty
                entry.bottomView.updateBottom(
                    seamSpans: showBottom ? bottomSpans : [],
                    color: oledBlack,
                    visible: showBottom
                )
                appliedHex = "#141416"
                appliedOpacity = tintOpacity
                appliedSeamRawOpacity = 0.0
                swatchRGB = tintAppearance.primaryRGB
                isTransparentSwatch = false
                summary = "\(ownerName) · #141416 · \(glyphPolarity.label)"
            } else {
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: sampled.barRGB,
                    cornerRGB: sampled.cornerRGB,
                    barSignature: sampled.barSignature,
                    cornerSignature: sampled.cornerSignature,
                    colorSpace: targetCS,
                    topOpacity: barOpacity,
                    seamRawOpacity: scrimVeilOpacity,
                    visible: true,
                    colorCrossfadeDuration: colorCrossfadeDuration
                )
                entry.bottomView.updateBottom(
                    seamSpans: showBottomDarkOnly ? bottomSpans : [],
                    color: oledBlack,
                    visible: showBottomDarkOnly
                )
                appliedHex = sampled.appliedHex
                appliedOpacity = barOpacity
                swatchRGB = sampled.primaryRGB
                isTransparentSwatch = false
                summary = "\(ownerName) · \(appliedHex) · \(glyphPolarity.label)"
            }

        case .pureBlack:
            if isContrastConflict {
                let blackAppearance = Self.pureBlackAppearance
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: blackAppearance.barRGB,
                    cornerRGB: blackAppearance.cornerRGB,
                    barSignature: blackAppearance.barSignature,
                    cornerSignature: blackAppearance.cornerSignature,
                    colorSpace: targetCS,
                    topOpacity: 1.0,
                    seamRawOpacity: 0.0,
                    visible: true,
                    colorCrossfadeDuration: colorCrossfadeDuration
                )
                let showBottom = fillBottomSeam && !bottomSpans.isEmpty
                entry.bottomView.updateBottom(
                    seamSpans: showBottom ? bottomSpans : [],
                    color: oledBlack,
                    visible: showBottom
                )
                appliedHex = "#000000"
                appliedOpacity = 1.0
                appliedSeamRawOpacity = 0.0
                swatchRGB = blackAppearance.primaryRGB
                isTransparentSwatch = false
                summary = "\(ownerName) · #000000 · \(glyphPolarity.label)"
            } else {
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: sampled.barRGB,
                    cornerRGB: sampled.cornerRGB,
                    barSignature: sampled.barSignature,
                    cornerSignature: sampled.cornerSignature,
                    colorSpace: targetCS,
                    topOpacity: barOpacity,
                    seamRawOpacity: scrimVeilOpacity,
                    visible: true,
                    colorCrossfadeDuration: colorCrossfadeDuration
                )
                entry.bottomView.updateBottom(
                    seamSpans: showBottomDarkOnly ? bottomSpans : [],
                    color: oledBlack,
                    visible: showBottomDarkOnly
                )
                appliedHex = sampled.appliedHex
                appliedOpacity = barOpacity
                swatchRGB = sampled.primaryRGB
                isTransparentSwatch = false
                summary = "\(ownerName) · \(appliedHex) · \(glyphPolarity.label)"
            }
        }

        #if DEBUG
        recordDiagnosticState(
            ownerName: ownerName,
            sampled: sampled,
            polarity: glyphPolarity,
            appliedHex: appliedHex,
            appliedOpacity: appliedOpacity,
            wallpaperLuminance: bgLuma,
            seamRawOpacity: appliedSeamRawOpacity
        )
        #endif
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppController()
    app.delegate = delegate
    app.run()
}
