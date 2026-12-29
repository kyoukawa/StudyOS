import SwiftUI

/// Compile-safe Liquid Glass design primitives for StudyOS.
/// Tuned for 120Hz iPadOS gestures: blur materials are reserved strictly for small
/// floating capsules/toolbars, never full-screen backgrounds or scrolling list rows.
enum StudyOSGlassMetrics {
    static let cardRadius: CGFloat = 18
    static let chipRadius: CGFloat = 12
    static let barHorizontalPadding: CGFloat = 12
    static let barVerticalPadding: CGFloat = 7
}

/// Lightweight ambient backdrop for sidebars, drawers, sheets, and empty canvases.
/// Uses an opaque/tinted system background gradient instead of full-screen blur sampling
/// so scrolling, zooming, and Apple Pencil inking stay locked at 120Hz.
struct StudyOSGlassCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)

            LinearGradient(
                colors: colorScheme == .dark
                    ? [
                        Color.white.opacity(0.03),
                        Color.clear,
                        Color.black.opacity(0.10)
                    ]
                    : [
                        Color.white.opacity(0.55),
                        Color.clear,
                        Color.accentColor.opacity(0.03)
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .ignoresSafeArea()
    }
}

/// Clean translucent card surface for grouped List / Form rows over a canvas.
struct StudyOSGlassListRowSurface: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(
                colorScheme == .dark
                    ? Color(.secondarySystemGroupedBackground)
                    : Color.white.opacity(0.92)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark
                            ? Color.white.opacity(0.08)
                            : Color.black.opacity(0.05),
                        lineWidth: 0.5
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
                                ? [Color.white.opacity(0.26), Color.white.opacity(0.08)]
                                : [Color.white.opacity(0.85), Color.black.opacity(0.07)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
            }
            .shadow(color: shadowColor, radius: prominent ? 10 : 6, x: 0, y: prominent ? 4 : 2)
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
                    .fill(prominent ? .thinMaterial : .ultraThinMaterial)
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
                            ? [Color.white.opacity(0.22), Color.white.opacity(0.07)]
                            : [Color.white.opacity(0.82), Color.black.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            }
            .shadow(color: shadowColor, radius: prominent ? 10 : 6, x: 0, y: prominent ? 4 : 2)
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
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.13))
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

struct StudyOSGlassSheetStyleModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(StudyOSGlassCanvasBackground())
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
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
