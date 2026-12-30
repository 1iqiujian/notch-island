import AppKit
import NotchIslandDomain
import SwiftUI

/// Style A1: Dual-line compact Chinese obsidian telemetry capsule (`CPU / 温度 | 内存 / 磁盘 | ↓ / ↑`).
/// Uses strict monospaced digits and calm-until-hot semantic coloring so numbers stay rock-steady
/// and unobtrusive until the Mac is genuinely under load.
struct SystemMonitorCapsuleView: View {
    let controller: NotchIslandController

    private var snapshot: SystemMonitorSnapshot { controller.systemMonitorSnapshot }
    private var metrics: Set<SystemMonitorMetric> { controller.state.enabledSystemMonitorMetrics }

    private var showCPU: Bool { metrics.contains(.cpu) }
    private var showTemp: Bool { metrics.contains(.temperature) && snapshot.temperatureCelsius != nil }
    private var showMemory: Bool { metrics.contains(.memory) }
    private var showDisk: Bool { metrics.contains(.disk) }
    private var showNetwork: Bool { metrics.contains(.network) }

    var body: some View {
        let hasCol1 = showCPU || showTemp
        let hasCol2 = showMemory || showDisk
        let hasCol3 = showNetwork

        HStack(spacing: 6.5) {
            if hasCol1 {
                column1
            }
            if hasCol1 && (hasCol2 || hasCol3) {
                hairlineDivider
            }
            if hasCol2 {
                column2
            }
            if hasCol2 && hasCol3 {
                hairlineDivider
            }
            if hasCol3 {
                column3
            }
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            LinearGradient(
                colors: [Color.white.opacity(0.085), .clear],
                startPoint: .top,
                endPoint: UnitPoint(x: 0.5, y: 0.52)
            )
            .clipShape(Capsule())
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var column1: some View {
        if showCPU && showTemp, let temp = snapshot.temperatureCelsius {
            VStack(alignment: .leading, spacing: 0) {
                metricRow(
                    label: "CPU",
                    value: "\(Int(snapshot.cpuPercent.rounded()))%",
                    color: Self.percentColor(snapshot.cpuPercent),
                    emphasized: true
                )
                metricRow(
                    label: "温度",
                    value: "\(Int(temp.rounded()))°",
                    color: Self.temperatureColor(temp, secondary: true),
                    emphasized: false
                )
            }
            .frame(width: 50)
        } else if showCPU {
            singleMetric(
                label: "CPU",
                value: "\(Int(snapshot.cpuPercent.rounded()))%",
                color: Self.percentColor(snapshot.cpuPercent)
            )
            .frame(width: 48)
        } else if let temp = snapshot.temperatureCelsius {
            singleMetric(
                label: "温度",
                value: "\(Int(temp.rounded()))°",
                color: Self.temperatureColor(temp)
            )
            .frame(width: 48)
        }
    }

    @ViewBuilder
    private var column2: some View {
        if showMemory && showDisk {
            VStack(alignment: .leading, spacing: 0) {
                metricRow(
                    label: "内存",
                    value: "\(Int(snapshot.memoryPercent.rounded()))%",
                    color: Self.percentColor(snapshot.memoryPercent),
                    emphasized: true
                )
                metricRow(
                    label: "磁盘",
                    value: "\(Int(snapshot.diskPercent.rounded()))%",
                    color: Self.percentColor(snapshot.diskPercent, secondary: true),
                    emphasized: false
                )
            }
            .frame(width: 50)
        } else if showMemory {
            singleMetric(
                label: "内存",
                value: "\(Int(snapshot.memoryPercent.rounded()))%",
                color: Self.percentColor(snapshot.memoryPercent)
            )
            .frame(width: 48)
        } else {
            singleMetric(
                label: "磁盘",
                value: "\(Int(snapshot.diskPercent.rounded()))%",
                color: Self.percentColor(snapshot.diskPercent)
            )
            .frame(width: 48)
        }
    }

    private var column3: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("↓")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .fixedSize()
                Spacer(minLength: 2)
                Text(SystemMonitorSnapshot.formatCompactRate(snapshot.networkDownBytesPerSec))
                    .font(.system(size: 9.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                    .fixedSize()
            }
            HStack(spacing: 0) {
                Text("↑")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.42))
                    .fixedSize()
                Spacer(minLength: 2)
                Text(SystemMonitorSnapshot.formatCompactRate(snapshot.networkUpBytesPerSec))
                    .font(.system(size: 9, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(width: 44)
    }

    private func metricRow(label: String, value: String, color: Color, emphasized: Bool) -> some View {
        HStack(spacing: 0) {
            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.48))
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 2)
            Text(value)
                .font(.system(size: emphasized ? 10 : 9.5, weight: emphasized ? .semibold : .medium))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private func singleMetric(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 3.5) {
            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.52))
                .lineLimit(1)
                .fixedSize()
            Text(value)
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 0.75, height: 14)
    }

    /// 0–49% calm cool-white; 50%–100% fine-grained 5%-per-step ramp (yellow-green → gold → amber → orange → 90%+ red).
    static func percentColor(_ percent: Double, secondary: Bool = false) -> Color {
        stepColor(SystemMonitorSnapshot.percentColorStep(for: percent), secondary: secondary)
    }

    /// Maps chip temperature (`<55°C` calm white, `55°C–89°C` progressive, `>=90°C` red) onto the same palette.
    static func temperatureColor(_ celsius: Double, secondary: Bool = false) -> Color {
        stepColor(SystemMonitorSnapshot.temperatureColorStep(for: celsius), secondary: secondary)
    }

    private static func stepColor(_ step: Int, secondary: Bool) -> Color {
        let base: Color = switch step {
        case ...0: Color.white.opacity(secondary ? 0.78 : 0.94)     // 0–49%: 素净冷白
        case 1: Color(red: 0.66, green: 0.88, blue: 0.39)           // 50–54%: 清嫩黄绿
        case 2: Color(red: 0.77, green: 0.87, blue: 0.32)           // 55–59%: 青柠黄绿
        case 3: Color(red: 0.87, green: 0.85, blue: 0.27)           // 60–64%: 淡柠檬黄
        case 4: Color(red: 0.96, green: 0.82, blue: 0.24)           // 65–69%: 明金黄
        case 5: Color(red: 1.00, green: 0.75, blue: 0.22)           // 70–74%: 暖琥珀黄
        case 6: Color(red: 1.00, green: 0.66, blue: 0.19)           // 75–79%: 浅橘琥珀
        case 7: Color(red: 1.00, green: 0.56, blue: 0.16)           // 80–84%: 亮橘橙
        case 8: Color(red: 1.00, green: 0.44, blue: 0.14)           // 85–89%: 深橘橙（未到红）
        case 9: Color(red: 1.00, green: 0.27, blue: 0.23)           // 90–94%: Apple 珊瑚红
        default: Color(red: 1.00, green: 0.14, blue: 0.14)          // 95–100%: 警报深红
        }
        return (secondary && step > 0) ? base.opacity(0.88) : base
    }

    /// Computes exact stable capsule width for the active metric selection (zero jitter during numeric ticks).
    static func preferredWidth(
        metrics: Set<SystemMonitorMetric>,
        hasTemperatureReading: Bool
    ) -> CGFloat {
        let hasCPU = metrics.contains(.cpu)
        let hasTemp = metrics.contains(.temperature) && hasTemperatureReading
        let hasMem = metrics.contains(.memory)
        let hasDisk = metrics.contains(.disk)
        let hasNet = metrics.contains(.network)

        var columns: [CGFloat] = []
        if hasCPU || hasTemp {
            columns.append((hasCPU && hasTemp) ? 50 : 48)
        }
        if hasMem || hasDisk {
            columns.append((hasMem && hasDisk) ? 50 : 48)
        }
        if hasNet {
            columns.append(44)
        }
        guard !columns.isEmpty else { return 64 }
        let contentWidth = columns.reduce(0, +)
        let dividersAndSpacing = CGFloat(max(0, columns.count - 1)) * (6.5 + 0.75 + 6.5)
        return ceil(18 + contentWidth + dividersAndSpacing)
    }
}

/// Lazily created obsidian detail popover opened on clicking the system monitor capsule.
/// Destroyed completely on close so idle memory & CPU overhead remain zero.
struct SystemMonitorDetailView: View {
    static let panelWidth: CGFloat = 312
    static let basePanelHeight: CGFloat = 242
    static let feedbackExtraHeight: CGFloat = 36

    static func preferredHeight(hasFeedback: Bool) -> CGFloat {
        basePanelHeight + (hasFeedback ? feedbackExtraHeight : 0)
    }

    let controller: NotchIslandController

    private var snapshot: SystemMonitorSnapshot { controller.systemMonitorSnapshot }

    var body: some View {
        let feedback = controller.systemMonitorPlacementFeedback
        VStack(spacing: 10) {
            headerRow
            if let feedback {
                feedbackBanner(feedback)
            }
            metricGrid
            metricToggleStrip
        }
        .padding(13)
        .frame(
            width: Self.panelWidth,
            height: Self.preferredHeight(hasFeedback: feedback != nil),
            alignment: .top
        )
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.95))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.06), Color.white.opacity(0.015)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.32), Color.white.opacity(0.14), Color.white.opacity(0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                }
        }
        .preferredColorScheme(.dark)
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                .frame(width: 6, height: 6)
            Text("实时状态")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                ForEach(SystemMonitorPlacement.allCases) { placement in
                    let active = controller.state.systemMonitorPlacement == placement
                    Button {
                        controller.setSystemMonitorPlacement(placement)
                    } label: {
                        Text(placement.shortTitle)
                            .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Color.white : Color.white.opacity(0.54))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(active ? Color.white.opacity(0.18) : Color.clear, in: .capsule)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.06), in: .capsule)

            Button {
                controller.closeSystemMonitorDetail()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.68))
                    .frame(width: 20, height: 20)
                    .background(Color.white.opacity(0.08), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("关闭 (Esc)")
        }
    }

    private func feedbackBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(Color(red: 1.0, green: 0.66, blue: 0.19))
            Text(message)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.16), in: .rect(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.75)
        )
    }

    private var metricGrid: some View {
        let cpuColor = SystemMonitorCapsuleView.percentColor(snapshot.cpuPercent)
        let memColor = SystemMonitorCapsuleView.percentColor(snapshot.memoryPercent)
        let diskColor = SystemMonitorCapsuleView.percentColor(snapshot.diskPercent)

        return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                detailCard {
                    HStack {
                        Text("CPU 占用")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.52))
                        Spacer(minLength: 0)
                        Text("\(Int(snapshot.cpuPercent.rounded()))%")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(cpuColor)
                    }
                    Spacer(minLength: 4)
                    HStack(alignment: .bottom) {
                        MiniSparkline(values: snapshot.cpuHistory, color: cpuColor)
                            .frame(width: 66, height: 20)
                        Spacer(minLength: 4)
                        if let temp = snapshot.temperatureCelsius {
                            Text("芯片 \(Int(temp.rounded()))°C")
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(SystemMonitorCapsuleView.temperatureColor(temp, secondary: true))
                        } else {
                            Text("正常")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                    }
                }

                detailCard {
                    HStack {
                        Text("内存占用")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.52))
                        Spacer(minLength: 0)
                        Text("\(Int(snapshot.memoryPercent.rounded()))%")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(memColor)
                    }
                    progressBar(fraction: snapshot.memoryPercent / 100.0, color: memColor)
                    Text(snapshot.formattedMemoryGiB)
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.48))
                }
            }

            GridRow {
                detailCard {
                    Text("实时网速")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.52))
                    HStack {
                        Text("下载")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.55))
                        Spacer(minLength: 0)
                        Text("↓ \(SystemMonitorSnapshot.formatCompactRate(snapshot.networkDownBytesPerSec))/s")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.94))
                    }
                    HStack {
                        Text("上传")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.50))
                        Spacer(minLength: 0)
                        Text("↑ \(SystemMonitorSnapshot.formatCompactRate(snapshot.networkUpBytesPerSec))/s")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.68))
                    }
                }

                detailCard {
                    HStack {
                        Text("磁盘空间")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.52))
                        Spacer(minLength: 0)
                        Text("\(Int(snapshot.diskPercent.rounded()))%")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(diskColor)
                    }
                    progressBar(fraction: snapshot.diskPercent / 100.0, color: diskColor)
                    Text(snapshot.formattedDiskAvailableGB)
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                }
            }
        }
    }

    private var metricToggleStrip: some View {
        HStack(spacing: 5) {
            Text("显示")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.44))
            ForEach(SystemMonitorMetric.allCases) { metric in
                let on = controller.state.enabledSystemMonitorMetrics.contains(metric)
                Button {
                    controller.toggleSystemMonitorMetric(metric)
                } label: {
                    Text(metric.shortLabel)
                        .font(.system(size: 9.5, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? Color.white.opacity(0.92) : Color.white.opacity(0.44))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(on ? Color.white.opacity(0.14) : Color.white.opacity(0.04), in: .capsule)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    private func detailCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            content()
        }
        .padding(9)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
        .background(Color.white.opacity(0.055), in: .rect(cornerRadius: 11))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        )
    }

    private func progressBar(fraction: Double, color: Color) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule()
                    .fill(color)
                    .frame(width: max(3, proxy.size.width * CGFloat(min(max(fraction, 0), 1))))
                    .animation(.easeOut(duration: 0.25), value: fraction)
            }
        }
        .frame(height: 4.5)
    }
}

private struct MiniSparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let samples = values.count >= 2 ? values : [0, 0]
            let w = proxy.size.width
            let h = proxy.size.height
            let maxV = max(40.0, samples.max() ?? 40.0)
            let points: [CGPoint] = samples.enumerated().map { idx, value in
                let x = w * CGFloat(idx) / CGFloat(max(1, samples.count - 1))
                let y = h - 2 - CGFloat(min(max(value, 0), maxV) / maxV) * (h - 4)
                return CGPoint(x: x, y: y)
            }

            ZStack {
                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: CGPoint(x: first.x, y: h))
                    path.addLine(to: first)
                    for pt in points.dropFirst() {
                        path.addLine(to: pt)
                    }
                    if let last = points.last {
                        path.addLine(to: CGPoint(x: last.x, y: h))
                    }
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [color.opacity(0.32), color.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    for pt in points.dropFirst() {
                        path.addLine(to: pt)
                    }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

/// Fleeting obsidian toast displayed beneath the physical notch when a placement switch is rejected
/// (e.g. switching from the right-click menu to a crowded right menu bar).
struct SystemMonitorNoticeView: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color(red: 1.0, green: 0.66, blue: 0.19))
            Text(message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(width: 16, height: 16)
                    .background(Color.white.opacity(0.08), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background {
            Capsule()
                .fill(Color.black.opacity(0.94))
                .overlay {
                    Capsule()
                        .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
                }
        }
        .preferredColorScheme(.dark)
    }
}
