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
        let shadowColor = colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.08)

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
            .shadow(color: shadowColor, radius: prominent ? 12 : 6, x: 0, y: prominent ? 5 : 2)
    }
}

struct StudyOSGlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = StudyOSGlassMetrics.cardRadius
    var prominent: Bool = false
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let shadowColor = colorScheme == .dark ? Color.black.opacity(0.34) : Color.black.opacity(0.10)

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
            .shadow(color: shadowColor, radius: prominent ? 18 : 8, x: 0, y: prominent ? 8 : 3)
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
