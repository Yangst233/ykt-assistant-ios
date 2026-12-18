import SwiftUI

@MainActor
struct ScrollingDanmuView: View {
    @ObservedObject var danmu: ClassroomDanmu
    let topInset: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flights: [Flight] = []

    private struct Flight {
        let isOwn: Bool
        let text: String
        let start: Date
        let lane: Int
    }

    @AppStorage("flightDuration") private var duration = 7.0
    @AppStorage("flightSize") private var fontSize = 16.0
    @AppStorage("flightOpacity") private var opacity = 1.0
    @AppStorage("flightRange") private var area = 3
    @AppStorage("flightBorder") private var borderEnabled = true
    @AppStorage("flightColor") private var ink = "白色"
    @AppStorage("flightLanes") private var maximumLanes = 4
    private var lineHeight: CGFloat { fontSize + 10 }
    private var color: Color {
        switch ink {
        case "黄色": return .yellow
        case "青色": return .cyan
        case "粉色": return .pink
        default: return .white
        }
    }

    var body: some View {
        GeometryReader { bounds in
            let lanes = min(maximumLanes, max(0, Int((bounds.size.height / CGFloat(area) - topInset) / lineHeight)))
            let latest = danmu.messages.last
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || flights.isEmpty)) { timeline in
                Canvas { context, size in
                    for flight in flights where flight.lane < lanes {
                        let progress = timeline.date.timeIntervalSince(flight.start) / duration
                        guard (0..<1).contains(progress) else { continue }
                        let text = Text(flight.text).font(.system(size: fontSize, weight: .semibold))
                        let foreground = context.resolve(text.foregroundColor(color))
                        let outline = context.resolve(text.foregroundColor(.black.opacity(0.85)))
                        let width = foreground.measure(in: CGSize(width: 10_000, height: lineHeight)).width
                        let padding: CGFloat = flight.isOwn ? 5 : 0
                        let x = size.width + padding - (size.width + width + 2 * padding) * CGFloat(progress)
                        let y = topInset + (CGFloat(flight.lane) + 0.5) * lineHeight
                        if flight.isOwn && borderEnabled {
                            let rect = CGRect(x: x - padding, y: y - lineHeight / 2 + 2, width: width + 2 * padding, height: lineHeight - 4)
                            let border = Path(roundedRect: rect, cornerRadius: 4)
                            context.stroke(border, with: .color(.black.opacity(0.8)), lineWidth: 3)
                            context.stroke(border, with: .color(.white), lineWidth: 1)
                        }
                        for offset in [CGPoint(x: -1, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: 0, y: 1)] {
                            context.draw(outline, at: CGPoint(x: x + offset.x, y: y + offset.y), anchor: .leading)
                        }
                        context.draw(foreground, at: CGPoint(x: x, y: y), anchor: .leading)
                    }
                }
            }
            .opacity(opacity)
            .clipped()
            .onChange(of: latest?.id) { _, _ in
                guard let latest else { flights.removeAll(); return }
                guard !reduceMotion else { return }
                let now = Date()
                flights.removeAll { now.timeIntervalSince($0.start) >= duration }
                guard let lane = (0..<lanes).first(where: { lane in
                    !flights.contains { $0.lane == lane }
                }) else { return }
                let text = latest.text.split(whereSeparator: \.isNewline).joined(separator: " ")
                flights.append(Flight(isOwn: latest.isOwn, text: String(text.prefix(80)), start: now, lane: lane))
            }
            .onChange(of: reduceMotion) { _, _ in flights.removeAll() }
            .task(id: flights.last?.start) {
                guard !flights.isEmpty else { return }
                do {
                    try await Task.sleep(for: .seconds(duration))
                    flights.removeAll()
                } catch {}
            }
        }
    }
}
