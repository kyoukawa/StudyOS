import SwiftUI

/// StudyOS v2.5 Unified Design System (60-30-10 Low-Saturation Academic Minimalist Tokens).
/// Consolidates legacy `StudyOSGlassMetrics` and `StudyDesign` into one token hierarchy:
/// - Persistent reading chrome (48pt top bar, 36pt pane tab bar, 8pt split divider): zero blur, zero shadow, solid 0.75pt hairline.
/// - Transient floating surfaces (sidebar, sheets, popovers, Zen capsule, toast HUD): clean `.thinMaterial` + single 0.75pt hairline + restrained elevation.
enum StudyDesign {
    // 8pt Grid Spacing Scale
    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 24

    // 4-Tier Continuous Corner Radius Scale
    static let panelRadius: CGFloat = 20
    static let cardRadius: CGFloat = 14
    static let controlRadius: CGFloat = 10
    static let hairlineWidth: CGFloat = 0.75

    // Fixed Bar & Touch Ergonomics
    static let topBarHeight: CGFloat = 48
    static let paneTabBarHeight: CGFloat = 36 // Aligned 1:1 with MultiDocPaneTabHeader & DotGridScratchView 36pt header
    static let splitDividerWidth: CGFloat = 8
    static let minTapTarget: CGFloat = 44

    // Unified Palette (synced 1:1 with Assets.xcassets/AccentColor & StudySharedPalette)
    static let accentLight = StudySharedPalette.accentLight
    static let accentDark  = StudySharedPalette.accentDark
    static let highlightAmber = StudySharedPalette.highlightAmber

    static func accent(_ scheme: ColorScheme) -> Color {
        StudySharedPalette.accent(scheme)
    }

    static func paperSurface(_ scheme: ColorScheme) -> Color {
        StudySharedPalette.paperSurface(scheme)
    }

    static func elevatedSurface(_ scheme: ColorScheme) -> Color {
        StudySharedPalette.elevatedSurface(scheme)
    }

    static func mutedFill(_ scheme: ColorScheme) -> Color {
        StudySharedPalette.mutedFill(scheme)
    }

    static func hairline(_ scheme: ColorScheme) -> Color {
        StudySharedPalette.hairline(scheme)
    }

    static let success = StudySharedPalette.successLight
    static let warning = StudySharedPalette.warningLight
    static let danger  = StudySharedPalette.dangerLight
}

/// Backward-compatible alias mapped strictly onto `StudyDesign` tokens (eliminates 24/16/14/12 drift).
enum StudyOSGlassMetrics {
    static let panelRadius: CGFloat = StudyDesign.panelRadius
    static let cardRadius: CGFloat = StudyDesign.cardRadius
    static let rowRadius: CGFloat = StudyDesign.cardRadius
    static let chipRadius: CGFloat = StudyDesign.controlRadius
    static let tabRadius: CGFloat = StudyDesign.controlRadius
    static let barHorizontalPadding: CGFloat = StudyDesign.spacingM
    static let barVerticalPadding: CGFloat = 7
    static let minTapTarget: CGFloat = StudyDesign.minTapTarget
}

/// Clean neutral backdrop for sheets, settings, and floating sidebar (zero tinted gradient noise).
struct StudyOSGlassCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        StudyDesign.paperSurface(colorScheme)
            .ignoresSafeArea()
    }
}

/// Clean elevated rounded row surface for grouped List / Form rows.
struct StudyOSGlassListRowSurface: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
            .fill(StudyDesign.elevatedSurface(colorScheme))
            .overlay(
                RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                    .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
            )
    }
}

struct StudyOSGlassCapsuleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var prominent: Bool = false
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shadowColor = colorScheme == .dark ? Color.black.opacity(0.24) : Color.black.opacity(0.05)

        content
            .background {
                Capsule(style: .continuous)
                    .fill(prominent ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(StudyDesign.elevatedSurface(colorScheme)))
                    .overlay {
                        if let tint {
                            Capsule(style: .continuous)
                                .fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.08))
                        }
                    }
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
            }
            .shadow(color: prominent ? shadowColor : .clear, radius: 6, x: 0, y: 2)
    }
}

struct StudyOSGlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = StudyDesign.cardRadius
    var prominent: Bool = false
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let shadowColor = colorScheme == .dark ? Color.black.opacity(0.26) : Color.black.opacity(0.06)

        content
            .background {
                shape
                    .fill(prominent ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(StudyDesign.elevatedSurface(colorScheme)))
                    .overlay {
                        if let tint {
                            shape.fill(tint.opacity(colorScheme == .dark ? 0.12 : 0.07))
                        }
                    }
            }
            .overlay {
                shape.strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
            }
            .shadow(color: prominent ? shadowColor : .clear, radius: 8, x: 0, y: 3)
    }
}

/// Zero-blur 120Hz selection highlight using `StudyDesign.accent` (fixes electric-blue vs slate-blue clash).
struct StudyOSGlassSelectionModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var isSelected: Bool
    var cornerRadius: CGFloat = StudyDesign.controlRadius

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let accent = StudyDesign.accent(colorScheme)
        content
            .background {
                if isSelected {
                    shape
                        .fill(accent.opacity(colorScheme == .dark ? 0.20 : 0.11))
                        .overlay(
                            shape.strokeBorder(
                                accent.opacity(colorScheme == .dark ? 0.36 : 0.22),
                                lineWidth: StudyDesign.hairlineWidth
                            )
                        )
                }
            }
    }
}

struct StudyOSGlassSheetStyleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(StudyOSGlassCanvasBackground())
            .presentationBackground(StudyDesign.paperSurface(colorScheme))
            .presentationCornerRadius(StudyDesign.panelRadius)
            .toolbarBackground(StudyDesign.elevatedSurface(colorScheme), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

extension View {
    func studyOSGlassCapsule(prominent: Bool = false, tint: Color? = nil) -> some View {
        modifier(StudyOSGlassCapsuleModifier(prominent: prominent, tint: tint))
    }

    func studyOSGlassCard(
        cornerRadius: CGFloat = StudyOSGlassMetrics.cardRadius,
        prominent: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(StudyOSGlassCardModifier(cornerRadius: cornerRadius, prominent: prominent, tint: tint))
    }

    func studyOSGlassSelection(isSelected: Bool, cornerRadius: CGFloat = StudyOSGlassMetrics.chipRadius) -> some View {
        modifier(StudyOSGlassSelectionModifier(isSelected: isSelected, cornerRadius: cornerRadius))
    }

    func studyOSGlassSheetStyle() -> some View {
        modifier(StudyOSGlassSheetStyleModifier())
    }

    func studyOSTabPill(isActive: Bool) -> some View {
        modifier(StudyOSFloatingTabPillModifier(isActive: isActive))
    }
}

struct StudyOSFloatingTabPillModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let isActive: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
        content
            .background {
                if isActive {
                    shape.fill(StudyDesign.elevatedSurface(colorScheme))
                } else {
                    shape.fill(StudyDesign.mutedFill(colorScheme))
                }
            }
            .overlay {
                shape.strokeBorder(
                    isActive ? StudyDesign.hairline(colorScheme) : Color.clear,
                    lineWidth: StudyDesign.hairlineWidth
                )
            }
    }
}

/// Top-center floating capsule HUD for live sync progress and completion timing.
struct StudyOSSyncHUD: View {
    @Environment(\.colorScheme) private var colorScheme
    let isSyncing: Bool
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if isSyncing {
                ProgressView()
                    .controlSize(.small)
                    .tint(StudyDesign.accent(colorScheme))
            } else {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isError ? StudyDesign.danger : StudyDesign.success)
            }

            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if !isSyncing {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭同步提示")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .studyOSGlassCapsule(
            prominent: true,
            tint: isError ? StudyDesign.danger : (isSyncing ? StudyDesign.accent(colorScheme) : StudyDesign.success)
        )
        .padding(.horizontal, 20)
    }
}

// MARK: - StudyOS Unified Controls

/// Compact icon button with a 36pt default visual chip and enforced >=44x44pt touch target.
struct StudyIconButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    let systemImage: String
    var isActive: Bool = false
    var isDestructive: Bool = false
    var activeColor: Color? = nil
    var accessibilityLabel: String
    var size: CGFloat = 36
    var action: () -> Void

    private var resolvedTint: Color {
        if isDestructive {
            return StudyDesign.danger
        }
        return activeColor ?? StudyDesign.accent(colorScheme)
    }

    private var foregroundColor: Color {
        if !isEnabled {
            return Color.secondary.opacity(0.45)
        }
        if isActive {
            return resolvedTint
        }
        if isDestructive {
            return StudyDesign.danger
        }
        return Color.primary.opacity(0.84)
    }

    private var fillColor: Color {
        guard isActive else { return .clear }
        return resolvedTint.opacity(colorScheme == .dark ? 0.24 : 0.14)
    }

    private var strokeColor: Color {
        guard isActive else { return .clear }
        return resolvedTint.opacity(colorScheme == .dark ? 0.44 : 0.28)
    }

    private var hitSize: CGFloat {
        max(size, StudyDesign.minTapTarget)
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(fillColor)
                    .overlay(
                        Circle()
                            .strokeBorder(strokeColor, lineWidth: StudyDesign.hairlineWidth)
                    )
                    .frame(width: size, height: size)

                Image(systemName: systemImage)
                    .font(.system(size: max(14, size * 0.43), weight: isActive ? .semibold : .medium))
                    .foregroundStyle(foregroundColor)
            }
            .frame(minWidth: hitSize, minHeight: hitSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .animation(.easeOut(duration: 0.16), value: isActive)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Animated sliding-pill segmented switcher with >=44pt touch height.
struct StudySegmentedPill<Item: Identifiable & Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pillNamespace

    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    var systemImage: ((Item) -> String)? = nil
    var compact: Bool = false

    var body: some View {
        let innerHeight: CGFloat = compact ? 26 : StudyDesign.minTapTarget - 6
        let horizontalPadding: CGFloat = compact ? StudyDesign.spacingS + 2 : StudyDesign.spacingM

        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = selection == item
                Button {
                    guard selection != item else { return }
                    if reduceMotion {
                        selection = item
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            selection = item
                        }
                    }
                } label: {
                    HStack(spacing: compact ? 4 : 5) {
                        if let iconName = systemImage?(item) {
                            Image(systemName: iconName)
                                .font(.caption.weight(.semibold))
                        }
                        Text(title(item))
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .padding(.horizontal, horizontalPadding)
                    .frame(maxWidth: .infinity, minHeight: innerHeight, maxHeight: compact ? innerHeight : nil)
                    .background {
                        if isSelected {
                            Capsule(style: .continuous)
                                .fill(StudyDesign.elevatedSurface(colorScheme))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                                )
                                .shadow(
                                    color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08),
                                    radius: 4,
                                    x: 0,
                                    y: 1
                                )
                                .matchedGeometryEffect(id: item.id, in: pillNamespace)
                        }
                    }
                    .frame(minHeight: StudyDesign.minTapTarget)
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, compact ? 2 : 3)
        .background {
            Capsule(style: .continuous)
                .fill(StudyDesign.mutedFill(colorScheme))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(StudyDesign.hairline(colorScheme), lineWidth: StudyDesign.hairlineWidth)
                )
                .frame(height: compact ? 30 : nil)
        }
        .frame(height: compact ? 30 : nil)
    }
}

/// Minimal semantic status indicator dot for sync and document badges.
struct StudyStatusDot: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum State: Equatable {
        case idle
        case syncing
        case pending
        case updated
        case error
    }

    let state: State
    var size: CGFloat = 6

    @SwiftUI.State private var isPulsing = false

    private var color: Color {
        switch state {
        case .idle:
            return Color.secondary.opacity(0.38)
        case .syncing:
            return StudyDesign.accent(colorScheme)
        case .pending:
            return StudyDesign.warning
        case .updated:
            return StudyDesign.success
        case .error:
            return StudyDesign.danger
        }
    }

    private var statusLabel: String {
        switch state {
        case .idle: return "空闲"
        case .syncing: return "同步中"
        case .pending: return "待同步"
        case .updated: return "已更新"
        case .error: return "同步异常"
        }
    }

    var body: some View {
        ZStack {
            if state == .syncing && !reduceMotion {
                Circle()
                    .fill(color.opacity(0.35))
                    .frame(width: size, height: size)
                    .scaleEffect(isPulsing ? 2.1 : 1.0)
                    .opacity(isPulsing ? 0.0 : 0.7)
            }

            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .onAppear {
            updatePulseAnimation()
        }
        .onChange(of: state) { _, _ in
            updatePulseAnimation()
        }
        .accessibilityLabel(statusLabel)
    }

    private func updatePulseAnimation() {
        var nonAnimated = Transaction()
        nonAnimated.disablesAnimations = true
        withTransaction(nonAnimated) {
            isPulsing = false
        }
        guard state == .syncing && !reduceMotion else {
            return
        }
        withAnimation(.easeOut(duration: 1.05).repeatForever(autoreverses: false)) {
            isPulsing = true
        }
    }
}
