import SwiftUI

/// Unified Apple Liquid Glass + X iOS minimalist rounded design primitives for StudyOS.
/// Tuned for 120Hz iPadOS gestures: clean frosted materials for floating panels, sheets,
/// capsules, and toolbars with crisp hairline rims and generous >=44pt touch targets.
enum StudyOSGlassMetrics {
    static let panelRadius: CGFloat = 24
    static let cardRadius: CGFloat = 16
    static let rowRadius: CGFloat = 14
    static let chipRadius: CGFloat = 12
    static let tabRadius: CGFloat = 10
    static let barHorizontalPadding: CGFloat = 12
    static let barVerticalPadding: CGFloat = 7
    static let minTapTarget: CGFloat = 44
}

/// Frosted Liquid Glass backdrop for sheets, directories, settings, and sidebars.
struct StudyOSGlassCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.regularMaterial)

            LinearGradient(
                colors: colorScheme == .dark
                    ? [
                        Color.white.opacity(0.05),
                        Color.clear,
                        Color.black.opacity(0.14)
                    ]
                    : [
                        Color.white.opacity(0.45),
                        Color.white.opacity(0.16),
                        Color.accentColor.opacity(0.03)
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .ignoresSafeArea()
    }
}

/// Clean translucent rounded row/card surface for grouped List / Form rows over a glass backdrop.
struct StudyOSGlassListRowSurface: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: StudyOSGlassMetrics.rowRadius, style: .continuous)
            .fill(
                colorScheme == .dark
                    ? Color.white.opacity(0.07)
                    : Color.white.opacity(0.62)
            )
            .overlay(
                RoundedRectangle(cornerRadius: StudyOSGlassMetrics.rowRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.16), Color.white.opacity(0.05)]
                                : [Color.white.opacity(0.90), Color.black.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.6
                    )
            )
    }
}

struct StudyOSGlassCapsuleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var prominent: Bool = false
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shadowColor = colorScheme == .dark ? Color.black.opacity(0.26) : Color.black.opacity(0.06)

        content
            .background {
                Capsule(style: .continuous)
                    .fill(prominent ? .thinMaterial : .ultraThinMaterial)
                    .overlay {
                        if let tint {
                            Capsule(style: .continuous)
                                .fill(tint.opacity(colorScheme == .dark ? 0.16 : 0.10))
                        }
                    }
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.28), Color.white.opacity(0.09)]
                                : [Color.white.opacity(0.90), Color.black.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
            }
            .shadow(color: shadowColor, radius: prominent ? 8 : 4, x: 0, y: prominent ? 3 : 1)
    }
}

struct StudyOSGlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = StudyOSGlassMetrics.cardRadius
    var prominent: Bool = false
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let shadowColor = colorScheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.07)

        content
            .background {
                shape
                    .fill(prominent ? .regularMaterial : .thinMaterial)
                    .overlay {
                        if let tint {
                            shape.fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.08))
                        }
                    }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(0.24), Color.white.opacity(0.08)]
                            : [Color.white.opacity(0.88), Color.black.opacity(0.07)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            }
            .shadow(color: shadowColor, radius: prominent ? 10 : 5, x: 0, y: prominent ? 4 : 2)
    }
}

/// Zero-blur selection highlight for scrolling list rows (keeps sidebar scrolling at 120Hz).
struct StudyOSGlassSelectionModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var isSelected: Bool
    var cornerRadius: CGFloat = StudyOSGlassMetrics.chipRadius

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if isSelected {
                    shape
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.12))
                        .overlay(
                            shape.strokeBorder(
                                Color.accentColor.opacity(colorScheme == .dark ? 0.40 : 0.26),
                                lineWidth: 0.75
                            )
                        )
                }
            }
    }
}

/// Unified floating Liquid Glass style for every sheet, settings screen, and directory overlay.
struct StudyOSGlassSheetStyleModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(StudyOSGlassCanvasBackground())
            .presentationBackground(.regularMaterial)
            .presentationCornerRadius(StudyOSGlassMetrics.panelRadius)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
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

/// ReadOS-inspired desktop workspace tab pill with minimal Liquid Glass rim.
struct StudyOSFloatingTabPillModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let isActive: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: StudyOSGlassMetrics.tabRadius, style: .continuous)
        content
            .background {
                if isActive {
                    shape.fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.92))
                } else {
                    shape.fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.primary.opacity(0.04))
                }
            }
            .overlay {
                shape.strokeBorder(
                    isActive
                        ? (colorScheme == .dark ? Color.white.opacity(0.28) : Color.black.opacity(0.09))
                        : Color.clear,
                    lineWidth: 0.7
                )
            }
            .shadow(color: isActive ? Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06) : .clear, radius: 4, y: 1)
    }
}

/// Top-center floating Liquid Glass capsule HUD for live sync progress and completion timing.
struct StudyOSSyncHUD: View {
    let isSyncing: Bool
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if isSyncing {
                ProgressView()
                    .controlSize(.small)
                    .tint(.accentColor)
            } else {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isError ? Color.red : Color.green)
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
        .studyOSGlassCapsule(prominent: true, tint: isError ? .red : (isSyncing ? .accentColor : .green))
        .padding(.horizontal, 20)
    }
}

// MARK: - StudyOS v2.0 Unified Design System

/// Core spacing, radius, hairline, and academic color tokens for StudyOS v2.0.
enum StudyDesign {
    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 24

    static let panelRadius: CGFloat = 22
    static let cardRadius: CGFloat = 14
    static let controlRadius: CGFloat = 10
    static let hairlineWidth: CGFloat = 0.75
    static let minTapTarget: CGFloat = 44

    static let accentLight = Color(red: 0x25 / 255.0, green: 0x54 / 255.0, blue: 0x80 / 255.0)
    static let accentDark  = Color(red: 0x5B / 255.0, green: 0x9B / 255.0, blue: 0xD5 / 255.0)

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? accentDark : accentLight
    }

    static func paperSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x16 / 255.0, green: 0x17 / 255.0, blue: 0x1A / 255.0)
            : Color(red: 0xFC / 255.0, green: 0xFB / 255.0, blue: 0xF8 / 255.0)
    }

    static func elevatedSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0x1F / 255.0, green: 0x21 / 255.0, blue: 0x26 / 255.0)
            : Color.white
    }

    static func mutedFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.05)
    }

    static func hairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.14)
            : Color.black.opacity(0.10)
    }

    static let success = Color(red: 0x1F / 255.0, green: 0x6F / 255.0, blue: 0x4A / 255.0)
    static let warning = Color(red: 0x9A / 255.0, green: 0x5B / 255.0, blue: 0x13 / 255.0)
    static let danger  = Color(red: 0xB4 / 255.0, green: 0x23 / 255.0, blue: 0x18 / 255.0)
}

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
        guard state == .syncing && !reduceMotion else {
            isPulsing = false
            return
        }
        isPulsing = false
        withAnimation(.easeOut(duration: 1.05).repeatForever(autoreverses: false)) {
            isPulsing = true
        }
    }
}
