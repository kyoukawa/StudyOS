import SwiftUI

/// Compile-safe iPadOS 27 / Liquid Glass design primitives for StudyOS.
/// Runs cleanly on iOS 17.0+ and Xcode 16.x (`macos-15-intel` CI) using layered SwiftUI materials,
/// specular directional rim gradients, continuous squircle geometry, and soft ambient elevation.
enum StudyOSGlassMetrics {
    static let cardRadius: CGFloat = 18
    static let chipRadius: CGFloat = 12
    static let barHorizontalPadding: CGFloat = 12
    static let barVerticalPadding: CGFloat = 7
}

private struct GlassSpecularRim: View {
    @Environment(\.colorScheme) private var colorScheme
    var lineWidth: CGFloat = 0.75

    var body: some View {
        LinearGradient(
            colors: colorScheme == .dark
                ? [
                    Color.white.opacity(0.28),
                    Color.white.opacity(0.08),
                    Color.white.opacity(0.04),
                    Color.white.opacity(0.14)
                ]
                : [
                    Color.white.opacity(0.85),
                    Color.white.opacity(0.32),
                    Color.black.opacity(0.06),
                    Color.white.opacity(0.45)
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

struct StudyOSGlassCapsuleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var prominent: Bool = false
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let baseShadow = colorScheme == .dark ? Color.black.opacity(0.38) : Color.black.opacity(0.10)
        let contactShadow = colorScheme == .dark ? Color.black.opacity(0.24) : Color.black.opacity(0.05)

        content
            .background {
                ZStack {
                    Capsule(style: .continuous)
                        .fill(prominent ? .thinMaterial : .ultraThinMaterial)
                    if let tint {
                        Capsule(style: .continuous)
                            .fill(tint.opacity(colorScheme == .dark ? 0.16 : 0.10))
                    }
                    // Subtle inner top sheen
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.10 : 0.34),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                }
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.30), Color.white.opacity(0.07), Color.white.opacity(0.14)]
                                : [Color.white.opacity(0.90), Color.black.opacity(0.08), Color.white.opacity(0.45)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
            }
            .shadow(color: baseShadow, radius: prominent ? 14 : 10, x: 0, y: prominent ? 6 : 4)
            .shadow(color: contactShadow, radius: 2, x: 0, y: 1)
    }
}

struct StudyOSGlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = StudyOSGlassMetrics.cardRadius
    var prominent: Bool = false
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let baseShadow = colorScheme == .dark ? Color.black.opacity(0.34) : Color.black.opacity(0.09)
        let contactShadow = colorScheme == .dark ? Color.black.opacity(0.20) : Color.black.opacity(0.04)

        content
            .background {
                ZStack {
                    shape.fill(prominent ? .thinMaterial : .ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.08))
                    }
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.09 : 0.28),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(0.26), Color.white.opacity(0.06), Color.white.opacity(0.12)]
                            : [Color.white.opacity(0.85), Color.black.opacity(0.07), Color.white.opacity(0.40)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            }
            .shadow(color: baseShadow, radius: prominent ? 16 : 10, x: 0, y: prominent ? 6 : 3)
            .shadow(color: contactShadow, radius: 2, x: 0, y: 1)
    }
}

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
                        .fill(.ultraThinMaterial)
                        .overlay(
                            shape.fill(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12))
                        )
                        .overlay(
                            shape.strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.75)
                        )
                }
            }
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
                        .frame(width: 18, height: 18)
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
