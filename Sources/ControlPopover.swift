import AppKit
import Foundation
import SwiftUI

enum FillMode: String, CaseIterable, Sendable {
    case ambient
    case pureBlack
    case paused

    var title: String {
        switch self {
        case .ambient: return L("fillMode.ambient.title")
        case .pureBlack: return L("fillMode.pureBlack.title")
        case .paused: return L("fillMode.paused.title")
        }
    }

    var shortTitle: String {
        switch self {
        case .ambient: return L("fillMode.ambient.short")
        case .pureBlack: return L("fillMode.pureBlack.short")
        case .paused: return L("fillMode.paused.short")
        }
    }
}

enum SyncEngine: String, CaseIterable, Sendable {
    case scrollBurst
    case realtimeStream

    var shortTitle: String {
        switch self {
        case .scrollBurst: return L("syncEngine.scrollBurst.short")
        case .realtimeStream: return L("syncEngine.realtimeStream.short")
        }
    }
}

enum BurstBackoff {
    /// Fluid motion-only scroll tracking: ~15Hz ONLY while top-edge colors are actively shifting
    /// (overlapping smoothly with the 0.26s OKLab spring glide), rapidly backing off when static
    /// and dropping to 0/s the moment motion ends.
    static let scrollReactiveIntervalNormal: TimeInterval = 0.065
    static let scrollReactiveIntervalLowPower: TimeInterval = 0.14
    static let scrollSecondProbeInterval: TimeInterval = 0.18
    static let scrollMidBackoffInterval: TimeInterval = 0.55
    static let scrollSlowBackoffInterval: TimeInterval = 1.40
    /// Minimum spacing between safety scroll probes on windows proven to have static solid titlebars.
    static let staticScrollCooldown: TimeInterval = 2.50
    /// Brief delay after scroll begins so the first probe reads actual scrolled pixels (not delta=0 touch).
    static let scrollInitialProbeDelay: TimeInterval = 0.030
    /// Clean settle debounce delays after scroll or click input.
    static let scrollSettleDelay: TimeInterval = 0.14
    static let clickProbeDelay: TimeInterval = 0.030
    static let clickSettleDelay: TimeInterval = 0.18
    /// Minimum spacing between consecutive unchanged click probes on static solid titlebars.
    static let staticClickCooldown: TimeInterval = 0.65
    /// Minimum per-channel RGB delta (0..1) across the 64-stop contour to count as a visual change.
    static let perceptualDeltaThreshold: Double = 3.5 / 255.0
    /// Minimum interval between bounds-triggered captures while continuously dragging/resizing.
    static let dragCaptureMinInterval: TimeInterval = 0.25

    static func scrollInterval(unchangedInGesture: Int, staticStreak: Int, lowPowerMode: Bool) -> TimeInterval {
        if staticStreak >= 2 {
            return lowPowerMode ? 3.50 : staticScrollCooldown
        }
        let base = lowPowerMode ? scrollReactiveIntervalLowPower : scrollReactiveIntervalNormal
        switch unchangedInGesture {
        case 0:
            return base
        case 1:
            return lowPowerMode ? 0.32 : scrollSecondProbeInterval
        case 2:
            return lowPowerMode ? 0.85 : scrollMidBackoffInterval
        default:
            return lowPowerMode ? 2.00 : scrollSlowBackoffInterval
        }
    }
}

enum ContrastPolicy: String, CaseIterable, Sendable {
    case adaptiveContrast
    case exactRaw
    case transparent
    case darkTint
    case pureBlack

    var title: String {
        switch self {
        case .adaptiveContrast: return L("contrastPolicy.adaptiveContrast")
        case .exactRaw: return L("contrastPolicy.exactRaw")
        case .transparent: return L("contrastPolicy.transparent")
        case .darkTint: return L("contrastPolicy.darkTint")
        case .pureBlack: return L("contrastPolicy.pureBlack")
        }
    }
}

enum TuningKnob: Sendable {
    case topOpacity
    case horizontalSpread
    case emaFactor
    case transitionDuration
    case brightnessCap
    case canvasAnchor
}

struct SettingsStore {
    enum Keys {
        static let fillMode = "melisma.fillMode"
        static let syncEngine = "melisma.syncEngine"
        static let contrastPolicy = "melisma.contrastPolicy"
        static let fillCornerSeam = "melisma.fillCornerSeam"
        static let fillBottomSeam = "melisma.fillBottomSeam"
        static let topOpacity = "melisma.tuning.topOpacity"
        static let horizontalSpread = "melisma.tuning.horizontalSpread"
        static let emaFactor = "melisma.tuning.emaFactor"
        static let transitionDuration = "melisma.tuning.transitionDuration"
        static let brightnessCap = "melisma.tuning.brightnessCap"
        static let canvasAnchor = "melisma.tuning.canvasAnchor"
    }

    struct Snapshot: Equatable, Sendable {
        var fillMode: FillMode = .ambient
        var syncEngine: SyncEngine = .scrollBurst
        var contrastPolicy: ContrastPolicy = .adaptiveContrast
        var fillCornerSeam: Bool = true
        var fillBottomSeam: Bool = true
        var tuning: TuningParameters = .defaults
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> Snapshot {
        let fillMode = loadFillMode(from: defaults, forKey: Keys.fillMode)
        let syncEngine = defaults.string(forKey: Keys.syncEngine).flatMap(SyncEngine.init(rawValue:)) ?? .scrollBurst
        let contrastPolicy = defaults.string(forKey: Keys.contrastPolicy).flatMap(ContrastPolicy.init(rawValue:)) ?? .adaptiveContrast

        let tuning = TuningParameters(
            topOpacity: loadClampedDouble(
                from: defaults,
                forKey: Keys.topOpacity,
                default: TuningParameters.defaults.topOpacity,
                range: TuningParameters.topOpacityRange
            ),
            horizontalSpread: loadClampedDouble(
                from: defaults,
                forKey: Keys.horizontalSpread,
                default: TuningParameters.defaults.horizontalSpread,
                range: TuningParameters.horizontalSpreadRange
            ),
            emaFactor: loadClampedDouble(
                from: defaults,
                forKey: Keys.emaFactor,
                default: TuningParameters.defaults.emaFactor,
                range: TuningParameters.emaFactorRange
            ),
            transitionDuration: loadClampedDouble(
                from: defaults,
                forKey: Keys.transitionDuration,
                default: TuningParameters.defaults.transitionDuration,
                range: TuningParameters.transitionDurationRange
            ),
            brightnessCap: loadClampedDouble(
                from: defaults,
                forKey: Keys.brightnessCap,
                default: TuningParameters.defaults.brightnessCap,
                range: TuningParameters.brightnessCapRange
            ),
            canvasAnchor: loadClampedDouble(
                from: defaults,
                forKey: Keys.canvasAnchor,
                default: TuningParameters.defaults.canvasAnchor,
                range: TuningParameters.canvasAnchorRange
            )
        )

        return Snapshot(
            fillMode: fillMode,
            syncEngine: syncEngine,
            contrastPolicy: contrastPolicy,
            fillCornerSeam: loadBool(from: defaults, forKey: Keys.fillCornerSeam, default: true),
            fillBottomSeam: loadBool(from: defaults, forKey: Keys.fillBottomSeam, default: true),
            tuning: tuning
        )
    }

    func save(_ snapshot: Snapshot) {
        let clamped = snapshot.tuning.clamped()
        defaults.set(snapshot.fillMode.rawValue, forKey: Keys.fillMode)
        defaults.set(snapshot.syncEngine.rawValue, forKey: Keys.syncEngine)
        defaults.set(snapshot.contrastPolicy.rawValue, forKey: Keys.contrastPolicy)
        defaults.set(snapshot.fillCornerSeam, forKey: Keys.fillCornerSeam)
        defaults.set(snapshot.fillBottomSeam, forKey: Keys.fillBottomSeam)
        defaults.set(clamped.topOpacity, forKey: Keys.topOpacity)
        defaults.set(clamped.horizontalSpread, forKey: Keys.horizontalSpread)
        defaults.set(clamped.emaFactor, forKey: Keys.emaFactor)
        defaults.set(clamped.transitionDuration, forKey: Keys.transitionDuration)
        defaults.set(clamped.brightnessCap, forKey: Keys.brightnessCap)
        defaults.set(clamped.canvasAnchor, forKey: Keys.canvasAnchor)
    }

    private func loadFillMode(from store: UserDefaults, forKey key: String) -> FillMode {
        guard let raw = store.string(forKey: key) else { return .ambient }
        if let mode = FillMode(rawValue: raw) {
            return mode
        }
        // Migrate legacy v0.8.x SurfaceStyle-derived fill modes cleanly.
        switch raw {
        case "seamGlassSubtle", "seamGlassLight", "solidOpaque":
            return .ambient
        default:
            return .ambient
        }
    }

    private func loadBool(from store: UserDefaults, forKey key: String, default fallback: Bool) -> Bool {
        guard let raw = store.object(forKey: key),
              CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID(),
              let flag = raw as? Bool
        else {
            return fallback
        }
        return flag
    }

    private func loadClampedDouble(
        from store: UserDefaults,
        forKey key: String,
        default fallback: Double,
        range: ClosedRange<Double>
    ) -> Double {
        guard let raw = store.object(forKey: key) else { return fallback }
        if CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID() {
            return fallback
        }
        guard let num = raw as? NSNumber else { return fallback }
        return TuningParameters.clamp(num.doubleValue, to: range, fallback: fallback)
    }
}

@MainActor
final class PopoverViewModel: ObservableObject {
    @Published var fillMode: FillMode = .ambient
    @Published var syncEngine: SyncEngine = .scrollBurst
    @Published var contrastPolicy: ContrastPolicy = .adaptiveContrast
    @Published var fillCornerSeam: Bool = true
    @Published var fillBottomSeam: Bool = true
    @Published var tuning: TuningParameters = .defaults
    @Published var launchAtLogin: Bool = false
    @Published var hasPermission: Bool = false
    @Published var liveSubtitle: String = L("status.idle")
    @Published var liveSwatchColor: CGColor = CGColor(gray: 0.08, alpha: 1.0)
    @Published var isTransparentSwatch: Bool = false
    @Published var updateState: UpdateState = .idle

    var onToggleActive: (() -> Void)?
    var onFillModeChange: ((FillMode) -> Void)?
    var onSyncEngineChange: ((SyncEngine) -> Void)?
    var onTuningChange: ((TuningParameters, TuningKnob) -> Void)?
    var onContrastPolicyChange: ((ContrastPolicy) -> Void)?
    var onCornerSeamChange: ((Bool) -> Void)?
    var onBottomSeamChange: ((Bool) -> Void)?
    var onToggleLaunchAtLogin: (() -> Void)?
    var onRequestPermission: (() -> Void)?
    var onRestartApp: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onInstallUpdate: ((UpdateRelease) -> Void)?
    var onOpenReleases: (() -> Void)?
    var onResetDefaults: (() -> Void)?
    var onQuit: (() -> Void)?

    var isEnabled: Bool {
        fillMode != .paused
    }
}

private struct LiquidGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

private struct LiquidGlassCapsuleModifier: ViewModifier {
    let interactive: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let base = interactive ? Glass.regular.interactive() : Glass.regular
            let styled = tint.map { base.tint($0) } ?? base
            content
                .glassEffect(styled, in: .capsule)
        } else {
            content
                .background {
                    if let tint {
                        Capsule().fill(tint)
                    } else {
                        Capsule().fill(.ultraThinMaterial)
                    }
                }
        }
    }
}

private extension View {
    func liquidGlassCard(cornerRadius: CGFloat = 14) -> some View {
        modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius))
    }

    func liquidGlassCapsule(interactive: Bool = true, tint: Color? = nil) -> some View {
        modifier(LiquidGlassCapsuleModifier(interactive: interactive, tint: tint))
    }
}

struct ControlPopoverView: View {
    @ObservedObject var model: PopoverViewModel

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                GlassEffectContainer(spacing: 10) {
                    mainContent
                }
            } else {
                mainContent
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    private var mainContent: some View {
        VStack(spacing: 10) {
            headerSection
            modeAndEngineCard
            tuningCard
            optionsCard
            footerSection
        }
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            ZStack {
                if model.isTransparentSwatch {
                    Circle()
                        .fill(.clear)
                        .overlay(
                            Image(systemName: "circle.dotted")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.secondary)
                        )
                } else {
                    Circle()
                        .fill(Color(cgColor: model.liveSwatchColor))
                        .overlay(
                            Circle()
                                .strokeBorder(.primary.opacity(0.18), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                }
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text("Melisma")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(model.liveSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            Button {
                model.onToggleActive?()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.isEnabled ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 6.5, height: 6.5)
                    Text(model.isEnabled ? L("toggle.on") : L("toggle.off"))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .liquidGlassCapsule(
                interactive: true,
                tint: model.isEnabled ? Color.accentColor.opacity(0.18) : nil
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .liquidGlassCard(cornerRadius: 14)
    }

    private var modeAndEngineCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(FillMode.allCases, id: \.self) { mode in
                    let isSelected = (model.fillMode == mode)
                    Button {
                        model.fillMode = mode
                        model.onFillModeChange?(mode)
                    } label: {
                        Text(mode.shortTitle)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .liquidGlassCapsule(
                        interactive: true,
                        tint: isSelected ? Color.accentColor.opacity(0.24) : nil
                    )
                }
            }

            Divider()
                .opacity(0.45)

            HStack(spacing: 8) {
                Text(L("syncEngine.label"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    ForEach(SyncEngine.allCases, id: \.self) { engine in
                        let isSelected = (model.syncEngine == engine)
                        Button {
                            model.syncEngine = engine
                            model.onSyncEngineChange?(engine)
                        } label: {
                            Text(engine.shortTitle)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(engine == .realtimeStream ? L("syncEngine.realtimeStream.notice") : L("syncEngine.scrollBurst.help"))
                        .liquidGlassCapsule(
                            interactive: true,
                            tint: isSelected ? Color.accentColor.opacity(0.24) : nil
                        )
                    }
                }
            }

            if model.syncEngine == .realtimeStream {
                HStack(spacing: 5) {
                    Image(systemName: "record.circle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.purple)
                    Text(L("syncEngine.realtimeStream.notice"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .liquidGlassCard(cornerRadius: 14)
    }

    private var tuningCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            sliderRow(
                title: L("tuning.topOpacity"),
                valueText: "\(Int(round(model.tuning.topOpacity * 100)))%",
                value: tuningBinding(\.topOpacity, knob: .topOpacity),
                range: TuningParameters.topOpacityRange
            )

            sliderRow(
                title: L("tuning.horizontalSpread"),
                valueText: String(format: "%.1f", model.tuning.horizontalSpread),
                value: tuningBinding(\.horizontalSpread, knob: .horizontalSpread),
                range: TuningParameters.horizontalSpreadRange
            )

            sliderRow(
                title: L("tuning.emaFactor"),
                valueText: String(format: "%.2f", model.tuning.emaFactor),
                value: tuningBinding(\.emaFactor, knob: .emaFactor),
                range: TuningParameters.emaFactorRange
            )

            sliderRow(
                title: L("tuning.transitionDuration"),
                valueText: String(format: "%.2fs", model.tuning.transitionDuration),
                value: tuningBinding(\.transitionDuration, knob: .transitionDuration),
                range: TuningParameters.transitionDurationRange
            )

            sliderRow(
                title: L("tuning.brightnessCap"),
                valueText: model.tuning.brightnessCap >= 0.99
                    ? "1.00"
                    : String(format: "%.2f", model.tuning.brightnessCap),
                value: tuningBinding(\.brightnessCap, knob: .brightnessCap),
                range: TuningParameters.brightnessCapRange
            )

            sliderRow(
                title: L("tuning.canvasAnchor"),
                valueText: model.tuning.canvasAnchor < 0.01
                    ? L("toggle.off")
                    : "\(Int(round(model.tuning.canvasAnchor * 100)))%",
                value: tuningBinding(\.canvasAnchor, knob: .canvasAnchor),
                range: TuningParameters.canvasAnchorRange
            )
            .help(L("tuning.canvasAnchor.help"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .opacity(model.fillMode == .paused ? 0.55 : 1.0)
        .liquidGlassCard(cornerRadius: 14)
    }

    private var optionsCard: some View {
        VStack(spacing: 7) {
            HStack {
                Text(L("options.contrastPolicy"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Picker("", selection: Binding(
                    get: { model.contrastPolicy },
                    set: { policy in
                        model.contrastPolicy = policy
                        model.onContrastPolicyChange?(policy)
                    }
                )) {
                    ForEach(ContrastPolicy.allCases, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 136, alignment: .trailing)
            }

            Divider()
                .opacity(0.45)

            compactToggle(
                L("options.topCornerSeam"),
                isOn: Binding(
                    get: { model.fillCornerSeam },
                    set: { flag in
                        model.fillCornerSeam = flag
                        model.onCornerSeamChange?(flag)
                    }
                )
            )

            compactToggle(
                L("options.bottomCornerSeam"),
                isOn: Binding(
                    get: { model.fillBottomSeam },
                    set: { flag in
                        model.fillBottomSeam = flag
                        model.onBottomSeamChange?(flag)
                    }
                )
            )

            compactToggle(
                L("options.launchAtLogin"),
                isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { _ in
                        model.onToggleLaunchAtLogin?()
                    }
                )
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .liquidGlassCard(cornerRadius: 14)
    }

    private var appVersionLabel: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
        return "v\(ver)"
    }

    private var isUpdateBusy: Bool {
        switch model.updateState {
        case .checking, .downloading, .verifying, .installing:
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private var updateStatusStrip: some View {
        switch model.updateState {
        case .idle:
            EmptyView()

        case .checking:
            HStack(spacing: 7) {
                ProgressView()
                    .controlSize(.mini)
                Text(L("update.checking"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlassCard(cornerRadius: 12)

        case .upToDate:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
                Text(L("update.upToDate"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlassCard(cornerRadius: 12)

        case .available(let release):
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.blue)
                    Text(String(format: L("update.available"), release.version))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                }
                HStack(spacing: 6) {
                    Button {
                        model.onInstallUpdate?(release)
                    } label: {
                        Text(L("update.install"))
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .liquidGlassCapsule(interactive: true, tint: Color.accentColor.opacity(0.24))

                    Button {
                        model.onOpenReleases?()
                    } label: {
                        Text(L("update.openReleases"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5.5)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .liquidGlassCapsule(interactive: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .liquidGlassCard(cornerRadius: 12)

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(String(format: L("update.downloading"), Int(round(progress * 100))))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                    Spacer()
                }
                ProgressView(value: progress, total: 1.0)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlassCard(cornerRadius: 12)

        case .verifying:
            HStack(spacing: 7) {
                ProgressView()
                    .controlSize(.mini)
                Text(L("update.verifying"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlassCard(cornerRadius: 12)

        case .installing:
            HStack(spacing: 7) {
                ProgressView()
                    .controlSize(.mini)
                Text(L("update.installing"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlassCard(cornerRadius: 12)

        case .manualInstallRequired:
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "externaldrive.badge.checkmark")
                    .font(.system(size: 12))
                    .foregroundStyle(.blue)
                    .padding(.top, 1)
                Text(L("update.readOnlyFallback"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlassCard(cornerRadius: 12)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                    Text(L("update.failed"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Button {
                        model.onOpenReleases?()
                    } label: {
                        Text(L("update.openReleases"))
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .liquidGlassCapsule(interactive: true)
                }
                if !message.isEmpty {
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .liquidGlassCard(cornerRadius: 12)
        }
    }

    private var footerSection: some View {
        VStack(spacing: 8) {
            if !model.hasPermission {
                HStack(spacing: 6) {
                    Button {
                        model.onRequestPermission?()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                            Text(L("permission.grant"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .liquidGlassCapsule(interactive: true, tint: Color.orange.opacity(0.22))

                    Button {
                        model.onRestartApp?()
                    } label: {
                        Text(L("permission.restart"))
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(L("permission.restart.help"))
                    .liquidGlassCapsule(interactive: true)
                }
            }

            updateStatusStrip

            HStack(spacing: 8) {
                Button {
                    model.onResetDefaults?()
                } label: {
                    Text(L("footer.reset"))
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .liquidGlassCapsule(interactive: true)

                Spacer()

                Button {
                    model.onCheckForUpdates?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(appVersionLabel)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isUpdateBusy)
                .help(L("footer.checkUpdates"))
                .accessibilityLabel(L("update.check"))
                .liquidGlassCapsule(interactive: true)

                Spacer()

                Button {
                    model.onQuit?()
                } label: {
                    HStack(spacing: 4) {
                        Text(L("footer.quit"))
                            .font(.system(size: 11.5, weight: .medium))
                        Text("⌘Q")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5.5)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("q", modifiers: .command)
                .liquidGlassCapsule(interactive: true)
            }
        }
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(valueText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    private func compactToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }

    private func tuningBinding(
        _ keyPath: WritableKeyPath<TuningParameters, Double>,
        knob: TuningKnob
    ) -> Binding<Double> {
        Binding(
            get: { model.tuning[keyPath: keyPath] },
            set: { newValue in
                var updated = model.tuning
                updated[keyPath: keyPath] = newValue
                updated = updated.clamped()
                guard updated != model.tuning else { return }
                model.tuning = updated
                model.onTuningChange?(updated, knob)
            }
        )
    }
}
