import SwiftUI

/// Minimal paper-style `#1` FIFO study queue card shown exclusively on the StudyOS home launch screen.
/// Shows only the head item plus remaining count (never expands the backlog).
struct QueueHomeCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var queueService: StudyQueueService

    let onStartBlankPage: (StudyQueueItem) -> Void
    let onMarkDone: (StudyQueueItem) -> Void
    let onDefer: (StudyQueueItem) -> Void

    var body: some View {
        let hairline = StudyDesign.hairline(colorScheme)
        let accent = StudyDesign.accent(colorScheme)

        VStack(alignment: .leading, spacing: StudyDesign.spacingM) {
            if let item = queueService.headItem {
                HStack(spacing: StudyDesign.spacingS) {
                    Text("#1 当前优先")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            accent.opacity(colorScheme == .dark ? 0.18 : 0.10),
                            in: Capsule(style: .continuous)
                        )

                    Text(item.subject)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            StudyDesign.mutedFill(colorScheme),
                            in: Capsule(style: .continuous)
                        )

                    Text(item.kind)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            StudyDesign.mutedFill(colorScheme),
                            in: Capsule(style: .continuous)
                        )

                    Spacer(minLength: StudyDesign.spacingXS)

                    Text("剩余 \(queueService.pendingCount)")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                }

                Text(item.title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(item.note)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(hairline)
                                .frame(width: 2)
                        }
                }

                if queueService.offlineQueueCount > 0 {
                    Label("有 \(queueService.offlineQueueCount) 项离线操作待补发", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(StudyDesign.warning)
                }

                HStack(spacing: StudyDesign.spacingS) {
                    Button {
                        onStartBlankPage(item)
                    } label: {
                        Label("从白纸开始", systemImage: "rectangle.split.2x1")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: StudyDesign.minTapTarget)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(accent)

                    Button {
                        onMarkDone(item)
                    } label: {
                        Text("已完成")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .frame(minHeight: StudyDesign.minTapTarget)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)

                    if queueService.pendingCount > 1 {
                        Button {
                            onDefer(item)
                        } label: {
                            Text("暂移")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .frame(minHeight: StudyDesign.minTapTarget)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                HStack(spacing: StudyDesign.spacingS) {
                    Image(systemName: "checkmark.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(StudyDesign.success)

                    Text(queueService.isLoading ? "正在同步学习队列…" : "学习队列已清空 · 当前无待办")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: StudyDesign.spacingXS)

                    Button {
                        Task { await queueService.refreshHead() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: StudyDesign.minTapTarget, height: StudyDesign.minTapTarget)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("刷新学习队列")
                }

                if let err = queueService.lastError, !err.isEmpty {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(StudyDesign.danger)
                        .lineLimit(2)
                }
            }
        }
        .padding(StudyDesign.spacingL)
        .frame(maxWidth: 520, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                .fill(StudyDesign.elevatedSurface(colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudyDesign.cardRadius, style: .continuous)
                .strokeBorder(hairline, lineWidth: StudyDesign.hairlineWidth)
        )
    }
}
