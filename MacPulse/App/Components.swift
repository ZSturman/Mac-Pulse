import SwiftUI

extension MemoryPressure {
    var color: Color {
        switch self {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        case .unknown: return .secondary
        }
    }
}

struct PulseCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.07)))
    }
}

struct PressureBadge: View {
    let pressure: MemoryPressure
    var body: some View {
        Label(pressure.title, systemImage: pressure == .normal ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(pressure.color)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(pressure.color.opacity(0.1), in: Capsule())
            .accessibilityLabel("Memory pressure \(pressure.title)")
    }
}

struct MetricLegend: View {
    let name: String
    let value: String
    let color: Color
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(name).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }.font(.caption)
    }
}

/// A line graph drawn with plain shapes. Swift Charts aborts at launch on an Intel Mac whose graphics device
/// reports no architecture (seen on a macOS 15 virtual machine), and two lines don't need it.
struct LineGraph: View {
    /// Positions from 0 to 1 in time order, measured from the bottom left.
    let points: [CGPoint]
    let color: Color
    var isFilled = false
    /// Horizontal guides, from the top down.
    let guides: [Guide]

    struct Guide: Identifiable {
        let position: CGFloat
        let label: String
        var id: CGFloat { position }
    }

    var body: some View {
        HStack(spacing: 6) {
            GeometryReader { proxy in
                let size = proxy.size
                ForEach(guides) { guide in
                    Rectangle().fill(.primary.opacity(0.06)).frame(width: size.width, height: 1)
                        .position(x: size.width / 2, y: size.height * (1 - guide.position))
                }
                if isFilled {
                    outline(in: size, closed: true)
                        .fill(LinearGradient(colors: [color.opacity(0.23), color.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                }
                outline(in: size, closed: false)
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
            // The hidden copies make the column as wide as its widest label.
            ZStack(alignment: .leading) { ForEach(guides) { Text($0.label).hidden() } }
                .frame(maxHeight: .infinity)
                .overlay {
                    GeometryReader { proxy in
                        ForEach(guides) { guide in
                            Text(guide.label).foregroundStyle(.secondary)
                                .frame(width: proxy.size.width, alignment: .leading)
                                .position(x: proxy.size.width / 2, y: proxy.size.height * (1 - guide.position))
                        }
                    }
                }
                .font(.system(size: 9)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
    }

    private func outline(in size: CGSize, closed: Bool) -> Path {
        Path { path in
            guard let first = points.first, let last = points.last, points.count > 1 else { return }
            path.addLines(points.map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) })
            if closed {
                path.addLine(to: CGPoint(x: last.x * size.width, y: size.height))
                path.addLine(to: CGPoint(x: first.x * size.width, y: size.height))
                path.closeSubpath()
            }
        }
    }
}

struct HistoryChart: View {
    let history: [HistoryPoint]
    let memory: Bool
    let end: Date
    let color: Color

    var body: some View {
        let points = history.compactMap { point -> CGPoint? in
            let x = 1 + point.date.timeIntervalSince(end) / 300
            guard let value = memory ? point.memory : point.cpu, x >= 0 else { return nil }
            return CGPoint(x: min(1, x), y: min(100, max(0, value)) / 100)
        }
        LineGraph(points: points, color: color, isFilled: true,
                  guides: [.init(position: 1, label: "100%"), .init(position: 0.5, label: "50%"), .init(position: 0, label: "0%")])
            .frame(height: 110)
            .accessibilityLabel(memory ? "Memory usage history, past five minutes" : "CPU usage history, past five minutes")
            .overlay(alignment: .center) {
                if points.count < 2 {
                    Text("Collecting live samples…").font(.caption).foregroundStyle(.secondary)
                }
            }
    }
}

/// Available space over time, scaled to the range it covered.
struct DiskTrendGraph: View {
    let samples: [DiskSample]

    var body: some View {
        if let first = samples.first, let last = samples.last {
            let values = samples.map { Double($0.usable) }
            // At least 1 GB tall, so a steady disk reads as a steady line.
            let middle = (values.min()! + values.max()!) / 2
            let half = max((values.max()! - values.min()!) / 2 * 1.1, 500_000_000)
            let low = max(0, middle - half), high = middle + half
            let duration = max(1, last.date.timeIntervalSince(first.date))
            VStack(spacing: 2) {
                LineGraph(points: samples.map {
                              CGPoint(x: $0.date.timeIntervalSince(first.date) / duration, y: (Double($0.usable) - low) / (high - low))
                          },
                          color: .mint,
                          guides: [(1, high), (0.5, (low + high) / 2), (0, low)].map {
                              LineGraph.Guide(position: $0.0, label: MetricFormat.disk(UInt64($0.1)))
                          })
                    .frame(height: 130)
                HStack {
                    Text(first.date.formatted(date: .abbreviated, time: .shortened))
                    Spacer()
                    Text(last.date.formatted(date: .abbreviated, time: .shortened))
                }
                .font(.system(size: 9)).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Available space, from \(MetricFormat.disk(first.usable)) to \(MetricFormat.disk(last.usable))")
        }
    }
}

struct KeyValue: View {
    let label: String
    let value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).monospacedDigit()
        }.font(.callout)
    }
}
