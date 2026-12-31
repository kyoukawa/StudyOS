import Combine
import CoreGraphics
import Foundation
import PDFKit
import SwiftUI
import UIKit

/// Three-tier warm eye-care tint presets (plus `.off`) applied via `.multiply` blend mode
/// on the PDF paper surface so black text stays crisp while white paper softens comfortably.
enum EInkWarmTintTier: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case paper = "paper"
    case sunset = "sunset"
    case amber = "amber"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .off: return "关闭"
        case .paper: return "Paper"
        case .sunset: return "Sunset"
        case .amber: return "Amber"
        }
    }

    /// Multiply tint color in sRGB space. Because `.multiply` multiplies `(R, G, B)` against white paper
    /// `(1, 1, 1)` while preserving black ink `(0, 0, 0)`, these values stay calm and readable.
    var multiplyComponents: (r: CGFloat, g: CGFloat, b: CGFloat, alpha: CGFloat) {
        switch self {
        case .off:
            return (1.0, 1.0, 1.0, 0.0)
        case .paper:
            return (0.965, 0.941, 0.886, 0.85)
        case .sunset:
            return (0.961, 0.878, 0.765, 0.88)
        case .amber:
            return (0.945, 0.808, 0.588, 0.92)
        }
    }

    var cgColor: CGColor {
        let c = multiplyComponents
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.alpha)
    }

    var swatchColor: Color {
        switch self {
        case .off:
            return Color.white
        case .paper:
            return Color(red: 0.965, green: 0.941, blue: 0.886)
        case .sunset:
            return Color(red: 0.961, green: 0.878, blue: 0.765)
        case .amber:
            return Color(red: 0.945, green: 0.808, blue: 0.588)
        }
    }
}

/// Persistent user configuration for StudyOS E-Ink paper reading mode.
struct StudyEInkConfig: Codable, Equatable, Hashable, Sendable {
    var isEnabled: Bool
    /// PDF base-layer saturation (`0.0` = full grayscale, `0.3` = muted e-ink color, `1.0` = original color).
    /// `InkEngine` handwriting strokes remain in 100% original color at all saturation levels.
    var pdfSaturation: Double
    var warmTier: EInkWarmTintTier
    /// Automatically warms the eye-care tier in dark mode or nighttime hours (20:00–07:00).
    var autoNightSwitch: Bool
    var paperGrainEnabled: Bool
    /// Tileable monochrome paper-grain opacity clamped to `0.03...0.05` (3%–5%).
    var paperGrainOpacity: Double

    static let `default` = StudyEInkConfig(
        isEnabled: false,
        pdfSaturation: 0.0,
        warmTier: .paper,
        autoNightSwitch: false,
        paperGrainEnabled: true,
        paperGrainOpacity: 0.04
    )

    init(
        isEnabled: Bool = false,
        pdfSaturation: Double = 0.0,
        warmTier: EInkWarmTintTier = .paper,
        autoNightSwitch: Bool = false,
        paperGrainEnabled: Bool = true,
        paperGrainOpacity: Double = 0.04
    ) {
        self.isEnabled = isEnabled
        self.pdfSaturation = Self.clampSaturation(pdfSaturation)
        self.warmTier = warmTier
        self.autoNightSwitch = autoNightSwitch
        self.paperGrainEnabled = paperGrainEnabled
        self.paperGrainOpacity = Self.clampGrainOpacity(paperGrainOpacity)
    }

    var effectivePDFSaturation: Double {
        isEnabled ? Self.clampSaturation(pdfSaturation) : 1.0
    }

    var effectiveGrainOpacity: Double {
        guard isEnabled && paperGrainEnabled else { return 0.0 }
        return Self.clampGrainOpacity(paperGrainOpacity)
    }

    func resolvedWarmTier(
        isDarkMode: Bool,
        hour: Int = Calendar.current.component(.hour, from: Date())
    ) -> EInkWarmTintTier {
        guard isEnabled else { return .off }
        if autoNightSwitch && (isDarkMode || hour >= 20 || hour < 7) {
            switch warmTier {
            case .off, .paper:
                return .sunset
            case .sunset, .amber:
                return .amber
            }
        }
        return warmTier
    }

    static func clampSaturation(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(1.0, max(0.0, value))
    }

    static func clampGrainOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 0.04 }
        return min(0.05, max(0.03, value))
    }
}

/// Thread-safe snapshot bridge read by `StudyEInkPDFPage.draw(with:to:)` on PDFKit's tile threads.
final class StudyEInkRenderState: @unchecked Sendable {
    static let shared = StudyEInkRenderState()

    private static let exportBypassThreadKey = "studyos.eink.exportBypass"
    private let lock = NSLock()
    private var _config: StudyEInkConfig = .default
    private var _isDarkMode: Bool = false

    func update(config: StudyEInkConfig, isDarkMode: Bool? = nil) {
        lock.lock()
        _config = config
        if let isDarkMode {
            _isDarkMode = isDarkMode
        }
        lock.unlock()
    }

    func updateDarkMode(_ isDarkMode: Bool) {
        lock.lock()
        _isDarkMode = isDarkMode
        lock.unlock()
    }

    func snapshot() -> (config: StudyEInkConfig, isDarkMode: Bool) {
        lock.lock()
        let copy = (_config, _isDarkMode)
        lock.unlock()
        return copy
    }

    static var isCurrentThreadExportBypassed: Bool {
        (Thread.current.threadDictionary[exportBypassThreadKey] as? Bool) == true
    }

    /// Ensures vector PDF exports and clean page snapshots never include e-ink desaturation,
    /// warm eye-care tints, or paper-grain overlays even if called concurrently while reading.
    static func withExportBypass<T>(_ body: () throws -> T) rethrows -> T {
        let dict = Thread.current.threadDictionary
        let previous = dict[exportBypassThreadKey]
        dict[exportBypassThreadKey] = true
        defer {
            if let previous {
                dict[exportBypassThreadKey] = previous
            } else {
                dict.removeObject(forKey: exportBypassThreadKey)
            }
        }
        return try body()
    }
}

/// Procedural, seamless 128×128 monochrome paper-grain tile generated once and cached in memory.
enum StudyEInkPaperGrainTexture {
    static let tileSize: Int = 128

    static let sharedImage: CGImage? = makeTileableGrainImage(size: tileSize)

    private static func makeTileableGrainImage(size: Int) -> CGImage? {
        let count = size * size
        var pixels = [UInt8](repeating: 255, count: count)
        // Deterministic xorshift64 PRNG producing soft monochrome fiber grain
        var state: UInt64 = 0x5EED_CAFE_1234_9876
        for y in 0..<size {
            // Subtle horizontal paper-fiber wave combined with fine per-pixel tooth
            let fiberBias = Int(((sin(Double(y) * 0.45) + 1.0) * 14.0).rounded())
            for x in 0..<size {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                let noise = Int(state & 0xFF)
                // Range ~90...255 so multiply blend at 3%-5% creates authentic subtle paper tooth.
                let value = max(80, min(255, 110 + (noise * 130) / 255 + fiberBias))
                pixels[y * size + x] = UInt8(value)
            }
        }

        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: size,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

/// Custom `PDFPage` subclass that applies public CoreGraphics `.saturation` desaturation,
/// `.multiply` warm eye-care tint, and subtle 3%–5% paper grain exclusively to the PDF base layer,
/// keeping `StudyOSPageOverlayView` (`InkEngine`) strokes in 100% original color and skipping all
/// visual overlays during vector PDF export.
final class StudyEInkPDFPage: PDFPage {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)

        guard !StudyEInkRenderState.isCurrentThreadExportBypassed else { return }
        let (config, isDarkMode) = StudyEInkRenderState.shared.snapshot()
        guard config.isEnabled else { return }

        let pageBounds = bounds(for: box)
        Self.applyEInkEffects(
            to: context,
            bounds: pageBounds,
            config: config,
            isDarkMode: isDarkMode
        )
    }

    static func applyEInkEffects(
        to context: CGContext,
        bounds: CGRect,
        config: StudyEInkConfig,
        isDarkMode: Bool,
        hour: Int = Calendar.current.component(.hour, from: Date())
    ) {
        guard config.isEnabled, bounds.width > 0.5, bounds.height > 0.5 else { return }

        // 1. PDF base-layer desaturation via public CoreGraphics `.saturation` blend mode.
        let saturation = config.effectivePDFSaturation
        if saturation < 0.999 {
            let desatAlpha = CGFloat(1.0 - saturation)
            context.saveGState()
            context.clip(to: bounds)
            context.setBlendMode(.saturation)
            context.setFillColor(CGColor(gray: 0.5, alpha: desatAlpha))
            context.fill(bounds)
            context.restoreGState()
        }

        // 2. Three-tier warm eye-care overlay (`Paper` / `Sunset` / `Amber`) via `.multiply`.
        let tier = config.resolvedWarmTier(isDarkMode: isDarkMode, hour: hour)
        if tier != .off {
            context.saveGState()
            context.clip(to: bounds)
            context.setBlendMode(.multiply)
            context.setFillColor(tier.cgColor)
            context.fill(bounds)
            context.restoreGState()
        }

        // 3. Lightweight tileable paper-grain texture (3%–5% opacity) via `.multiply`.
        let grainAlpha = config.effectiveGrainOpacity
        if grainAlpha > 0.001, let grainImage = StudyEInkPaperGrainTexture.sharedImage {
            context.saveGState()
            context.clip(to: bounds)
            context.setBlendMode(.multiply)
            context.setAlpha(CGFloat(grainAlpha))
            let tileRect = CGRect(
                x: bounds.origin.x,
                y: bounds.origin.y,
                width: CGFloat(StudyEInkPaperGrainTexture.tileSize),
                height: CGFloat(StudyEInkPaperGrainTexture.tileSize)
            )
            context.draw(grainImage, in: tileRect, byTiling: true)
            context.restoreGState()
        }
    }
}

/// Public `PDFDocumentDelegate` instructing PDFKit to instantiate `StudyEInkPDFPage` pages.
final class StudyEInkPDFDocumentDelegate: NSObject, PDFDocumentDelegate {
    func classForPage() -> AnyClass {
        StudyEInkPDFPage.self
    }
}

@MainActor
final class StudyEInkReadingStore: ObservableObject {
    static let shared = StudyEInkReadingStore()

    private static let storageKey = "studyos.eink.readingConfig.v1"
    private let userDefaults: UserDefaults

    @Published var config: StudyEInkConfig {
        didSet {
            persist()
            StudyEInkRenderState.shared.update(config: config)
        }
    }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        let loaded = Self.load(from: userDefaults)
        self.config = loaded
        StudyEInkRenderState.shared.update(config: loaded)
    }

    func updateDarkMode(_ isDarkMode: Bool) {
        let previous = StudyEInkRenderState.shared.snapshot().isDarkMode
        StudyEInkRenderState.shared.updateDarkMode(isDarkMode)
        if previous != isDarkMode && config.isEnabled && config.autoNightSwitch {
            config = config
        }
    }

    func setEnabled(_ enabled: Bool) {
        config.isEnabled = enabled
    }

    func setPDFSaturation(_ value: Double) {
        config.pdfSaturation = StudyEInkConfig.clampSaturation(value)
    }

    func setWarmTier(_ tier: EInkWarmTintTier) {
        config.warmTier = tier
    }

    func setAutoNightSwitch(_ enabled: Bool) {
        config.autoNightSwitch = enabled
    }

    func setPaperGrainEnabled(_ enabled: Bool) {
        config.paperGrainEnabled = enabled
    }

    func setPaperGrainOpacity(_ opacity: Double) {
        config.paperGrainOpacity = StudyEInkConfig.clampGrainOpacity(opacity)
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(config) else { return }
        userDefaults.set(data, forKey: Self.storageKey)
    }

    private static func load(from defaults: UserDefaults) -> StudyEInkConfig {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(StudyEInkConfig.self, from: data) else {
            return .default
        }
        return StudyEInkConfig(
            isEnabled: decoded.isEnabled,
            pdfSaturation: decoded.pdfSaturation,
            warmTier: decoded.warmTier,
            autoNightSwitch: decoded.autoNightSwitch,
            paperGrainEnabled: decoded.paperGrainEnabled,
            paperGrainOpacity: decoded.paperGrainOpacity
        )
    }
}

/// Compact popover for controlling E-Ink PDF desaturation, warm eye-care tiers, and paper grain.
struct EInkReadingPopover: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var store: StudyEInkReadingStore

    var body: some View {
        let accent = StudyDesign.accent(colorScheme)
        let cfg = store.config

        VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            HStack {
                Label("纸感护眼阅读", systemImage: "book.pages")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { store.config.isEnabled },
                    set: { store.setEnabled($0) }
                ))
                .labelsHidden()
                .tint(accent)
            }

            VStack(alignment: .leading, spacing: StudyDesign.spacingXS) {
                HStack {
                    Text("PDF 色彩饱和度")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((cfg.pdfSaturation * 100.0).rounded()))%")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.primary)
                }

                Slider(
                    value: Binding(
                        get: { store.config.pdfSaturation },
                        set: { store.setPDFSaturation($0) }
                    ),
                    in: 0.0...1.0,
                    step: 0.05
                )
                .tint(accent)

                HStack(spacing: 6) {
                    saturationQuickChip(title: "纯灰 0%", value: 0.0, current: cfg.pdfSaturation, accent: accent)
                    saturationQuickChip(title: "淡彩 30%", value: 0.30, current: cfg.pdfSaturation, accent: accent)
                    saturationQuickChip(title: "原色 100%", value: 1.0, current: cfg.pdfSaturation, accent: accent)
                }

                Text("仅作用于 PDF 底图，手写笔迹始终保持原色。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .disabled(!cfg.isEnabled)
            .opacity(cfg.isEnabled ? 1.0 : 0.45)

            Divider()

            VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
                Text("暖色护眼档位")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    ForEach(EInkWarmTintTier.allCases) { tier in
                        let selected = cfg.warmTier == tier
                        Button {
                            store.setWarmTier(tier)
                        } label: {
                            VStack(spacing: 4) {
                                Circle()
                                    .fill(tier.swatchColor)
                                    .frame(width: 18, height: 18)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                selected ? accent : StudyDesign.hairline(colorScheme),
                                                lineWidth: selected ? 2.0 : StudyDesign.hairlineWidth
                                            )
                                    )
                                Text(tier.displayTitle)
                                    .font(.caption2.weight(selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? accent : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                    .fill(selected ? accent.opacity(0.12) : StudyDesign.mutedFill(colorScheme))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Toggle(isOn: Binding(
                    get: { store.config.autoNightSwitch },
                    set: { store.setAutoNightSwitch($0) }
                )) {
                    Text("夜间自动加强暖色")
                        .font(.caption)
                }
                .tint(accent)
            }
            .disabled(!cfg.isEnabled)
            .opacity(cfg.isEnabled ? 1.0 : 0.45)

            Divider()

            VStack(alignment: .leading, spacing: StudyDesign.spacingXS) {
                Toggle(isOn: Binding(
                    get: { store.config.paperGrainEnabled },
                    set: { store.setPaperGrainEnabled($0) }
                )) {
                    HStack {
                        Text("纸张微纹理")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text("\(Int((cfg.paperGrainOpacity * 100.0).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(accent)

                if cfg.paperGrainEnabled {
                    Slider(
                        value: Binding(
                            get: { store.config.paperGrainOpacity },
                            set: { store.setPaperGrainOpacity($0) }
                        ),
                        in: 0.03...0.05,
                        step: 0.005
                    )
                    .tint(accent)
                }

                Text("导出矢量 PDF 时自动跳过护眼滤镜与纸张纹理。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .disabled(!cfg.isEnabled)
            .opacity(cfg.isEnabled ? 1.0 : 0.45)
        }
        .padding(StudyDesign.spacingL)
        .frame(width: 296)
    }

    private func saturationQuickChip(
        title: String,
        value: Double,
        current: Double,
        accent: Color
    ) -> some View {
        let isSelected = abs(current - value) < 0.025
        return Button {
            store.setPDFSaturation(value)
        } label: {
            Text(title)
                .font(.caption2.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? accent : .secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? accent.opacity(0.14) : StudyDesign.mutedFill(colorScheme))
                )
        }
        .buttonStyle(.plain)
    }
}
