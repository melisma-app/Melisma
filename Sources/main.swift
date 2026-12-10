import AppKit
import CoreGraphics
import ServiceManagement
import SwiftUI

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
        let sortedWindowIDs: [CGWindowID]

        init(windows: [TopWindowCandidate]) {
            self.sortedWindowIDs = windows.map(\.windowID).sorted()
        }

        init(windowIDs: [CGWindowID]) {
            self.sortedWindowIDs = windowIDs.sorted()
        }
    }

    private struct BurstTarget {
        let layoutKey: TopLayoutKey
        let orderedWindowIDs: [CGWindowID]
        let ownerName: String
        let boundsList: [CGRect]
        let activeOverlayPIDs: Set<pid_t>
        let spans: [ClosedRange<CGFloat>]
        let bottomSpans: [ClosedRange<CGFloat>]
        let isFrozen: Bool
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
    private var burstTimer: Timer?
    private var globalEventMonitor: Any?
    private var appearanceObservation: NSKeyValueObservation?
    private var burstUntil: Date = .distantPast
    private var lastBurstRefreshTime: Date = .distantPast
    private var burstTargets: [CGDirectDisplayID: BurstTarget] = [:]
    private var lastBurstBarSig: [CGDirectDisplayID: [UInt32]] = [:]
    private var lastBurstCornerSig: [CGDirectDisplayID: [UInt32]] = [:]
    private var unchangedBurstCount: [CGDirectDisplayID: Int] = [:]
    private var lastBurstCaptureAttempt: [CGDirectDisplayID: Date] = [:]
    private var knobPreviewUntil: Date = .distantPast
    private var themeTransitionUntil: Date = .distantPast
    private var lastKnobResampleTime: Date = .distantPast
    private var pendingResampleWorkItem: DispatchWorkItem?
    private var pendingThemePolarityWorkItem: DispatchWorkItem?
    private var lastSampledLayout: [CGDirectDisplayID: [CGWindowID]] = [:]
    private var lastSampledBounds: [CGDirectDisplayID: [CGRect]] = [:]
    private var lastSampleTime: [CGDirectDisplayID: Date] = [:]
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
    private var sampledWallpaperDisplays: Set<CGDirectDisplayID> = []
    private var inFlightPolarityDisplays: Set<CGDirectDisplayID> = []
    private var lastWallpaperSampleTime: Date = .distantPast
    private var lastHasPermission: Bool = false
    private var isScreenSleeping: Bool = false
    private var isScreenLocked: Bool = false
    private var isSessionInactive: Bool = false
    #if DEBUG
    private var lastLoggedState: String = ""
    #endif
    private var activeSummary: String = L("status.idle")
    private var activeSwatchColor: CGColor = CGColor(gray: 0.08, alpha: 1.0)
    private var activeSwatchColorKey: UInt32 = ColorSampler.quantizedColorKey(CGColor(gray: 0.08, alpha: 1.0))
    private var activeSwatchIsTransparent: Bool = false
    private var publishedSwatchColorKey: UInt32 = ColorSampler.quantizedColorKey(CGColor(gray: 0.08, alpha: 1.0))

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
        let isActive = now < fastPollUntil || now < burstUntil || now < knobPreviewUntil || now < themeTransitionUntil
        if isActive {
            return 0.10
        }
        return ProcessInfo.processInfo.isLowPowerModeEnabled ? 0.80 : 0.50
    }

    private func extendFastPoll(for duration: TimeInterval = 2.5, reschedule: Bool = true) {
        let now = Date()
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
        if pollTimer != nil && abs(currentPollInterval - target) < 0.005 {
            return
        }
        pollTimer?.invalidate()
        currentPollInterval = target
        let timer = Timer.scheduledTimer(withTimeInterval: target, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAllDisplays(forceSample: false)
            }
        }
        timer.tolerance = (target <= 0.12) ? 0.015 : min(0.15, target * 0.2)
        pollTimer = timer
    }

    private func suspendProcessing() {
        stopPollTimer()
        stopBurstTimer()
        burstTargets.removeAll()
        burstUntil = .distantPast
        fastPollUntil = .distantPast
        pendingResampleWorkItem?.cancel()
        pendingResampleWorkItem = nil
        pendingThemePolarityWorkItem?.cancel()
        pendingThemePolarityWorkItem = nil
        stopAllLiveStreams()
    }

    private func resumeProcessingIfActive() {
        guard !isSuspended else { return }
        extendFastPoll(for: 2.5, reschedule: false)
        startPollTimerIfNeeded()
        unchangedBurstCount.removeAll()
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
            let eventType = event.type
            Task { @MainActor in
                guard let self else { return }
                self.extendFastPoll(for: 2.5)
                if eventType == .scrollWheel || eventType == .leftMouseUp {
                    self.handleScrollOrClickBurst()
                }
            }
        }
    }

    private func stopBurstTimer() {
        burstTimer?.invalidate()
        burstTimer = nil
    }

    private func startTransitionBurst(duration: TimeInterval, triggerImmediate: Bool) {
        guard !isSuspended, syncEngine == .scrollBurst, fillMode == .ambient, lastHasPermission else { return }
        let now = Date()
        let nextUntil = now.addingTimeInterval(duration)
        if nextUntil > burstUntil {
            burstUntil = nextUntil
        }

        if triggerImmediate {
            unchangedBurstCount.removeAll()
            lastBurstCaptureAttempt.removeAll()
        }

        if burstTimer == nil {
            unchangedBurstCount.removeAll()
            let timer = Timer(timeInterval: 0.033, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.handleBurstTimerTick()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            burstTimer = timer
        }

        if triggerImmediate && now.timeIntervalSince(lastBurstRefreshTime) >= 0.030 {
            lastBurstRefreshTime = now
            triggerBurstSampleTick()
        }
    }

    private func handleScrollOrClickBurst() {
        guard !isSuspended, syncEngine == .scrollBurst, fillMode == .ambient, lastHasPermission else { return }
        let mouseLoc = NSEvent.mouseLocation
        let cursorInAnyMenuBar = overlays.values.contains { entry in
            guard entry.geom.menuBarHeight > 0 else { return false }
            let frame = entry.geom.screen.frame
            return mouseLoc.y >= frame.maxY - entry.geom.menuBarHeight - 4 &&
                mouseLoc.x >= frame.minX &&
                mouseLoc.x <= frame.maxX
        }
        guard !cursorInAnyMenuBar else { return }
        startTransitionBurst(duration: 0.95, triggerImmediate: true)
    }

    private func handleBurstTimerTick() {
        let now = Date()
        guard !isSuspended, now < burstUntil, syncEngine == .scrollBurst, fillMode == .ambient, lastHasPermission else {
            stopBurstTimer()
            if !isSuspended, syncEngine == .scrollBurst, fillMode == .ambient, lastHasPermission {
                settlePendingBurstAppearances()
            }
            return
        }
        if now.timeIntervalSince(lastBurstRefreshTime) >= 0.028 {
            lastBurstRefreshTime = now
            triggerBurstSampleTick()
        }
    }

    /// Snaps any EMA-blended display to its latest sampled target when a burst ends so it never
    /// lingers mid-transition until the next 1.2s idle poll.
    private func settlePendingBurstAppearances() {
        for (displayID, entry) in overlays {
            guard entry.topView != nil,
                  let target = cachedAppearances[displayID],
                  let displayed = displayedAppearance[displayID],
                  (displayed.barSignature != target.barSignature || displayed.cornerSignature != target.cornerSignature),
                  let ctx = lastRenderContext[displayID]
            else {
                continue
            }
            displayedAppearance[displayID] = target
            lastRenderContext[displayID] = DisplayRenderContext(
                appearance: target,
                ownerName: ctx.ownerName,
                glyphPolarity: ctx.glyphPolarity,
                overlap: ctx.overlap,
                spans: ctx.spans,
                bottomSpans: ctx.bottomSpans,
                targetCS: ctx.targetCS
            )
            var summary = activeSummary
            var swatch: CGColor?
            var isTransparent = false
            applySampledAppearance(
                target,
                ownerName: ctx.ownerName,
                glyphPolarity: ctx.glyphPolarity,
                entry: entry,
                overlap: ctx.overlap,
                spans: ctx.spans,
                bottomSpans: ctx.bottomSpans,
                targetCS: ctx.targetCS,
                colorCrossfadeDuration: max(0.18, tuning.transitionDuration * 0.75),
                summary: &summary,
                swatchColor: &swatch,
                isTransparentSwatch: &isTransparent
            )
        }
    }

    private func triggerBurstSampleTick() {
        guard !isSuspended, syncEngine == .scrollBurst, fillMode == .ambient, lastHasPermission else { return }
        let now = Date()
        let lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        let mouseLoc = NSEvent.mouseLocation

        for (displayID, entry) in overlays {
            guard entry.topView != nil, entry.geom.menuBarHeight > 0, let target = burstTargets[displayID] else { continue }
            let geom = entry.geom
            let cursorInMenuBar =
                mouseLoc.y >= geom.screen.frame.maxY - geom.menuBarHeight - 4 &&
                mouseLoc.x >= geom.screen.frame.minX &&
                mouseLoc.x <= geom.screen.frame.maxX
            let isFrozen = target.isFrozen || cursorInMenuBar
            guard !isFrozen, !inFlightDisplays.contains(displayID) else { continue }

            let requiredInterval = BurstBackoff.requiredInterval(
                unchangedCount: unchangedBurstCount[displayID] ?? 0,
                lowPowerMode: lowPowerMode
            )
            guard now.timeIntervalSince(lastBurstCaptureAttempt[displayID] ?? .distantPast) >= requiredInterval else { continue }

            lastBurstCaptureAttempt[displayID] = now
            inFlightDisplays.insert(displayID)
            let targetCS = geom.screen.colorSpace?.cgColorSpace
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpaceCreateDeviceRGB()
            let layoutKey = target.layoutKey
            let orderedIDs = target.orderedWindowIDs
            let boundsList = target.boundsList
            let screenCGFrame = geom.cgFrame
            let backingScale = geom.screen.backingScaleFactor
            let activeOverlayPIDs = target.activeOverlayPIDs
            let capturedPolarity = polarity(for: displayID)
            let capturedGuard = applyContrastGuard
            let capturedSpread = tuning.horizontalSpread
            let capturedCap = tuning.brightnessCap
            let capturedAnchorStrength = tuning.canvasAnchor
            let capturedAnchor = (capturedAnchorStrength > 0.001) ? canvasAnchors[displayID] : nil

            scheduleCanvasAnchorRefreshIfNeeded(
                displayID: displayID,
                layoutKey: layoutKey,
                boundsList: boundsList,
                screenCGFrame: screenCGFrame,
                targetCS: targetCS,
                activeOverlayPIDs: activeOverlayPIDs,
                force: false,
                isWindowSwitch: false
            )

            Task {
                let sampled = await sampler.sampleCompositedTopAppearance(
                    displayID: displayID,
                    screenCGFrame: screenCGFrame,
                    windowBoundsListCG: boundsList,
                    targetColorSpace: targetCS,
                    backingScale: backingScale,
                    activeOverlayPIDs: activeOverlayPIDs,
                    glyphPolarity: capturedPolarity,
                    applyContrastGuard: capturedGuard,
                    horizontalSpread: capturedSpread,
                    brightnessCap: capturedCap,
                    canvasAnchor: capturedAnchor,
                    canvasAnchorStrength: capturedAnchorStrength
                )
                await MainActor.run {
                    self.inFlightDisplays.remove(displayID)
                    self.lastSampleTime[displayID] = Date()

                    guard !self.isSuspended,
                          self.syncEngine == .scrollBurst,
                          self.fillMode == .ambient,
                          let currentEntry = self.overlays[displayID],
                          let currentTarget = self.burstTargets[displayID],
                          currentTarget.layoutKey == layoutKey,
                          self.polarity(for: displayID) == capturedPolarity,
                          self.applyContrastGuard == capturedGuard,
                          self.tuning.horizontalSpread == capturedSpread,
                          self.tuning.brightnessCap == capturedCap,
                          self.tuning.canvasAnchor == capturedAnchorStrength,
                          let sampled
                    else {
                        return
                    }

                    let isWindowSwitch = (self.lastSampledLayout[displayID] != orderedIDs)
                    self.lastSampledLayout[displayID] = orderedIDs
                    self.lastSampledBounds[displayID] = boundsList
                    self.finishOneShotSample(
                        sampled,
                        displayID: displayID,
                        layoutKey: layoutKey,
                        ownerName: currentTarget.ownerName,
                        entry: currentEntry,
                        spans: currentTarget.spans,
                        bottomSpans: currentTarget.bottomSpans,
                        capturedPolarity: capturedPolarity,
                        targetCS: targetCS,
                        isWindowSwitch: isWindowSwitch
                    )
                }
            }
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
            popoverModel.liveSwatchColor = activeSwatchColor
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
        stopBurstTimer()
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
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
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
            stopBurstTimer()
            burstTargets.removeAll()
            burstUntil = .distantPast
        }
        displayedAppearance.removeAll()
        lastRenderContext.removeAll()
        saveSettings()
        syncPopoverModelState()
        syncLiveStreams()
        if mode == .paused {
            stopPollTimer()
        } else {
            extendFastPoll(for: 2.5, reschedule: false)
            startPollTimerIfNeeded()
        }
        refreshAllDisplays(forceSample: forceSample)
    }

    private func setSyncEngine(_ engine: SyncEngine) {
        guard syncEngine != engine else { return }
        syncEngine = engine
        if engine != .scrollBurst {
            stopBurstTimer()
            burstTargets.removeAll()
            burstUntil = .distantPast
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
            var swatch: CGColor?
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
                swatchColor: &swatch,
                isTransparentSwatch: &isTransparent
            )
        }
    }

    private func scheduleThrottledKnobResample() {
        pendingResampleWorkItem?.cancel()
        pendingResampleWorkItem = nil
        unchangedBurstCount.removeAll()

        let now = Date()
        let elapsed = now.timeIntervalSince(lastKnobResampleTime)
        if elapsed >= 0.06 {
            lastKnobResampleTime = now
            refreshAllDisplays(forceSample: true)
            return
        }

        let delay = max(0.01, 0.06 - elapsed)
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
        pendingResampleWorkItem?.cancel()
        pendingResampleWorkItem = nil
        let defaults = SettingsStore.Snapshot()
        fillMode = defaults.fillMode
        lastActiveFillMode = defaults.fillMode
        syncEngine = defaults.syncEngine
        stopBurstTimer()
        burstTargets.removeAll()
        burstUntil = .distantPast
        contrastPolicy = defaults.contrastPolicy
        fillCornerSeam = defaults.fillCornerSeam
        fillBottomSeam = defaults.fillBottomSeam
        tuning = defaults.tuning
        knobPreviewUntil = Date().addingTimeInterval(0.35)
        saveSettings()
        invalidateColorCaches()
        syncPopoverModelState()
        syncLiveStreams()
        extendFastPoll(for: 2.5, reschedule: false)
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
        lastBurstBarSig.removeAll()
        lastBurstCornerSig.removeAll()
        unchangedBurstCount.removeAll()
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

    private func refreshDisplayPolarities(forceSecondary: Bool) {
        if forceSecondary {
            sampledWallpaperDisplays.removeAll()
        }
        let btnPolarity = buttonGlyphPolarity()
        var primaryChanged = false

        for (displayID, entry) in overlays {
            guard entry.geom.menuBarHeight > 0 else { continue }
            let isPrimary = isButtonScreen(entry.geom.screen)
            if isPrimary {
                if displayPolarities[displayID] != btnPolarity {
                    displayPolarities[displayID] = btnPolarity
                    primaryChanged = true
                }
            } else if displayPolarities[displayID] == nil {
                displayPolarities[displayID] = .lightText
            }

            guard lastHasPermission,
                  !sampledWallpaperDisplays.contains(displayID),
                  !inFlightPolarityDisplays.contains(displayID)
            else {
                continue
            }

            inFlightPolarityDisplays.insert(displayID)
            lastWallpaperSampleTime = Date()
            let geom = entry.geom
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
                    self.inFlightPolarityDisplays.remove(displayID)
                    guard let sample else { return }
                    self.sampledWallpaperDisplays.insert(displayID)
                    let nextBgLuma = Double(sample.p85)
                    let prevBgLuma = self.displayWallpaperLuminance[displayID]
                    let bgLumaChanged = prevBgLuma.map { abs($0 - nextBgLuma) > 0.005 } ?? true
                    self.displayWallpaperLuminance[displayID] = nextBgLuma

                    if !isPrimary {
                        let resolved: MenuBarGlyphPolarity = (sample.mean > 0.58) ? .darkText : .lightText
                        if self.displayPolarities[displayID] != resolved {
                            self.displayPolarities[displayID] = resolved
                            self.invalidateColorCaches()
                            self.refreshAllDisplays(forceSample: true)
                            return
                        }
                    }

                    if bgLumaChanged && self.fillMode == .ambient {
                        self.reapplyDisplayedTopOpacity()
                    }
                }
            }
        }

        if primaryChanged {
            invalidateColorCaches()
            refreshAllDisplays(forceSample: true)
        }
    }

    private func registerNotifications() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(self, selector: #selector(handleWorkspaceChange), name: NSWorkspace.didActivateApplicationNotification, object: nil)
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

    @objc private func handleWorkspaceChange() {
        guard !isSuspended else { return }
        extendFastPoll(for: 2.5)
        unchangedBurstCount.removeAll()
        if Date().timeIntervalSince(lastWallpaperSampleTime) >= 8.0 {
            refreshDisplayPolarities(forceSecondary: true)
        }
        refreshAllDisplays(forceSample: true)
    }

    @objc private func handleWake() {
        isScreenSleeping = false
        resumeProcessingIfActive()
    }

    @objc private func handleSpaceChange() {
        guard !isSuspended else { return }
        extendFastPoll(for: 2.5)
        invalidateColorCaches()
        canvasAnchors.removeAll()
        lastCanvasSampleTime.removeAll()
        lastSampledLayout.removeAll()
        unchangedBurstCount.removeAll()
        refreshDisplayPolarities(forceSecondary: true)
        refreshAllDisplays(forceSample: true)
    }

    @objc private func handleThemeChange() {
        themeTransitionUntil = Date().addingTimeInterval(1.6)
        extendFastPoll(for: 2.5)
        // Drop stale per-window/cached colors while keeping `displayedAppearance` as the smooth
        // crossfade starting point so the menu bar transitions seamlessly rather than flashing.
        cachedAppearances.removeAll()
        windowColorCache.removeAll()
        windowColorCacheOrder.removeAll()
        canvasAnchors.removeAll()
        canvasAnchorCache.removeAll()
        canvasAnchorCacheOrder.removeAll()
        lastCanvasSampleTime.removeAll()
        lastBurstBarSig.removeAll()
        lastBurstCornerSig.removeAll()
        unchangedBurstCount.removeAll()

        refreshDisplayPolarities(forceSecondary: true)
        pendingThemePolarityWorkItem?.cancel()
        let followup = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.refreshDisplayPolarities(forceSecondary: true)
            }
        }
        pendingThemePolarityWorkItem = followup
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: followup)

        startTransitionBurst(duration: 1.6, triggerImmediate: false)
        refreshAllDisplays(forceSample: true)
    }

    @objc private func handleScreenChange() {
        stopBurstTimer()
        burstTargets.removeAll()
        stopAllLiveStreams()
        extendFastPoll(for: 2.5)
        Task {
            await sampler.invalidateFilters()
        }
        displayPolarities.removeAll()
        displayWallpaperLuminance.removeAll()
        sampledWallpaperDisplays.removeAll()
        displayedAppearance.removeAll()
        canvasAnchors.removeAll()
        lastCanvasSampleTime.removeAll()
        inFlightCanvasDisplays.removeAll()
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

    private func updateLiveReadout(
        summary: String,
        swatchColor: CGColor,
        isTransparent: Bool = false
    ) {
        let colorKey = ColorSampler.quantizedColorKey(swatchColor)
        activeSummary = summary
        activeSwatchColor = swatchColor
        activeSwatchColorKey = colorKey
        activeSwatchIsTransparent = isTransparent

        guard controlPopover?.isShown == true else { return }
        if popoverModel.liveSubtitle != summary {
            popoverModel.liveSubtitle = summary
        }
        if publishedSwatchColorKey != colorKey {
            publishedSwatchColorKey = colorKey
            popoverModel.liveSwatchColor = swatchColor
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

        let freshSnap = WindowInspector.snapshot(on: entry.geom)
        guard !freshSnap.missionControlActive,
              !freshSnap.overlayBlocksCapture,
              !freshSnap.topWindows.isEmpty
        else {
            return
        }

        let topWindows = freshSnap.topWindows
        let orderedIDs = topWindows.map(\.windowID)
        let layoutKey = TopLayoutKey(windowIDs: orderedIDs)
        let ownerLabel = combinedOwnerName(for: topWindows)
        let isWindowSwitch = lastSampledLayout[displayID] != orderedIDs
        lastSampledLayout[displayID] = orderedIDs
        lastSampledBounds[displayID] = topWindows.map(\.cgBounds)
        let now = Date()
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
        var swatch: CGColor?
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
            swatchColor: &swatch,
            isTransparentSwatch: &isTransparent
        )
        if isButtonScreen(entry.geom.screen) || overlays.count == 1 {
            updateLiveReadout(
                summary: updatedSummary,
                swatchColor: swatch ?? sampled.primaryColor,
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

    private func scheduleCanvasAnchorRefreshIfNeeded(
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
              fillMode == .ambient,
              lastHasPermission,
              tuning.canvasAnchor > 0.001,
              !inFlightCanvasDisplays.contains(displayID)
        else {
            return
        }

        let now = Date()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let isBurstOrTransition = (now < burstUntil || now < themeTransitionUntil || now < knobPreviewUntil)
        let minInterval: TimeInterval = isBurstOrTransition
            ? (lowPower ? 2.0 : 1.0)
            : (lowPower ? 12.0 : 8.0)
        let elapsed = now.timeIntervalSince(lastCanvasSampleTime[displayID] ?? .distantPast)
        guard force || isWindowSwitch || canvasAnchors[displayID] == nil || elapsed >= minInterval else {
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
                      self.fillMode == .ambient,
                      self.tuning.canvasAnchor > 0.001,
                      let currentEntry = self.overlays[displayID],
                      let sampledAnchor
                else {
                    return
                }

                let freshSnap = WindowInspector.snapshot(on: currentEntry.geom)
                guard !freshSnap.missionControlActive,
                      !freshSnap.topWindows.isEmpty,
                      TopLayoutKey(windows: freshSnap.topWindows) == layoutKey
                else {
                    return
                }

                let previous = self.canvasAnchors[displayID]
                let merged: CanvasColorAnchor
                if let previous, !isWindowSwitch {
                    // Slow EMA keeps the canvas base steady while scrolling past large media.
                    merged = previous.blended(toward: sampledAnchor, alpha: 0.35)
                } else {
                    merged = sampledAnchor
                }

                let significantChange = previous.map { $0.maxChannelDelta(to: merged) > 0.015 } ?? true
                self.canvasAnchors[displayID] = merged
                self.storeCanvasAnchor(merged, for: layoutKey)

                if self.syncEngine == .realtimeStream {
                    self.liveStreams[displayID]?.updateCanvasAnchor(merged, strength: self.tuning.canvasAnchor)
                } else if significantChange && !self.inFlightDisplays.contains(displayID) {
                    self.unchangedBurstCount[displayID] = 0
                    self.refreshAllDisplays(forceSample: true)
                }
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

    private func refreshAllDisplays(forceSample: Bool) {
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
            stopBurstTimer()
            burstTargets.removeAll()
            displayedAppearance.removeAll()
            lastRenderContext.removeAll()
            let pausedText = "\(L("status.paused")) · \(primaryPolarity().label)"
            updateLiveReadout(
                summary: pausedText,
                swatchColor: CGColor(gray: 0.25, alpha: 1),
                isTransparent: true
            )
            let clearColor = CGColor(gray: 0, alpha: 0)
            for (_, entry) in overlays {
                entry.topView?.updateTop(
                    menuBarHeight: entry.geom.menuBarHeight,
                    cornerOverlap: 0,
                    seamSpans: [],
                    barColors: [],
                    cornerColors: [],
                    barSignature: [],
                    cornerSignature: [],
                    topOpacity: 1.0,
                    visible: false,
                    fadeDuration: 0.07
                )
                entry.bottomView.updateBottom(
                    seamSpans: [],
                    color: clearColor,
                    visible: false,
                    fadeDuration: 0.07
                )
            }
            return
        }

        let mouseLoc = NSEvent.mouseLocation
        var primarySummary = "\(L("status.noTopWindow")) · \(primaryPolarity().label)"
        var primarySwatch: CGColor = CGColor(gray: 0.14, alpha: 1)
        var primaryTransparent = true

        for (displayID, entry) in overlays {
            let geom = entry.geom
            let snapshot = WindowInspector.snapshot(on: geom)
            let displayPolarity = polarity(for: displayID)
            let isPrimaryScreen = isButtonScreen(geom.screen) || overlays.count == 1

            if snapshot.missionControlActive {
                extendFastPoll(for: 2.5, reschedule: false)
                burstTargets.removeValue(forKey: displayID)
                liveStreams[displayID]?.setFrozen(true)
                let clearColor = CGColor(gray: 0, alpha: 0)
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: 0,
                    seamSpans: [],
                    barColors: [],
                    cornerColors: [],
                    barSignature: [],
                    cornerSignature: [],
                    topOpacity: CGFloat(tuning.topOpacity),
                    visible: false,
                    fadeDuration: 0.06
                )
                entry.bottomView.updateBottom(
                    seamSpans: [],
                    color: clearColor,
                    visible: false,
                    fadeDuration: 0.06
                )
                if isPrimaryScreen {
                    primarySummary = "Mission Control · \(displayPolarity.label)"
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
            let targetCS = geom.screen.colorSpace?.cgColorSpace
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpaceCreateDeviceRGB()
            let oledBlack = CGColor(colorSpace: targetCS, components: [0, 0, 0, 1]) ?? CGColor(gray: 0, alpha: 1)

            // Barless display ("Displays have separate Spaces = OFF" on secondary, or auto-hidden
            // menu bar on non-notched display): never paint over the top strip or run menu-bar sampling.
            if geom.menuBarHeight <= 0 || entry.topView == nil {
                burstTargets.removeValue(forKey: displayID)
                liveStreams[displayID]?.setFrozen(true)
                let showBottom = (fillMode == .pureBlack) && fillBottomSeam && !bottomSpans.isEmpty
                entry.bottomView.updateBottom(
                    seamSpans: showBottom ? bottomSpans : [],
                    color: oledBlack,
                    visible: showBottom
                )
                if isPrimaryScreen {
                    primarySummary = "\(L("status.menuBarHidden")) · \(displayPolarity.label)"
                    primaryTransparent = true
                }
                continue
            }

            if fillMode == .pureBlack {
                burstTargets.removeValue(forKey: displayID)
                displayedAppearance.removeValue(forKey: displayID)
                lastRenderContext.removeValue(forKey: displayID)
                let blackAppearance = SampledAppearance.solid(cgColor: oledBlack, luminance: 0, hex: "#000000")
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans.isEmpty ? [0...geom.cgFrame.width] : spans,
                    barColors: blackAppearance.barColors,
                    cornerColors: blackAppearance.cornerColors,
                    barSignature: blackAppearance.barSignature,
                    cornerSignature: blackAppearance.cornerSignature,
                    topOpacity: 1.0,
                    maskMenuBarToSpans: false,
                    visible: true
                )
                let showBottom = fillBottomSeam && !bottomSpans.isEmpty
                entry.bottomView.updateBottom(
                    seamSpans: showBottom ? bottomSpans : [],
                    color: oledBlack,
                    visible: showBottom
                )
                if isPrimaryScreen {
                    primarySummary = "\(L("fillMode.pureBlack.title")) · #000000 · \(displayPolarity.label)"
                    primarySwatch = oledBlack
                    primaryTransparent = false
                }
                continue
            }

            guard !topWindows.isEmpty else {
                burstTargets.removeValue(forKey: displayID)
                liveStreams[displayID]?.setFrozen(true)
                lastSampledLayout.removeValue(forKey: displayID)
                lastSampledBounds.removeValue(forKey: displayID)
                displayedAppearance.removeValue(forKey: displayID)
                lastRenderContext.removeValue(forKey: displayID)
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: 0,
                    seamSpans: [],
                    barColors: [],
                    cornerColors: [],
                    barSignature: [],
                    cornerSignature: [],
                    topOpacity: CGFloat(tuning.topOpacity),
                    visible: false,
                    fadeDuration: 0.07
                )
                entry.bottomView.updateBottom(
                    seamSpans: [],
                    color: oledBlack,
                    visible: false,
                    fadeDuration: 0.07
                )
                continue
            }

            let ownerLabel = combinedOwnerName(for: topWindows)
            let orderedIDs = topWindows.map(\.windowID)
            let layoutKey = TopLayoutKey(windowIDs: orderedIDs)
            let boundsList = topWindows.map(\.cgBounds)

            if !hasPerm {
                burstTargets.removeValue(forKey: displayID)
                let fallback = CGColor(colorSpace: targetCS, components: [0.08, 0.08, 0.09, 0.92])
                    ?? CGColor(gray: 0.08, alpha: 0.92)
                let fbAppearance = SampledAppearance.solid(cgColor: fallback, luminance: 0.08, hex: "#141417")
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barColors: fbAppearance.barColors,
                    cornerColors: fbAppearance.cornerColors,
                    barSignature: fbAppearance.barSignature,
                    cornerSignature: fbAppearance.cornerSignature,
                    topOpacity: CGFloat(tuning.topOpacity),
                    visible: true
                )
                let showBottom = fillBottomSeam && !bottomSpans.isEmpty
                entry.bottomView.updateBottom(
                    seamSpans: showBottom ? bottomSpans : [],
                    color: oledBlack,
                    visible: showBottom
                )
                if isPrimaryScreen {
                    primarySummary = "\(ownerLabel) · \(L("status.waitingPermission"))"
                    primarySwatch = fallback
                    primaryTransparent = false
                }
                continue
            }

            let changedWindow = lastSampledLayout[displayID] != orderedIDs
            let changedBounds = lastSampledBounds[displayID] != boundsList
            if changedWindow || changedBounds {
                extendFastPoll(for: 2.5, reschedule: false)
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
                let activeTransition = (now < burstUntil)
                    ? max(0.10, tuning.transitionDuration * 0.78)
                    : tuning.transitionDuration
                let crossfade = changedWindow
                    ? min(0.22, tuning.transitionDuration * 0.6)
                    : activeTransition
                var displaySummary = primarySummary
                var swatch: CGColor?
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
                    swatchColor: &swatch,
                    isTransparentSwatch: &isTransparent
                )
                if isPrimaryScreen {
                    primarySummary = displaySummary
                    primarySwatch = swatch ?? immediate.primaryColor
                    primaryTransparent = isTransparent
                }
            } else if isPrimaryScreen {
                primarySummary = "\(ownerLabel) · \(L("status.sampling")) · \(displayPolarity.label)"
            }

            // Hover / Menu Sampling Freeze: avoid sampling while cursor is in menu bar or a popup menu is open.
            let cursorInMenuBar =
                mouseLoc.y >= geom.screen.frame.maxY - geom.menuBarHeight - 4 &&
                mouseLoc.x >= geom.screen.frame.minX &&
                mouseLoc.x <= geom.screen.frame.maxX
            let samplingFrozen = snapshot.overlayBlocksCapture || cursorInMenuBar

            if !samplingFrozen {
                scheduleCanvasAnchorRefreshIfNeeded(
                    displayID: displayID,
                    layoutKey: layoutKey,
                    boundsList: boundsList,
                    screenCGFrame: geom.cgFrame,
                    targetCS: targetCS,
                    activeOverlayPIDs: snapshot.activeSystemOverlayPIDs,
                    force: forceSample || changedBounds,
                    isWindowSwitch: changedWindow
                )
            }

            if syncEngine == .realtimeStream {
                burstTargets.removeValue(forKey: displayID)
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
                continue
            }

            burstTargets[displayID] = BurstTarget(
                layoutKey: layoutKey,
                orderedWindowIDs: orderedIDs,
                ownerName: ownerLabel,
                boundsList: boundsList,
                activeOverlayPIDs: snapshot.activeSystemOverlayPIDs,
                spans: spans,
                bottomSpans: bottomSpans,
                isFrozen: samplingFrozen
            )

            // Smart Adaptive Burst: 30fps (33ms) active -> 4fps (250ms) unchanged backoff;
            // deep idle backs off 1.5s -> 3.0s -> 6.0s (2.5s -> 5.0s -> 10.0s LPM) when unchanged.
            let elapsed = now.timeIntervalSince(lastSampleTime[displayID] ?? .distantPast)
            let shouldSample: Bool
            if forceSample || changedWindow || changedBounds {
                shouldSample = true
            } else if now < burstUntil, burstTimer != nil {
                shouldSample = false
            } else {
                let unchanged = unchangedBurstCount[displayID] ?? 0
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                let idleInterval: TimeInterval
                if unchanged == 0 {
                    idleInterval = lowPower ? 2.5 : 1.5
                } else if unchanged < 3 {
                    idleInterval = lowPower ? 5.0 : 3.0
                } else {
                    idleInterval = lowPower ? 10.0 : 6.0
                }
                shouldSample = elapsed >= idleInterval
            }

            if !samplingFrozen && shouldSample && !inFlightDisplays.contains(displayID) {
                inFlightDisplays.insert(displayID)
                let capturedLayoutKey = layoutKey
                let capturedOrderedIDs = orderedIDs
                let capturedBoundsList = boundsList
                let capturedOwnerName = ownerLabel
                let screenCGFrame = geom.cgFrame
                let backingScale = geom.screen.backingScaleFactor
                let activeOverlayPIDs = snapshot.activeSystemOverlayPIDs
                let capturedPolarity = displayPolarity
                let capturedGuard = applyContrastGuard
                let capturedSpread = tuning.horizontalSpread
                let capturedCap = tuning.brightnessCap
                let capturedAnchorStrength = tuning.canvasAnchor
                let capturedAnchor = (capturedAnchorStrength > 0.001) ? canvasAnchors[displayID] : nil
                let isWindowSwitch = changedWindow

                Task {
                    let sampled = await sampler.sampleCompositedTopAppearance(
                        displayID: displayID,
                        screenCGFrame: screenCGFrame,
                        windowBoundsListCG: capturedBoundsList,
                        targetColorSpace: targetCS,
                        backingScale: backingScale,
                        activeOverlayPIDs: activeOverlayPIDs,
                        glyphPolarity: capturedPolarity,
                        applyContrastGuard: capturedGuard,
                        horizontalSpread: capturedSpread,
                        brightnessCap: capturedCap,
                        canvasAnchor: capturedAnchor,
                        canvasAnchorStrength: capturedAnchorStrength
                    )
                    await MainActor.run {
                        self.inFlightDisplays.remove(displayID)
                        self.lastSampledLayout[displayID] = capturedOrderedIDs
                        self.lastSampledBounds[displayID] = capturedBoundsList
                        self.lastSampleTime[displayID] = Date()

                        guard !self.isSuspended, let currentEntry = self.overlays[displayID] else { return }
                        let freshSnap = WindowInspector.snapshot(on: currentEntry.geom)
                        guard !freshSnap.missionControlActive,
                              !freshSnap.topWindows.isEmpty,
                              TopLayoutKey(windows: freshSnap.topWindows) == capturedLayoutKey,
                              self.polarity(for: displayID) == capturedPolarity,
                              self.applyContrastGuard == capturedGuard,
                              self.tuning.horizontalSpread == capturedSpread,
                              self.tuning.brightnessCap == capturedCap,
                              self.tuning.canvasAnchor == capturedAnchorStrength,
                              let sampled
                        else {
                            return
                        }

                        let freshSpans: [ClosedRange<CGFloat>] = freshSnap.topWindows.compactMap { win in
                            let x0 = max(0, win.cgBounds.minX - currentEntry.geom.cgFrame.minX)
                            let x1 = min(currentEntry.geom.cgFrame.width, win.cgBounds.maxX - currentEntry.geom.cgFrame.minX)
                            return (x1 - x0 > 4) ? (x0...x1) : nil
                        }
                        let freshBottomSpans: [ClosedRange<CGFloat>] = freshSnap.bottomWindows.compactMap { win in
                            let x0 = max(0, win.cgBounds.minX - currentEntry.geom.cgFrame.minX)
                            let x1 = min(currentEntry.geom.cgFrame.width, win.cgBounds.maxX - currentEntry.geom.cgFrame.minX)
                            return (x1 - x0 > 4) ? (x0...x1) : nil
                        }
                        self.finishOneShotSample(
                            sampled,
                            displayID: displayID,
                            layoutKey: capturedLayoutKey,
                            ownerName: capturedOwnerName,
                            entry: currentEntry,
                            spans: freshSpans,
                            bottomSpans: freshBottomSpans,
                            capturedPolarity: capturedPolarity,
                            targetCS: targetCS,
                            isWindowSwitch: isWindowSwitch
                        )
                    }
                }
            }
        }

        updateLiveReadout(
            summary: primarySummary,
            swatchColor: primarySwatch,
            isTransparent: primaryTransparent
        )
        reschedulePollTimerIfNeeded(now: now)
    }

    private func finishOneShotSample(
        _ sampled: SampledAppearance,
        displayID: CGDirectDisplayID,
        layoutKey: TopLayoutKey,
        ownerName: String,
        entry: DisplayOverlay,
        spans: [ClosedRange<CGFloat>],
        bottomSpans: [ClosedRange<CGFloat>],
        capturedPolarity: MenuBarGlyphPolarity,
        targetCS: CGColorSpace,
        isWindowSwitch: Bool
    ) {
        cachedAppearances[displayID] = sampled
        storeWindowColor(sampled, for: layoutKey)

        let sameSignature = (sampled.barSignature == lastBurstBarSig[displayID] && sampled.cornerSignature == lastBurstCornerSig[displayID])
        lastBurstBarSig[displayID] = sampled.barSignature
        lastBurstCornerSig[displayID] = sampled.cornerSignature

        let now = Date()
        let isBurstActive = (now < burstUntil)
        let isThemeTransition = (now < themeTransitionUntil)
        displayedAppearance[displayID] = sampled

        unchangedBurstCount[displayID] = BurstBackoff.nextUnchangedCount(
            current: unchangedBurstCount[displayID] ?? 0,
            isWindowSwitch: isWindowSwitch,
            sameSignature: sameSignature
        )

        // If an idle sample caught an ongoing color change (e.g. app theme/tab/wallpaper switch
        // without click/scroll), kick a short transition burst to track subsequent frames smoothly.
        if !isBurstActive && !isWindowSwitch && !sameSignature {
            startTransitionBurst(duration: 0.95, triggerImmediate: false)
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
        let crossfade = (now < knobPreviewUntil)
            ? 0.04
            : (isThemeTransition
                ? max(0.24, smoothDuration)
                : (isWindowSwitch ? min(0.24, smoothDuration * 0.85) : smoothDuration))
        var updatedSummary = activeSummary
        var swatch: CGColor?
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
            swatchColor: &swatch,
            isTransparentSwatch: &isTransparent
        )
        if isButtonScreen(entry.geom.screen) || overlays.count == 1 {
            updateLiveReadout(
                summary: updatedSummary,
                swatchColor: swatch ?? sampled.primaryColor,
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
        swatchColor: inout CGColor?,
        isTransparentSwatch: inout Bool
    ) {
        let geom = entry.geom
        let oledBlack = CGColor(colorSpace: targetCS, components: [0, 0, 0, 1]) ?? CGColor(gray: 0, alpha: 1)
        let baseOpacity = CGFloat(tuning.topOpacity)
        let bgLuma = displayWallpaperLuminance[geom.displayID]
        let barLuminance = SampledAppearance.meanLuminance(of: sampled.barRGB, fallback: sampled.averageLuminance)
        let cornerLuminance = SampledAppearance.meanLuminance(of: sampled.cornerRGB, fallback: sampled.averageLuminance)
        let barOpacity = CGFloat(TuningParameters.effectiveTopOpacity(
            baseOpacity: tuning.topOpacity,
            appliedLuminance: min(barLuminance, cornerLuminance),
            wallpaperLuminance: bgLuma
        ))
        let rawOpacity = CGFloat(TuningParameters.effectiveTopOpacity(
            baseOpacity: tuning.topOpacity,
            appliedLuminance: cornerLuminance,
            wallpaperLuminance: bgLuma
        ))
        // Two-layer Liquid Glass veil: raw original app colors always flow from `cornerLayer` into
        // the menu bar base while the contrast-protected `barRGB` veil floats softly over the glyph zone.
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
                barColors: sampled.barColors,
                cornerColors: sampled.cornerColors,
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
            swatchColor = sampled.primaryColor
            isTransparentSwatch = false
            summary = "\(ownerName) · \(appliedHex) · \(glyphPolarity.label)"

        case .exactRaw:
            entry.topView?.updateTop(
                menuBarHeight: geom.menuBarHeight,
                cornerOverlap: overlap,
                seamSpans: spans,
                barRGB: sampled.cornerRGB,
                cornerRGB: sampled.cornerRGB,
                barColors: sampled.cornerColors,
                cornerColors: sampled.cornerColors,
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
            let midIdx = min(max(0, sampled.cornerColors.count - 1), ColorSampler.profileStopCount / 2)
            swatchColor = sampled.cornerColors.isEmpty ? sampled.primaryColor : sampled.cornerColors[midIdx]
            isTransparentSwatch = false
            summary = "\(ownerName) · \(appliedHex) · \(glyphPolarity.label)"

        case .transparent:
            if isContrastConflict {
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: 0,
                    seamSpans: [],
                    barColors: [],
                    cornerColors: [],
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
                swatchColor = CGColor(gray: 0, alpha: 0)
                isTransparentSwatch = true
                summary = "\(ownerName) · \(transparentLabel) · \(glyphPolarity.label)"
            } else {
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: sampled.barRGB,
                    cornerRGB: sampled.cornerRGB,
                    barColors: sampled.barColors,
                    cornerColors: sampled.cornerColors,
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
                swatchColor = sampled.primaryColor
                isTransparentSwatch = false
                summary = "\(ownerName) · \(appliedHex) · \(glyphPolarity.label)"
            }

        case .darkTint:
            if isContrastConflict {
                let tint = CGColor(colorSpace: targetCS, components: [0.078, 0.078, 0.086, 0.94])
                    ?? CGColor(gray: 0.08, alpha: 0.94)
                let tintAppearance = SampledAppearance.solid(cgColor: tint, luminance: 0.08, hex: "#141416")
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
                    barColors: tintAppearance.barColors,
                    cornerColors: tintAppearance.cornerColors,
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
                swatchColor = tint
                isTransparentSwatch = false
                summary = "\(ownerName) · #141416 · \(glyphPolarity.label)"
            } else {
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: sampled.barRGB,
                    cornerRGB: sampled.cornerRGB,
                    barColors: sampled.barColors,
                    cornerColors: sampled.cornerColors,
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
                swatchColor = sampled.primaryColor
                isTransparentSwatch = false
                summary = "\(ownerName) · \(appliedHex) · \(glyphPolarity.label)"
            }

        case .pureBlack:
            if isContrastConflict {
                let blackAppearance = SampledAppearance.solid(cgColor: oledBlack, luminance: 0, hex: "#000000")
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: blackAppearance.barRGB,
                    cornerRGB: blackAppearance.cornerRGB,
                    barColors: blackAppearance.barColors,
                    cornerColors: blackAppearance.cornerColors,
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
                swatchColor = oledBlack
                isTransparentSwatch = false
                summary = "\(ownerName) · #000000 · \(glyphPolarity.label)"
            } else {
                entry.topView?.updateTop(
                    menuBarHeight: geom.menuBarHeight,
                    cornerOverlap: overlap,
                    seamSpans: spans,
                    barRGB: sampled.barRGB,
                    cornerRGB: sampled.cornerRGB,
                    barColors: sampled.barColors,
                    cornerColors: sampled.cornerColors,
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
                swatchColor = sampled.primaryColor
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
