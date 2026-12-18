// Lucian UX/UI Prompt #453 · MIT License (c) 2026 Seokwoooo · https://lucianlabs.dev/uxui-prompt/#453
import SwiftUI

private struct ThinkingStar: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 12, y: 1.6))
        p.addCurve(to: CGPoint(x: 22.4, y: 12), control1: CGPoint(x: 12.8, y: 6.9), control2: CGPoint(x: 17.1, y: 11.2))
        p.addCurve(to: CGPoint(x: 12, y: 22.4), control1: CGPoint(x: 17.1, y: 12.8), control2: CGPoint(x: 12.8, y: 17.1))
        p.addCurve(to: CGPoint(x: 1.6, y: 12), control1: CGPoint(x: 11.2, y: 17.1), control2: CGPoint(x: 6.9, y: 12.8))
        p.addCurve(to: CGPoint(x: 12, y: 1.6), control1: CGPoint(x: 6.9, y: 11.2), control2: CGPoint(x: 11.2, y: 6.9))
        p.closeSubpath()
        return p.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

struct ThinkingIndicator: View {
    let active: Bool
    let trace: String
    let seconds: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = AIPreferences.current.expand
    @State private var start = Date()
    @State private var finish: Date?
    @State private var sweep = false

    private var dark: Bool { scheme == .dark }
    private var ink: Color { dark ? Color(red: 244/255, green: 240/255, blue: 232/255) : Color(red: 22/255, green: 21/255, blue: 27/255) }
    private var secondary: Color { dark ? ink.opacity(0.68) : Color(red: 87/255, green: 83/255, blue: 95/255) }
    private var muted: Color { dark ? ink.opacity(0.42) : Color(red: 142/255, green: 138/255, blue: 151/255) }
    private var accent: Color { dark ? Color(red: 183/255, green: 164/255, blue: 1) : Color(red: 106/255, green: 87/255, blue: 242/255) }
    private var label: String { active ? "思考中…" : seconds.map { "已思考 \($0) 秒" } ?? "思考过程" }


    private var star: some View {
        TimelineView(.animation(minimumInterval: 1/60, paused: reduced || (!active && finish == nil))) { clock in
            let elapsed = max(0, (finish ?? clock.date).timeIntervalSince(start))
            let phase = (elapsed / 2.4).truncatingRemainder(dividingBy: 1)
            let angle = phase * 360
            let scale = 1 - 0.44 * min(phase, 1 - phase)
            let progress = settle(clock.date)
            let target = ceil((angle + 25) / 90) * 90
            ThinkingStar().fill(active ? accent : muted).frame(width: 18, height: 18)
                .rotationEffect(.degrees(reduced || (!active && finish == nil) ? 0 : angle + (target - angle) * progress))
                .scaleEffect(reduced || (!active && finish == nil) ? 1 : scale + (1 - scale) * progress)
        }
    }

    private func settle(_ date: Date) -> Double {
        guard let finish else { return 0 }
        let x = min(1, max(0, date.timeIntervalSince(finish) / 0.75))
        var low = 0.0, high = 1.0
        for _ in 0..<12 {
            let t = (low + high) / 2
            let v = 0.9 * t * (1-t) * (1-t) + 1.5 * t * t * (1-t) + t * t * t
            if v < x { low = t } else { high = t }
        }
        let t = (low + high) / 2
        return 4.35 * t * (1-t) * (1-t) + 3 * t * t * (1-t) + t * t * t
    }

    private var title: some View {
        Text(label).font(.subheadline.weight(.medium)).foregroundStyle(active && !reduced ? muted : secondary)
            .overlay {
                if active && !reduced {
                    GeometryReader { box in
                        LinearGradient(stops: [.init(color: muted, location: 0.36), .init(color: ink, location: 0.5),
                                               .init(color: muted, location: 0.64)],
                                       startPoint: .init(x: 0, y: 0.41), endPoint: .init(x: 1, y: 0.59))
                            .frame(width: box.size.width * 2.8)
                            .offset(x: sweep ? 0 : -1.8 * box.size.width)
                            .onAppear {
                                sweep = false
                                withAnimation(.timingCurve(0.45, 0, 0.55, 1, duration: 1.9).repeatForever(autoreverses: false)) {
                                    sweep = true
                                }
                            }
                    }.mask(Text(label).font(.subheadline.weight(.medium))).accessibilityHidden(true)
                }
            }
            .id(active)
            .transition(reduced ? .identity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 7)),
                                                          removal: .opacity.combined(with: .offset(y: -7))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 8) {
                    star
                    title
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(secondary).opacity(0.75)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(reduced ? nil : .timingCurve(0.3, 1.5, 0.5, 1, duration: 0.45), value: expanded)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(label).accessibilityValue(expanded ? "已展开" : "已折叠")
                .accessibilityAction(.escape) { expanded = false }
                .onKeyPress(.escape) {
                    guard expanded else { return .ignored }
                    expanded = false
                    return .handled
                }
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if trace.isEmpty { Text("等待模型返回思考内容…") }
                    else if !AIPreferences.current.markdown { Text(trace).textSelection(.enabled) }
                    else {
                        let markdown = ChatMarkdown(trace)
                        markdown
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .animation(reduced ? nil : .timingCurve(0.3, 1.4, 0.5, 1, duration: 0.55).delay(0.08),
                                       value: markdown.blocks.count)
                    }
                }
                .font(.footnote).lineSpacing(3).foregroundStyle(active ? secondary : muted)
                .padding(.leading, 17).overlay(alignment: .leading) {
                    Rectangle().fill(ink.opacity(dark ? 0.16 : 0.17)).frame(width: 1.5)
                }.padding(.leading, 8).padding(.vertical, 4)
                .transition(reduced ? .identity : .opacity.combined(with: .offset(y: -4)))
            }
        }
        .animation(reduced ? nil : .timingCurve(0.3, 0.9, 0.3, 1, duration: 0.5), value: expanded)
        .animation(reduced ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.5), value: active)
        .onChange(of: active) { _, running in
            expanded = AIPreferences.current.expand
            if running { start = Date(); finish = nil }
            else {
                if !reduced { finish = Date() }
                UIAccessibility.post(notification: .announcement, argument: label)
            }
        }
        .task(id: finish) {
            guard finish != nil else { return }
            try? await Task.sleep(for: .milliseconds(760))
            if !Task.isCancelled { finish = nil }
        }
    }
}
