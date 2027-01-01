import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Minimalist 60-30-10 Design Tokens for Widgets & Dynamic Island

private enum WidgetPalette {
    static func accent(_ scheme: ColorScheme) -> Color {
        StudySharedPalette.accent(scheme)
    }

    static func paperBackground(_ scheme: ColorScheme) -> Color {
        StudySharedPalette.paperSurface(scheme)
    }

    static func mutedSurface(_ scheme: ColorScheme) -> Color {
        StudySharedPalette.mutedFill(scheme)
    }
}

// MARK: - Timeline Provider

struct StudySnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: StudyWidgetSnapshot
}

struct StudySnapshotTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> StudySnapshotEntry {
        StudySnapshotEntry(
            date: Date(),
            snapshot: StudyWidgetSnapshot(
                activeDocumentKey: "sample/reading",
                activeDocumentTitle: "导数与解几专题汇编.pdf",
                activeSubjectShortName: "数学",
                currentPage: 4,
                totalPages: 16,
                totalLibraryCount: 47,
                bookmarks: [
                    StudyWidgetBookmarkEntry(
                        id: "1",
                        documentKey: "sample/reading",
                        documentTitle: "导数与解几专题汇编.pdf",
                        subjectShortName: "数学",
                        pageIndex: 3,
                        note: "极值点偏移构造对称函数"
                    ),
                    StudyWidgetBookmarkEntry(
                        id: "2",
                        documentKey: "sample/physics",
                        documentTitle: "物理总复习与电磁实验.pdf",
                        subjectShortName: "物理",
                        pageIndex: 11,
                        note: "半偏法测电阻系统误差方向"
                    )
                ]
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (StudySnapshotEntry) -> Void) {
        let loaded = StudyWidgetStore.shared.loadSnapshot()
        if loaded.activeDocumentKey.isEmpty && context.isPreview {
            completion(placeholder(in: context))
        } else {
            completion(StudySnapshotEntry(date: Date(), snapshot: loaded))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StudySnapshotEntry>) -> Void) {
        let entry = StudySnapshotEntry(date: Date(), snapshot: StudyWidgetStore.shared.loadSnapshot())
        let refreshDate = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(refreshDate)))
    }
}

// MARK: - 1. Continue Reading Widget (Home Screen + Lock Screen + StandBy)

struct StudyContinueReadingWidget: Widget {
    let kind = "StudyContinueReadingWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StudySnapshotTimelineProvider()) { entry in
            ContinueReadingWidgetView(entry: entry)
        }
        .configurationDisplayName("继续上次学习")
        .description("一键回到最近阅读的讲义页码，或直接开启 25 分钟灵动岛专注计时。")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryInline
        ])
    }
}

private struct ContinueReadingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: StudySnapshotEntry

    private var snap: StudyWidgetSnapshot { entry.snapshot }

    private var openDocURL: URL {
        if snap.activeDocumentKey.isEmpty {
            return StudyDeepLink.continueReadingURL()
        }
        return StudyDeepLink.openDocumentURL(
            logicalKey: snap.activeDocumentKey,
            pageIndex: max(0, snap.currentPage - 1)
        )
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Text("\(snap.cleanActiveTitle) · P.\(snap.currentPage)/\(snap.totalPages)")
                .widgetURL(openDocURL)
                .containerBackground(for: .widget) { Color.clear }

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "book.pages")
                        .font(.caption2.weight(.semibold))
                    Text(snap.activeSubjectShortName)
                        .font(.caption2.weight(.semibold))
                    Spacer(minLength: 4)
                    Text("P.\(snap.currentPage)/\(snap.totalPages)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                }
                Text(snap.cleanActiveTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                ProgressView(value: snap.readingProgress)
                    .progressViewStyle(.linear)
            }
            .widgetURL(openDocURL)
            .containerBackground(for: .widget) { Color.clear }

        case .systemMedium:
            HStack(spacing: 14) {
                Link(destination: openDocURL) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(snap.activeSubjectShortName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(WidgetPalette.accent(colorScheme))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    WidgetPalette.accent(colorScheme).opacity(0.12),
                                    in: Capsule(style: .continuous)
                                )
                            Spacer(minLength: 4)
                            Text("第 \(snap.currentPage)/\(snap.totalPages) 页")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 2)

                        Text(snap.cleanActiveTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        ProgressView(value: snap.readingProgress)
                            .tint(WidgetPalette.accent(colorScheme))
                    }
                }

                VStack(spacing: 8) {
                    Link(destination: StudyDeepLink.focusURL(command: "start", durationMinutes: 25)) {
                        VStack(spacing: 4) {
                            Image(systemName: snap.isFocusActive ? "timer.circle.fill" : "timer")
                                .font(.system(size: 18, weight: .semibold))
                            Text(snap.isFocusActive ? "专注中" : "25m 专注")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(WidgetPalette.accent(colorScheme))
                        .frame(width: 82)
                        .frame(maxHeight: .infinity)
                        .background(WidgetPalette.mutedSurface(colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Link(destination: StudyDeepLink.bookmarksURL()) {
                        HStack(spacing: 4) {
                            Image(systemName: "bookmark")
                                .font(.caption2.weight(.semibold))
                            Text("书签 \(snap.bookmarks.count)")
                                .font(.caption2.monospacedDigit().weight(.medium))
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: 82, height: 30)
                        .background(WidgetPalette.mutedSurface(colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .widgetURL(openDocURL)
            .containerBackground(for: .widget) {
                WidgetPalette.paperBackground(colorScheme)
            }

        default: // .systemSmall
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(snap.activeSubjectShortName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(WidgetPalette.accent(colorScheme))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            WidgetPalette.accent(colorScheme).opacity(0.12),
                            in: Capsule(style: .continuous)
                        )
                    Spacer()
                    Image(systemName: "arrow.up.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 2)

                Text(snap.cleanActiveTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Text("P.\(snap.currentPage) / \(snap.totalPages)")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)

                ProgressView(value: snap.readingProgress)
                    .tint(WidgetPalette.accent(colorScheme))
            }
            .widgetURL(openDocURL)
            .containerBackground(for: .widget) {
                WidgetPalette.paperBackground(colorScheme)
            }
        }
    }
}

// MARK: - 2. Bookmarked Error Problems Quick Widget

struct StudyBookmarksWidget: Widget {
    let kind = "StudyBookmarksWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StudySnapshotTimelineProvider()) { entry in
            BookmarksWidgetView(entry: entry)
        }
        .configurationDisplayName("收藏错题与书签")
        .description("桌面直达收藏的重点题页与复盘笔记。")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct BookmarksWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: StudySnapshotEntry

    private var maxItems: Int {
        family == .systemLarge ? 5 : 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("收藏题页", systemImage: "bookmark.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WidgetPalette.accent(colorScheme))
                Spacer()
                Text("\(entry.snapshot.bookmarks.count) 项")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if entry.snapshot.bookmarks.isEmpty {
                Spacer()
                Text("在讲义右上角菜单点击「收藏本页」，重点错题将显示在此处。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ForEach(entry.snapshot.bookmarks.prefix(maxItems)) { item in
                    Link(
                        destination: StudyDeepLink.openDocumentURL(
                            logicalKey: item.documentKey,
                            pageIndex: item.pageIndex
                        )
                    ) {
                        HStack(spacing: 8) {
                            Text(item.subjectShortName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(WidgetPalette.accent(colorScheme))
                                .frame(width: 30)
                                .padding(.vertical, 3)
                                .background(
                                    WidgetPalette.accent(colorScheme).opacity(0.11),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.cleanTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if !item.note.isEmpty {
                                    Text(item.note)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 4)

                            Text("P.\(item.pageIndex + 1)")
                                .font(.caption2.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            WidgetPalette.mutedSurface(colorScheme),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .containerBackground(for: .widget) {
            WidgetPalette.paperBackground(colorScheme)
        }
    }
}

// MARK: - 3. Dynamic Island & Lock Screen Live Activity (`ActivityKit`)

struct StudyFocusLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StudyFocusActivityAttributes.self) { context in
            LockScreenFocusBannerView(context: context)
                .activityBackgroundTint(StudySharedPalette.paperDark.opacity(0.90))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let deepLink = state.documentKey.isEmpty
                ? StudyDeepLink.continueReadingURL()
                : StudyDeepLink.openDocumentURL(logicalKey: state.documentKey, pageIndex: max(0, state.currentPage - 1))

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Image(systemName: "book.pages.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(StudySharedPalette.accentDark)
                        Text(state.subjectShortName)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    focusTimerText(for: state)
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(StudySharedPalette.accentDark)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 74, alignment: .trailing)
                        .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(state.cleanTitle)
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Text("P.\(state.currentPage)/\(state.totalPages)")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 10) {
                            ProgressView(value: state.pageProgress)
                                .tint(StudySharedPalette.accentDark)

                            Button(intent: StopStudyFocusLiveActivityIntent()) {
                                Text("结束")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: "book.pages.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(StudySharedPalette.accentDark)
                    Text("P.\(state.currentPage)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                }
            } compactTrailing: {
                focusTimerText(for: state)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(StudySharedPalette.accentDark)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 50)
            } minimal: {
                Image(systemName: "timer")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(StudySharedPalette.accentDark)
            }
            .widgetURL(deepLink)
        }
    }
}

private struct LockScreenFocusBannerView: View {
    let context: ActivityViewContext<StudyFocusActivityAttributes>

    var body: some View {
        let state = context.state
        let deepLink = state.documentKey.isEmpty
            ? StudyDeepLink.continueReadingURL()
            : StudyDeepLink.openDocumentURL(logicalKey: state.documentKey, pageIndex: max(0, state.currentPage - 1))

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(context.attributes.sessionModeTitle, systemImage: "timer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(StudySharedPalette.accentDark)

                Text("· \(state.subjectShortName)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.75))

                Spacer()

                focusTimerText(for: state)
                    .font(.headline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
            }

            HStack(spacing: 10) {
                Link(destination: deepLink) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(state.cleanTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Text("第 \(state.currentPage) / \(state.totalPages) 页")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        ProgressView(value: state.pageProgress)
                            .tint(StudySharedPalette.accentDark)
                    }
                }

                Button(intent: StopStudyFocusLiveActivityIntent()) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
    }
}

@ViewBuilder
private func focusTimerText(for state: StudyFocusActivityAttributes.ContentState) -> some View {
    if let end = state.targetEndAt, end > state.startedAt {
        Text(timerInterval: state.startedAt...end, countsDown: true)
    } else {
        let ceiling = state.startedAt.addingTimeInterval(12 * 3600)
        Text(timerInterval: state.startedAt...ceiling, countsDown: false)
    }
}

// MARK: - 4. FIFO Study Queue Head Widget

struct StudyQueueHeadWidget: Widget {
    let kind = "StudyQueueHeadWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StudySnapshotTimelineProvider()) { entry in
            QueueHeadWidgetView(entry: entry)
        }
        .configurationDisplayName("学习队列 #1")
        .description("仅显示当前队头待办与剩余总数，点击直接进入左原件右白纸双窗。")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular
        ])
    }
}

private struct QueueHeadWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: StudySnapshotEntry

    private var snap: StudyWidgetSnapshot { entry.snapshot }
    private var headTitle: String? {
        guard let raw = snap.queueHeadTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var body: some View {
        let accent = WidgetPalette.accent(colorScheme)
        let deepLink = StudyDeepLink.queueHeadURL()

        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("#1")
                        .font(.caption2.weight(.bold))
                    if let subject = snap.queueHeadSubject, !subject.isEmpty {
                        Text(subject)
                            .font(.caption2.weight(.medium))
                    }
                    Spacer(minLength: 4)
                    Text("余 \(snap.queuePendingCount)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                }
                Text(headTitle ?? "学习队列已清空")
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
            }
            .widgetURL(deepLink)
            .containerBackground(for: .widget) { Color.clear }

        default:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("#1 队列")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accent.opacity(0.12), in: Capsule(style: .continuous))

                    if family == .systemMedium, let subject = snap.queueHeadSubject, !subject.isEmpty {
                        Text(subject)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Text("待处理 \(snap.queuePendingCount)")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Text(headTitle ?? "队列已清空")
                    .font(family == .systemMedium ? .subheadline.weight(.semibold) : .footnote.weight(.semibold))
                    .foregroundStyle(headTitle == nil ? .secondary : .primary)
                    .lineLimit(2)

                if family == .systemMedium {
                    Text(headTitle == nil ? "暂无待办，有新资料再入队" : "点击进入左原件右白纸工作台")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .widgetURL(deepLink)
            .containerBackground(for: .widget) {
                WidgetPalette.paperBackground(colorScheme)
            }
        }
    }
}

// MARK: - Widget Bundle Entry Point

@main
struct StudyOSWidgetBundle: WidgetBundle {
    var body: some Widget {
        StudyQueueHeadWidget()
        StudyContinueReadingWidget()
        StudyBookmarksWidget()
        StudyFocusLiveActivityWidget()
    }
}
