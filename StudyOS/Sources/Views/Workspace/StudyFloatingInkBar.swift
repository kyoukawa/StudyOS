import SwiftUI

struct StudyPenPreset: Identifiable, Codable, Equatable, Sendable {
    var id: Int // 0, 1, 2
    var name: String
    var brush: StudyBrushKind
    var color: StudyColorRGBA
    var width: CGFloat
}

@MainActor
final class StudyInkToolStore: ObservableObject {
    static let shared = StudyInkToolStore()

    static let penWidthRange: ClosedRange<CGFloat> = 0.8...12.0
    static let shapeWidthRange: ClosedRange<CGFloat> = 1.0...10.0
    static let markerWidthRange: ClosedRange<CGFloat> = 6.0...32.0
    static let eraserRadiusRange: ClosedRange<CGFloat> = 6.0...36.0
    static let markerSlotIndex = 3

    static let defaultPenPresets: [StudyPenPreset] = [
        StudyPenPreset(id: 0, name: "墨黑", brush: .fountain, color: .black, width: 2.2),
        StudyPenPreset(id: 1, name: "朱红", brush: .ballpoint, color: .red, width: 2.0),
        StudyPenPreset(id: 2, name: "藏蓝", brush: .fountain, color: .blue, width: 2.4)
    ]

    static let academicPenColors: [(name: String, color: StudyColorRGBA)] = [
        ("墨黑", .black),
        ("石墨", StudyColorRGBA(r: 0.34, g: 0.37, b: 0.42, a: 1.0)),
        ("朱红", .red),
        ("藏蓝", .blue),
        ("松绿", StudyColorRGBA(r: 0.12, g: 0.44, b: 0.29, a: 1.0)),
        ("琥珀", StudyColorRGBA(r: 0.68, g: 0.39, b: 0.08, a: 1.0)),
        ("靛紫", StudyColorRGBA(r: 0.36, g: 0.23, b: 0.58, a: 1.0)),
        ("湖青", StudyColorRGBA(r: 0.09, g: 0.45, b: 0.52, a: 1.0))
    ]

    static let highlighterColors: [(name: String, color: StudyColorRGBA)] = [
        ("荧光黄", .yellowMarker),
        ("薄荷绿", StudyColorRGBA(r: 0.42, g: 0.84, b: 0.56, a: 0.42)),
        ("珊瑚粉", StudyColorRGBA(r: 0.96, g: 0.56, b: 0.62, a: 0.42)),
        ("天青蓝", StudyColorRGBA(r: 0.46, g: 0.76, b: 0.96, a: 0.42))
    ]

    private enum Keys {
        static let penPresets = "studyos.ink.penPresets.v2"
        static let markerColor = "studyos.ink.markerColor.v2"
        static let markerWidth = "studyos.ink.markerWidth.v2"
        static let eraserMode = "studyos.ink.eraserMode.v2"
        static let eraserRadius = "studyos.ink.eraserRadius.v2"
        static let fountainPenTuning = "studyos.ink.fountainPenTuning.v1"
        static let shapeKind = "studyos.ink.shapeKind.v1"
        static let shapeColor = "studyos.ink.shapeColor.v1"
        static let shapeWidth = "studyos.ink.shapeWidth.v1"
    }

    @Published var activeTool: StudyActiveTool
    @Published var activeSlotIndex: Int?
    @Published var penPresets: [StudyPenPreset]
    @Published var markerColor: StudyColorRGBA
    @Published var markerWidth: CGFloat
    @Published var eraserMode: StudyEraserMode
    @Published var eraserRadius: CGFloat
    @Published var fountainPenTuning: StudyFountainPenTuning
    @Published var shapeKind: StudyVectorShapeKind
    @Published var shapeColor: StudyColorRGBA
    @Published var shapeWidth: CGFloat
    @Published var canUndo: Bool = false
    @Published var canRedo: Bool = false

    private let userDefaults: UserDefaults
    private var lastDrawingSlotIndex: Int = 0

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        let loadedPresets = Self.loadPenPresets(from: userDefaults)
        let loadedMarkerColor = Self.loadMarkerColor(from: userDefaults)
        let loadedMarkerWidth = Self.loadClampedCGFloat(
            key: Keys.markerWidth,
            defaultValue: 14.0,
            range: Self.markerWidthRange,
            from: userDefaults
        )
        let loadedEraserMode = Self.loadEraserMode(from: userDefaults)
        let loadedEraserRadius = Self.loadClampedCGFloat(
            key: Keys.eraserRadius,
            defaultValue: 14.0,
            range: Self.eraserRadiusRange,
            from: userDefaults
        )
        let loadedFountainTuning = Self.loadFountainPenTuning(from: userDefaults)
        let loadedShapeKind = Self.loadShapeKind(from: userDefaults)
        let loadedShapeColor = Self.loadShapeColor(from: userDefaults)
        let loadedShapeWidth = Self.loadClampedCGFloat(
            key: Keys.shapeWidth,
            defaultValue: 2.2,
            range: Self.shapeWidthRange,
            from: userDefaults
        )

        self.penPresets = loadedPresets
        self.markerColor = loadedMarkerColor
        self.markerWidth = loadedMarkerWidth
        self.eraserMode = loadedEraserMode
        self.eraserRadius = loadedEraserRadius
        self.fountainPenTuning = loadedFountainTuning
        self.shapeKind = loadedShapeKind
        self.shapeColor = loadedShapeColor
        self.shapeWidth = loadedShapeWidth
        self.activeSlotIndex = 0

        let firstPreset = loadedPresets[0]
        self.activeTool = .pen(
            brush: firstPreset.brush,
            colorRGBA: firstPreset.color,
            width: firstPreset.width
        )
    }

    var isEraserActive: Bool {
        if case .eraser = activeTool { return true }
        return false
    }

    var isLassoActive: Bool {
        if case .lasso = activeTool { return true }
        return false
    }

    var isShapeActive: Bool {
        if case .shape = activeTool { return true }
        return false
    }

    func selectPenSlot(_ index: Int) {
        guard penPresets.indices.contains(index) else { return }
        let preset = penPresets[index]
        activeSlotIndex = index
        lastDrawingSlotIndex = index
        activeTool = .pen(brush: preset.brush, colorRGBA: preset.color, width: preset.width)
    }

    func updatePenSlot(
        _ index: Int,
        brush: StudyBrushKind? = nil,
        color: StudyColorRGBA? = nil,
        width: CGFloat? = nil
    ) {
        guard penPresets.indices.contains(index) else { return }
        var updated = penPresets[index]
        if let brush { updated.brush = brush }
        if let color { updated.color = color }
        if let width { updated.width = Self.clamp(width, to: Self.penWidthRange) }
        penPresets[index] = updated
        persistPenPresets()

        if activeSlotIndex == index {
            activeTool = .pen(brush: updated.brush, colorRGBA: updated.color, width: updated.width)
        }
    }

    func setFountainStabilization(_ value: Double) {
        var updated = fountainPenTuning
        updated.stabilization = StudyFountainPenTuning.clamp01(value)
        fountainPenTuning = updated
        persistFountainPenTuning()
    }

    func setFountainTipSharpness(_ value: Double) {
        var updated = fountainPenTuning
        updated.tipSharpness = StudyFountainPenTuning.clamp01(value)
        fountainPenTuning = updated
        persistFountainPenTuning()
    }

    func setFountainPressureSensitivity(_ value: Double) {
        var updated = fountainPenTuning
        updated.pressureSensitivity = StudyFountainPenTuning.clamp01(value)
        fountainPenTuning = updated
        persistFountainPenTuning()
    }

    func setFountainNibFlatness(_ flatness: StudyNibFlatness) {
        var updated = fountainPenTuning
        updated.nibFlatness = flatness
        fountainPenTuning = updated
        persistFountainPenTuning()
    }

    func selectMarker(color: StudyColorRGBA? = nil, width: CGFloat? = nil) {
        var didUpdateMarkerPrefs = false
        if let color {
            var normalized = color
            if normalized.a >= 0.99 { normalized.a = 0.42 }
            markerColor = normalized
            persistMarkerColor()
            didUpdateMarkerPrefs = true
        }
        if let width {
            markerWidth = Self.clamp(width, to: Self.markerWidthRange)
            userDefaults.set(Double(markerWidth), forKey: Keys.markerWidth)
            didUpdateMarkerPrefs = true
        }
        if !didUpdateMarkerPrefs {
            markerWidth = Self.clamp(markerWidth, to: Self.markerWidthRange)
        }
        activeSlotIndex = Self.markerSlotIndex
        lastDrawingSlotIndex = Self.markerSlotIndex
        activeTool = .pen(brush: .marker, colorRGBA: markerColor, width: markerWidth)
    }

    func toggleEraser() {
        if isEraserActive {
            restoreLastDrawingSlot()
        } else {
            activeSlotIndex = nil
            activeTool = .eraser(mode: eraserMode, radius: eraserRadius)
        }
    }

    func setEraserMode(_ mode: StudyEraserMode) {
        eraserMode = mode
        userDefaults.set(mode.rawValue, forKey: Keys.eraserMode)
        if isEraserActive {
            activeTool = .eraser(mode: eraserMode, radius: eraserRadius)
        }
    }

    func setEraserRadius(_ radius: CGFloat) {
        eraserRadius = Self.clamp(radius, to: Self.eraserRadiusRange)
        userDefaults.set(Double(eraserRadius), forKey: Keys.eraserRadius)
        if isEraserActive {
            activeTool = .eraser(mode: eraserMode, radius: eraserRadius)
        }
    }

    func toggleLasso() {
        if isLassoActive {
            restoreLastDrawingSlot()
        } else {
            activeSlotIndex = nil
            activeTool = .lasso
        }
    }

    func selectShape(
        kind: StudyVectorShapeKind? = nil,
        color: StudyColorRGBA? = nil,
        width: CGFloat? = nil
    ) {
        if let kind {
            shapeKind = kind
            userDefaults.set(kind.rawValue, forKey: Keys.shapeKind)
        }
        if let color {
            shapeColor = color
            persistShapeColor()
        }
        if let width {
            shapeWidth = Self.clamp(width, to: Self.shapeWidthRange)
            userDefaults.set(Double(shapeWidth), forKey: Keys.shapeWidth)
        }
        activeSlotIndex = nil
        activeTool = .shape(kind: shapeKind, colorRGBA: shapeColor, width: shapeWidth)
    }

    func toggleShape() {
        if isShapeActive {
            restoreLastDrawingSlot()
        } else {
            selectShape()
        }
    }

    func syncShapeStyleWithActivePen() {
        let presetIndex = penPresets.indices.contains(lastDrawingSlotIndex) ? lastDrawingSlotIndex : 0
        guard let preset = penPresets.indices.contains(presetIndex) ? penPresets[presetIndex] : penPresets.first else {
            return
        }
        selectShape(color: preset.color, width: preset.width)
    }

    func resetPresetsToDefault() {
        penPresets = Self.defaultPenPresets
        markerColor = .yellowMarker
        markerWidth = 14.0
        eraserMode = .partial
        eraserRadius = 14.0
        fountainPenTuning = .default
        shapeKind = .rectangle
        shapeColor = .black
        shapeWidth = 2.2
        lastDrawingSlotIndex = 0

        persistPenPresets()
        persistMarkerColor()
        persistFountainPenTuning()
        persistShapeColor()
        userDefaults.set(Double(markerWidth), forKey: Keys.markerWidth)
        userDefaults.set(eraserMode.rawValue, forKey: Keys.eraserMode)
        userDefaults.set(Double(eraserRadius), forKey: Keys.eraserRadius)
        userDefaults.set(shapeKind.rawValue, forKey: Keys.shapeKind)
        userDefaults.set(Double(shapeWidth), forKey: Keys.shapeWidth)

        selectPenSlot(0)
    }

    func togglePenEraserForPencilAction() {
        if isEraserActive {
            restoreLastDrawingSlot()
        } else {
            activeSlotIndex = nil
            activeTool = .eraser(mode: eraserMode, radius: eraserRadius)
        }
    }

    private func restoreLastDrawingSlot() {
        if lastDrawingSlotIndex == Self.markerSlotIndex {
            selectMarker()
        } else if penPresets.indices.contains(lastDrawingSlotIndex) {
            selectPenSlot(lastDrawingSlotIndex)
        } else {
            selectPenSlot(0)
        }
    }

    private func persistPenPresets() {
        guard let data = try? JSONEncoder().encode(penPresets) else { return }
        userDefaults.set(data, forKey: Keys.penPresets)
    }

    private func persistMarkerColor() {
        guard let data = try? JSONEncoder().encode(markerColor) else { return }
        userDefaults.set(data, forKey: Keys.markerColor)
    }

    private func persistFountainPenTuning() {
        guard let data = try? JSONEncoder().encode(fountainPenTuning) else { return }
        userDefaults.set(data, forKey: Keys.fountainPenTuning)
    }

    private func persistShapeColor() {
        guard let data = try? JSONEncoder().encode(shapeColor) else { return }
        userDefaults.set(data, forKey: Keys.shapeColor)
    }

    private static func loadFountainPenTuning(from defaults: UserDefaults) -> StudyFountainPenTuning {
        guard let data = defaults.data(forKey: Keys.fountainPenTuning),
              let decoded = try? JSONDecoder().decode(StudyFountainPenTuning.self, from: data) else {
            return .default
        }
        return StudyFountainPenTuning(
            tipSharpness: decoded.tipSharpness,
            pressureSensitivity: decoded.pressureSensitivity,
            nibFlatness: decoded.nibFlatness,
            stabilization: decoded.stabilization
        )
    }

    private static func loadPenPresets(from defaults: UserDefaults) -> [StudyPenPreset] {
        guard let data = defaults.data(forKey: Keys.penPresets),
              let decoded = try? JSONDecoder().decode([StudyPenPreset].self, from: data),
              decoded.count == 3 else {
            return defaultPenPresets
        }
        return decoded.enumerated().map { idx, preset in
            StudyPenPreset(
                id: idx,
                name: preset.name.isEmpty ? defaultPenPresets[idx].name : preset.name,
                brush: preset.brush == .marker ? defaultPenPresets[idx].brush : preset.brush,
                color: preset.color,
                width: clamp(preset.width, to: penWidthRange)
            )
        }
    }

    private static func loadMarkerColor(from defaults: UserDefaults) -> StudyColorRGBA {
        guard let data = defaults.data(forKey: Keys.markerColor),
              let decoded = try? JSONDecoder().decode(StudyColorRGBA.self, from: data) else {
            return .yellowMarker
        }
        return decoded
    }

    private static func loadShapeKind(from defaults: UserDefaults) -> StudyVectorShapeKind {
        guard let raw = defaults.string(forKey: Keys.shapeKind),
              let kind = StudyVectorShapeKind(rawValue: raw) else {
            return .rectangle
        }
        return kind
    }

    private static func loadShapeColor(from defaults: UserDefaults) -> StudyColorRGBA {
        guard let data = defaults.data(forKey: Keys.shapeColor),
              let decoded = try? JSONDecoder().decode(StudyColorRGBA.self, from: data) else {
            return .black
        }
        return decoded
    }

    private static func loadEraserMode(from defaults: UserDefaults) -> StudyEraserMode {
        guard let raw = defaults.string(forKey: Keys.eraserMode),
              let mode = StudyEraserMode(rawValue: raw) else {
            return .partial
        }
        return mode
    }

    private static func loadClampedCGFloat(
        key: String,
        defaultValue: CGFloat,
        range: ClosedRange<CGFloat>,
        from defaults: UserDefaults
    ) -> CGFloat {
        guard defaults.object(forKey: key) != nil else {
            return defaultValue
        }
        return clamp(CGFloat(defaults.double(forKey: key)), to: range)
    }

    private static func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

// MARK: - Ink Toolbar (Flat Embedded or Floating Liquid Glass)

struct StudyFloatingInkBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var toolStore: StudyInkToolStore
    var compact: Bool = false
    var embeddedInBar: Bool = false
    let onUndo: () -> Void
    let onRedo: () -> Void
    var onShowToast: ((String) -> Void)? = nil

    @State private var editingPenSlot: Int?
    @State private var showMarkerPopover = false
    @State private var showEraserPopover = false
    @State private var showShapePopover = false

    private var horizontalItemSpacing: CGFloat {
        compact ? 0 : (embeddedInBar ? 1 : 2)
    }

    private var chipVisualSize: CGFloat {
        if embeddedInBar {
            return compact ? 32 : 34
        }
        return compact ? 34 : 36
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            toolbarSurface(spacing: horizontalItemSpacing, showDividers: !compact, paddingH: compact ? 5 : 7)
            toolbarSurface(spacing: 0, showDividers: false, paddingH: 4)
            ScrollView(.horizontal, showsIndicators: false) {
                toolbarSurface(spacing: 0, showDividers: false, paddingH: 5)
            }
        }
    }

    @ViewBuilder
    private func toolbarSurface(spacing: CGFloat, showDividers: Bool, paddingH: CGFloat) -> some View {
        let row = HStack(spacing: spacing) {
            ForEach(toolStore.penPresets) { preset in
                penSlotButton(for: preset)
            }

            markerSlotButton

            if showDividers {
                toolbarDivider
            }

            shapeSlotButton

            eraserSlotButton

            StudyIconButton(
                systemImage: "lasso",
                isActive: toolStore.isLassoActive,
                accessibilityLabel: toolStore.isLassoActive ? "切回画笔" : "套索工具",
                size: chipVisualSize
            ) {
                let willActivate = !toolStore.isLassoActive
                toolStore.toggleLasso()
                if willActivate {
                    onShowToast?("已切换：套索")
                }
            }

            if showDividers {
                toolbarDivider
            }

            StudyIconButton(
                systemImage: "arrow.uturn.backward",
                accessibilityLabel: "撤销",
                size: chipVisualSize,
                action: onUndo
            )
            .disabled(!toolStore.canUndo)

            StudyIconButton(
                systemImage: "arrow.uturn.forward",
                accessibilityLabel: "重做",
                size: chipVisualSize,
                action: onRedo
            )
            .disabled(!toolStore.canRedo)
        }
        .padding(.horizontal, paddingH)
        .padding(.vertical, embeddedInBar ? 1 : 3)

        if embeddedInBar {
            row
        } else {
            row.studyOSGlassCapsule(prominent: true)
        }
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(StudyDesign.hairline(colorScheme))
            .frame(width: StudyDesign.hairlineWidth, height: 18)
            .padding(.horizontal, 3)
    }

    private func penSlotButton(for preset: StudyPenPreset) -> some View {
        let isActive = toolStore.activeSlotIndex == preset.id
        let swatchColor = Color(uiColor: preset.color.uiColor)
        let visualSize = chipVisualSize
        let dotSize = min(15.5, max(10.5, 9.5 + preset.width * 0.9))
        let isPresented = Binding<Bool>(
            get: { editingPenSlot == preset.id },
            set: { presented in
                if presented { editingPenSlot = preset.id }
                else if editingPenSlot == preset.id { editingPenSlot = nil }
            }
        )

        return Button {
            if isActive {
                editingPenSlot = preset.id
            } else {
                toolStore.selectPenSlot(preset.id)
                onShowToast?("已切换：\(preset.name)")
            }
        } label: {
            ZStack {
                Circle()
                    .fill(isActive ? swatchColor.opacity(colorScheme == .dark ? 0.20 : 0.12) : .clear)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isActive ? swatchColor.opacity(0.68) : .clear,
                                lineWidth: 1.25
                            )
                    )
                    .frame(width: visualSize, height: visualSize)

                Circle()
                    .fill(swatchColor)
                    .frame(width: dotSize, height: dotSize)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.30) : Color.black.opacity(0.16),
                                lineWidth: StudyDesign.hairlineWidth
                            )
                    )
            }
            .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.42).onEnded { _ in
                toolStore.selectPenSlot(preset.id)
                editingPenSlot = preset.id
            }
        )
        .animation(.easeOut(duration: 0.16), value: isActive)
        .accessibilityLabel("\(preset.name)\(brushTitle(preset.brush))")
        .accessibilityHint(isActive ? "轻点或长按调整笔刷与颜色" : "轻点切换到此笔刷")
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            penCustomizationPopover(for: preset)
                .presentationCompactAdaptation(.popover)
                .presentationBackground(StudyDesign.elevatedSurface(colorScheme))
        }
    }

    private var markerSlotButton: some View {
        let isActive = toolStore.activeSlotIndex == StudyInkToolStore.markerSlotIndex
        let markerUIColor = toolStore.markerColor.uiColor
        let swatchColor = Color(uiColor: markerUIColor.withAlphaComponent(0.92))
        let visualSize = chipVisualSize

        return Button {
            if isActive {
                showMarkerPopover = true
            } else {
                toolStore.selectMarker()
                onShowToast?("已切换：荧光笔")
            }
        } label: {
            ZStack {
                Circle()
                    .fill(isActive ? swatchColor.opacity(colorScheme == .dark ? 0.22 : 0.14) : .clear)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isActive ? swatchColor.opacity(0.60) : .clear,
                                lineWidth: StudyDesign.hairlineWidth
                            )
                    )
                    .frame(width: visualSize, height: visualSize)

                Image(systemName: "highlighter")
                    .font(.system(size: compact ? 14 : 15, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? swatchColor : Color.primary.opacity(0.80))
                    .overlay(alignment: .bottom) {
                        Capsule(style: .continuous)
                            .fill(Color(uiColor: markerUIColor.withAlphaComponent(0.85)))
                            .frame(width: 13, height: 2.5)
                            .offset(y: 4)
                    }
            }
            .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.42).onEnded { _ in
                toolStore.selectMarker()
                showMarkerPopover = true
            }
        )
        .animation(.easeOut(duration: 0.16), value: isActive)
        .accessibilityLabel("荧光笔")
        .accessibilityHint(isActive ? "轻点调整荧光笔颜色与粗细" : "轻点切换到荧光笔")
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .popover(isPresented: $showMarkerPopover, arrowEdge: .bottom) {
            markerCustomizationPopover
                .presentationCompactAdaptation(.popover)
                .presentationBackground(StudyDesign.elevatedSurface(colorScheme))
        }
    }

    private var eraserSlotButton: some View {
        let isActive = toolStore.isEraserActive
        let iconName: String = {
            if toolStore.eraserMode == .partial {
                return isActive ? "eraser.line.dashed.fill" : "eraser.line.dashed"
            }
            return isActive ? "eraser.fill" : "eraser"
        }()

        return StudyIconButton(
            systemImage: iconName,
            isActive: isActive,
            accessibilityLabel: toolStore.eraserMode == .partial ? "局部橡皮" : "整笔橡皮",
            size: chipVisualSize
        ) {
            if isActive {
                showEraserPopover = true
            } else {
                toolStore.toggleEraser()
                onShowToast?(toolStore.eraserMode == .partial ? "已切换：局部擦" : "已切换：整笔擦")
            }
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.42).onEnded { _ in
                if !isActive { toolStore.toggleEraser() }
                showEraserPopover = true
            }
        )
        .popover(isPresented: $showEraserPopover, arrowEdge: .bottom) {
            eraserCustomizationPopover
                .presentationCompactAdaptation(.popover)
                .presentationBackground(StudyDesign.elevatedSurface(colorScheme))
        }
    }

    private func penCustomizationPopover(for preset: StudyPenPreset) -> some View {
        let current = toolStore.penPresets.first(where: { $0.id == preset.id }) ?? preset
        let currentColor = Color(uiColor: current.color.uiColor)
        let brushOptions: [StudyBrushKind] = [.fountain, .ballpoint, .pencil]

        return VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            HStack {
                Text("\(current.name) · 笔刷设置")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("重置") {
                    toolStore.resetPresetsToDefault()
                    editingPenSlot = nil
                    onShowToast?("已重置笔刷预设")
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(StudyDesign.accent(colorScheme))
                .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
            }

            HStack(spacing: StudyDesign.spacingS) {
                ForEach(brushOptions, id: \.self) { brush in
                    let selected = current.brush == brush
                    Button {
                        toolStore.updatePenSlot(current.id, brush: brush)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: brushSymbol(brush))
                                .font(.caption.weight(.semibold))
                            Text(brushTitle(brush))
                                .font(.caption.weight(selected ? .semibold : .medium))
                        }
                        .foregroundStyle(selected ? StudyDesign.accent(colorScheme) : .secondary)
                        .padding(.horizontal, StudyDesign.spacingS)
                        .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                        .background(
                            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                .fill(selected ? StudyDesign.accent(colorScheme).opacity(0.14) : StudyDesign.mutedFill(colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                .strokeBorder(selected ? StudyDesign.accent(colorScheme).opacity(0.45) : .clear, lineWidth: StudyDesign.hairlineWidth)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: StudyDesign.spacingXS) {
                HStack {
                    Text("线宽")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f pt", current.width))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.primary)
                }

                Capsule(style: .continuous)
                    .fill(currentColor)
                    .frame(height: max(1.5, min(12, current.width)))
                    .frame(maxWidth: .infinity)
                    .frame(height: 18)

                Slider(
                    value: Binding<Double>(
                        get: { Double(current.width) },
                        set: { toolStore.updatePenSlot(current.id, width: CGFloat($0)) }
                    ),
                    in: 0.8...12.0,
                    step: 0.2
                )
                .tint(currentColor)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
                ForEach(StudyInkToolStore.academicPenColors, id: \.name) { entry in
                    let isSelected = colorsApproximatelyEqual(current.color, entry.color)
                    Button {
                        toolStore.updatePenSlot(current.id, color: entry.color)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color(uiColor: entry.color.uiColor))
                                .frame(width: 26, height: 26)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            colorScheme == .dark ? Color.white.opacity(0.28) : Color.black.opacity(0.14),
                                            lineWidth: StudyDesign.hairlineWidth
                                        )
                                )

                            if isSelected {
                                Circle()
                                    .strokeBorder(StudyDesign.accent(colorScheme), lineWidth: 2.0)
                                    .frame(width: 34, height: 34)
                            }
                        }
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(entry.name)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            if current.brush == .fountain {
                Divider()
                fountainPenTuningSection
            }
        }
        .padding(StudyDesign.spacingL)
        .frame(width: 288)
    }

    private var fountainPenTuningSection: some View {
        let tuning = toolStore.fountainPenTuning
        let accent = StudyDesign.accent(colorScheme)

        return VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
            fountainTuningSliderRow(
                title: "笔尖",
                percent: Int((tuning.tipSharpness * 100.0).rounded()),
                value: Binding<Double>(
                    get: { toolStore.fountainPenTuning.tipSharpness },
                    set: { toolStore.setFountainTipSharpness($0) }
                ),
                tint: accent
            )

            fountainTuningSliderRow(
                title: "压力灵敏度",
                percent: Int((tuning.pressureSensitivity * 100.0).rounded()),
                value: Binding<Double>(
                    get: { toolStore.fountainPenTuning.pressureSensitivity },
                    set: { toolStore.setFountainPressureSensitivity($0) }
                ),
                tint: accent
            )

            HStack(spacing: StudyDesign.spacingS) {
                Text("笔尖扁平度")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    ForEach(StudyNibFlatness.allCases) { flatness in
                        let selected = tuning.nibFlatness == flatness
                        Button {
                            toolStore.setFountainNibFlatness(flatness)
                        } label: {
                            Text(flatness.displayTitle)
                                .font(.caption2.weight(selected ? .semibold : .medium))
                                .foregroundStyle(selected ? accent : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selected ? accent.opacity(0.14) : StudyDesign.mutedFill(colorScheme))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            fountainTuningSliderRow(
                title: "画笔稳定性",
                subtitle: tuning.stabilization <= 0.001 ? "原始无平滑" : nil,
                percent: Int((tuning.stabilization * 100.0).rounded()),
                value: Binding<Double>(
                    get: { toolStore.fountainPenTuning.stabilization },
                    set: { toolStore.setFountainStabilization($0) }
                ),
                tint: accent
            )
        }
    }

    private func fountainTuningSliderRow(
        title: String,
        subtitle: String? = nil,
        percent: Int,
        value: Binding<Double>,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Text("\(percent)%")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.primary)
            }
            Slider(value: value, in: 0.0...1.0, step: 0.01)
                .tint(tint)
        }
    }

    private var markerCustomizationPopover: some View {
        let previewColor = Color(uiColor: toolStore.markerColor.uiColor)

        return VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            Text("荧光笔设置")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: StudyDesign.spacingS) {
                ForEach(StudyInkToolStore.highlighterColors, id: \.name) { entry in
                    let isSelected = colorsApproximatelyEqual(toolStore.markerColor, entry.color)
                    Button {
                        toolStore.selectMarker(color: entry.color)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color(uiColor: entry.color.uiColor.withAlphaComponent(0.82)))
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.black.opacity(0.12), lineWidth: StudyDesign.hairlineWidth)
                                )

                            if isSelected {
                                Circle()
                                    .strokeBorder(StudyDesign.accent(colorScheme), lineWidth: 2.0)
                                    .frame(width: 36, height: 36)
                            }
                        }
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(entry.name)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            VStack(alignment: .leading, spacing: StudyDesign.spacingXS) {
                HStack {
                    Text("宽度")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(toolStore.markerWidth.rounded())) pt")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.primary)
                }

                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(previewColor)
                    .frame(height: min(26, max(6, toolStore.markerWidth * 0.8)))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)

                Slider(
                    value: Binding<Double>(
                        get: { Double(toolStore.markerWidth) },
                        set: { toolStore.selectMarker(width: CGFloat($0)) }
                    ),
                    in: 6.0...32.0,
                    step: 1.0
                )
                .tint(StudyDesign.accent(colorScheme))
            }
        }
        .padding(StudyDesign.spacingL)
        .frame(width: 248)
    }

    private var eraserCustomizationPopover: some View {
        let modeOptions: [(mode: StudyEraserMode, title: String, icon: String)] = [
            (.partial, "局部擦", "eraser.line.dashed"),
            (.stroke, "整笔擦", "eraser")
        ]

        return VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            Text("橡皮擦设置")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: StudyDesign.spacingS) {
                ForEach(modeOptions, id: \.mode) { option in
                    let selected = toolStore.eraserMode == option.mode
                    Button {
                        toolStore.setEraserMode(option.mode)
                        onShowToast?("已切换：\(option.title)")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: option.icon)
                                .font(.caption.weight(.semibold))
                            Text(option.title)
                                .font(.caption.weight(selected ? .semibold : .medium))
                        }
                        .foregroundStyle(selected ? StudyDesign.accent(colorScheme) : .secondary)
                        .padding(.horizontal, StudyDesign.spacingS)
                        .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                        .background(
                            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                .fill(selected ? StudyDesign.accent(colorScheme).opacity(0.14) : StudyDesign.mutedFill(colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                                .strokeBorder(selected ? StudyDesign.accent(colorScheme).opacity(0.45) : .clear, lineWidth: StudyDesign.hairlineWidth)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: StudyDesign.spacingXS) {
                HStack {
                    Text("半径")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(toolStore.eraserRadius.rounded())) pt")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.primary)
                }

                HStack {
                    Spacer()
                    Circle()
                        .fill(StudyDesign.mutedFill(colorScheme))
                        .overlay(
                            Circle()
                                .strokeBorder(Color.secondary.opacity(0.6), lineWidth: StudyDesign.hairlineWidth)
                        )
                        .frame(width: min(36, max(10, toolStore.eraserRadius * 1.4)), height: min(36, max(10, toolStore.eraserRadius * 1.4)))
                    Spacer()
                }
                .frame(height: 38)

                Slider(
                    value: Binding<Double>(
                        get: { Double(toolStore.eraserRadius) },
                        set: { toolStore.setEraserRadius(CGFloat($0)) }
                    ),
                    in: 6.0...36.0,
                    step: 1.0
                )
                .tint(StudyDesign.accent(colorScheme))
            }

            if toolStore.isEraserActive {
                Button {
                    toolStore.toggleEraser()
                    showEraserPopover = false
                } label: {
                    Text("切回画笔")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                        .background(StudyDesign.mutedFill(colorScheme), in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(StudyDesign.spacingL)
        .frame(width: 244)
    }

    private var shapeSlotButton: some View {
        let isActive = toolStore.isShapeActive
        let accent = StudyDesign.accent(colorScheme)
        let swatchColor = Color(uiColor: toolStore.shapeColor.uiColor)
        let visualSize = chipVisualSize

        return Button {
            if isActive {
                showShapePopover = true
            } else {
                toolStore.selectShape()
                onShowToast?("已切换：图形（\(toolStore.shapeKind.displayTitle)）")
            }
        } label: {
            ZStack {
                Circle()
                    .fill(isActive ? accent.opacity(colorScheme == .dark ? 0.22 : 0.14) : .clear)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isActive ? accent.opacity(0.60) : .clear,
                                lineWidth: StudyDesign.hairlineWidth
                            )
                    )
                    .frame(width: visualSize, height: visualSize)

                Image(systemName: toolStore.shapeKind.systemImage)
                    .font(.system(size: compact ? 13 : 14, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? accent : Color.primary.opacity(0.80))

                Circle()
                    .fill(swatchColor)
                    .frame(width: 6, height: 6)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.85), lineWidth: 0.75)
                    )
                    .offset(x: visualSize * 0.26, y: visualSize * 0.26)
            }
            .frame(minWidth: StudyDesign.minTapTarget, minHeight: StudyDesign.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.42).onEnded { _ in
                toolStore.selectShape()
                showShapePopover = true
            }
        )
        .animation(.easeOut(duration: 0.16), value: isActive)
        .accessibilityLabel("图形工具：\(toolStore.shapeKind.displayTitle)")
        .accessibilityHint(isActive ? "轻点选择图形类型、颜色与线宽" : "轻点切换到图形工具")
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .popover(isPresented: $showShapePopover, arrowEdge: .bottom) {
            shapeCustomizationPopover
                .presentationCompactAdaptation(.popover)
                .presentationBackground(StudyDesign.elevatedSurface(colorScheme))
        }
    }

    private var shapeCustomizationPopover: some View {
        let accent = StudyDesign.accent(colorScheme)

        return VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            HStack {
                Label("图形工具", systemImage: "square.on.circle")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    toolStore.syncShapeStyleWithActivePen()
                    onShowToast?("已同步当前画笔样式")
                } label: {
                    Text("跟随画笔")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accent.opacity(0.12), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }

            shapePickerGrid(accent: accent)

            Divider()

            shapeStyleControls(accent: accent)

            Text("拖拽绘制图形，松手后可拖动内部移动或拉动角点/端点缩放。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if toolStore.isShapeActive {
                Button {
                    toolStore.toggleShape()
                    showShapePopover = false
                } label: {
                    Text("切回画笔")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                        .background(
                            StudyDesign.mutedFill(colorScheme),
                            in: RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(StudyDesign.spacingL)
        .frame(width: 288)
    }

    private func shapePickerGrid(accent: Color) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4),
            spacing: 6
        ) {
            ForEach(StudyVectorShapeKind.allCases) { kind in
                let selected = toolStore.shapeKind == kind
                Button {
                    toolStore.selectShape(kind: kind)
                    onShowToast?("图形：\(kind.displayTitle)")
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: kind.systemImage)
                            .font(.system(size: 15, weight: selected ? .semibold : .medium))
                        Text(kind.displayTitle)
                            .font(.system(size: 10, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(selected ? accent : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                            .fill(selected ? accent.opacity(0.14) : StudyDesign.mutedFill(colorScheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: StudyDesign.controlRadius, style: .continuous)
                            .strokeBorder(selected ? accent.opacity(0.45) : .clear, lineWidth: StudyDesign.hairlineWidth)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func shapeStyleControls(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: StudyDesign.spacingS) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4),
                spacing: 8
            ) {
                ForEach(StudyInkToolStore.academicPenColors, id: \.name) { item in
                    let isSelected = colorsApproximatelyEqual(toolStore.shapeColor, item.color)
                    Button {
                        toolStore.selectShape(color: item.color)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color(uiColor: item.color.uiColor))
                                .frame(width: 24, height: 24)
                            if isSelected {
                                Circle()
                                    .strokeBorder(accent, lineWidth: 2)
                                    .frame(width: 31, height: 31)
                            }
                        }
                        .frame(minWidth: StudyDesign.minTapTarget, minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("图形颜色：\(item.name)")
                }
            }

            VStack(alignment: .leading, spacing: StudyDesign.spacingXS) {
                HStack {
                    Text("线宽")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f pt", Double(toolStore.shapeWidth)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.primary)
                }

                Slider(
                    value: Binding<Double>(
                        get: { Double(toolStore.shapeWidth) },
                        set: { toolStore.selectShape(width: CGFloat($0)) }
                    ),
                    in: 1.0...10.0,
                    step: 0.2
                )
                .tint(accent)
            }
        }
    }

    private func brushTitle(_ brush: StudyBrushKind) -> String {
        switch brush {
        case .ballpoint: return "圆珠笔"
        case .fountain: return "钢笔"
        case .marker: return "荧光笔"
        case .pencil: return "铅笔"
        }
    }

    private func brushSymbol(_ brush: StudyBrushKind) -> String {
        switch brush {
        case .ballpoint: return "scribble"
        case .fountain: return "pencil.tip"
        case .marker: return "highlighter"
        case .pencil: return "pencil"
        }
    }

    private func colorsApproximatelyEqual(_ a: StudyColorRGBA, _ b: StudyColorRGBA) -> Bool {
        abs(a.r - b.r) < 0.03
            && abs(a.g - b.g) < 0.03
            && abs(a.b - b.b) < 0.03
    }
}
