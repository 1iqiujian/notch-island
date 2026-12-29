import AppKit
import NotchIslandDomain
import SwiftUI

/// Compact AI & Terminal Task Capsule list inside Notch Island's「任务」tab.
/// Features per-source opt-in hook toggles (Antigravity / Codex / 终端), silent-running status rows,
/// and one-click focus back to the originating app or Codex thread.
struct TasksTabView: View {
    let controller: NotchIslandController

    var body: some View {
        VStack(spacing: 7) {
            sourceConfigStrip

            if let feedback = controller.hookActionFeedback {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text(feedback)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        controller.dismissHookActionFeedback()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Color.orange.opacity(0.14), in: .rect(cornerRadius: 8))
                .padding(.horizontal, 20)
            }

            if controller.taskStore.tasks.isEmpty {
                emptyTasksView
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(controller.taskStore.tasks) { task in
                            TaskRowCard(task: task, now: controller.taskNow, controller: controller)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 2)
                }
                .defaultScrollAnchor(.top)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var sourceConfigStrip: some View {
        HStack(spacing: 5) {
            ForEach(TaskSource.allCases) { source in
                sourceTogglePill(source)
            }

            Spacer(minLength: 0)

            if controller.taskStore.hasFinishedTasks {
                Button("清空已结束") {
                    controller.clearFinishedTasks()
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.08), in: .capsule)
            } else if controller.isTaskSourceActive(.terminal) {
                Button {
                    controller.copyTerminalTaskSnippet()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: controller.didCopyTerminalSnippet ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(controller.didCopyTerminalSnippet ? "已复制 CLI" : "复制 CLI")
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .foregroundStyle(controller.didCopyTerminalSnippet ? Color.green : Color.white.opacity(0.58))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.07), in: .capsule)
                }
                .buttonStyle(.plain)
                .help("复制 notch-ctl 终端上报示例命令")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 26)
    }

    private func sourceTogglePill(_ source: TaskSource) -> some View {
        let isOn = controller.isTaskSourceActive(source)
        let helpText: String = switch source {
        case .antigravity:
            isOn
                ? "已接入 Antigravity (~/.gemini/config/hooks.json)，点击关闭并移除 Hook"
                : "点击开启 Antigravity 任务监控（自动写入 ~/.gemini/config/hooks.json）"
        case .codex:
            isOn
                ? "已接入 Codex (~/.codex/hooks.json)，点击关闭并移除 Hook"
                : "点击开启 Codex 任务监控（自动写入 ~/.codex/hooks.json）"
        case .terminal:
            isOn
                ? "已开启终端 notch-ctl 事件接收，点击关闭"
                : "点击开启终端 notch-ctl 事件接收"
        }

        return Button {
            controller.toggleTaskSource(source)
        } label: {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(isOn ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color.white.opacity(0.24))
                    .frame(width: 5.5, height: 5.5)
                Text(source.displayName)
                    .font(.system(size: 10, weight: isOn ? .semibold : .medium))
                    .foregroundStyle(isOn ? Color.white.opacity(0.92) : Color.white.opacity(0.52))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                isOn ? Color.white.opacity(0.13) : Color.white.opacity(0.05),
                in: .capsule
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isOn ? Color.white.opacity(0.18) : Color.white.opacity(0.06),
                        lineWidth: 0.6
                    )
            )
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private var emptyTasksView: some View {
        let agyOn = controller.isTaskSourceActive(.antigravity)
        let codexOn = controller.isTaskSourceActive(.codex)
        let anyAgentEnabled = agyOn || codexOn

        return VStack(spacing: 5) {
            if anyAgentEnabled {
                Text("暂无活跃任务")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.76))
                Text("运行中保持静默，待确认、失败或完成时将在刘海右侧生出视觉胶囊。")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.42))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            } else {
                Text("按需开启上方接入开关")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.80))
                Text("支持一键接管 Antigravity 与 Codex 生命周期，不会改动你现有的其他 Hook 配置。")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.44))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }
}

private struct TaskRowCard: View {
    let task: TaskRecord
    let now: Date
    let controller: NotchIslandController
    @State private var isHovered = false

    var body: some View {
        Button {
            controller.openTaskOrigin(task)
        } label: {
            HStack(spacing: 9) {
                statusBadgeView

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(task.source.shortLabel)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(accentColor.opacity(0.16), in: .capsule)

                        Text(task.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                    }

                    HStack(spacing: 5) {
                        Text(task.detail)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.54))
                            .lineLimit(1)

                        Text("·")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.32))

                        Text(timingText)
                            .font(.system(size: 9.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isHovered {
                    Button {
                        controller.removeTask(id: task.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(width: 18, height: 18)
                            .background(Color.white.opacity(0.10), in: .circle)
                    }
                    .buttonStyle(.plain)
                    .help("移除此任务记录")
                } else {
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.28))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHovered ? Color.white.opacity(0.10) : Color.white.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        task.status == .needsAttention || task.status == .failed
                            ? accentColor.opacity(0.38)
                            : Color.white.opacity(0.06),
                        lineWidth: 0.75
                    )
            )
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("点击切回 \(task.source.displayName)")
    }

    @ViewBuilder
    private var statusBadgeView: some View {
        switch task.status {
        case .running:
            BreathingStatusDot(color: accentColor)
                .frame(width: 16, height: 16)
        case .needsAttention:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accentColor)
                .frame(width: 16, height: 16)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accentColor)
                .frame(width: 16, height: 16)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accentColor)
                .frame(width: 16, height: 16)
        }
    }

    private var accentColor: Color {
        switch task.status {
        case .running: Color(red: 0.32, green: 0.65, blue: 1.0)
        case .needsAttention: Color(red: 1.0, green: 0.62, blue: 0.04)
        case .completed: Color(red: 0.19, green: 0.82, blue: 0.35)
        case .failed: Color(red: 1.0, green: 0.27, blue: 0.23)
        }
    }

    private var timingText: String {
        if task.status == .running {
            let secs = max(0, Int(now.timeIntervalSince(task.startedAt)))
            let mins = secs / 60
            let rem = secs % 60
            return String(format: "%02d:%02d", mins, rem)
        }
        let anchor = task.finishedAt ?? task.updatedAt
        let elapsed = max(0, Int(now.timeIntervalSince(anchor)))
        if elapsed < 10 { return "刚刚" }
        if elapsed < 60 { return "\(elapsed) 秒前" }
        let mins = elapsed / 60
        if mins < 60 { return "\(mins) 分钟前" }
        return "\(mins / 60) 小时前"
    }
}

private struct BreathingStatusDot: View {
    let color: Color
    @State private var pulse = false

    var body: some View {
        ZStack {
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                Circle()
                    .fill(color.opacity(pulse ? 0.08 : 0.34))
                    .frame(width: pulse ? 14 : 9, height: pulse ? 14 : 9)
                    .animation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true), value: pulse)
            }
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
        }
        .onAppear { pulse = true }
    }
}
