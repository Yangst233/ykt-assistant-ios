import SwiftUI

extension ChatEffort {
    static func step(at fraction: CGFloat) -> Self {
        let last = allCases.count - 1
        return allCases[Int((Swift.min(1, Swift.max(0, fraction)) * CGFloat(last)).rounded())]
    }
    var fraction: CGFloat {
        CGFloat(Self.allCases.firstIndex(of: self) ?? 0) / CGFloat(Self.allCases.count - 1)
    }
}

struct EffortSlider: View {
    @Binding var selection: ChatEffort
    @GestureState private var drag: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let inset = min(36, width * 0.15)
            let span = max(1, width - 2 * inset)
            let radius = max(5, min(24, inset - 3))
            let offset = span * (drag ?? selection.fraction)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.blue)
                    .frame(width: radius * 2 + offset, height: radius * 2)
                    .offset(x: inset - radius)
                ForEach(ChatEffort.allCases, id: \.self) { stop in
                    Circle().fill(stop.fraction <= selection.fraction ? Color.white.opacity(0.30) : Color.secondary.opacity(0.45))
                        .frame(width: 12, height: 12)
                        .offset(x: inset + span * stop.fraction - 6)
                }
                Circle().fill(.white)
                    .frame(width: radius * 2 - 8, height: radius * 2 - 8)
                    .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                    .offset(x: inset + offset - radius + 4)
            }
            .frame(width: width, height: proxy.size.height, alignment: .leading)
            .animation(reduced || drag != nil ? nil : .snappy(duration: 0.22), value: offset)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .updating($drag) { event, state, _ in
                    state = min(1, max(0, (event.location.x - inset) / span))
                }
                .onChanged { event in
                    selection = .step(at: (event.location.x - inset) / span)
                }
                .onEnded { event in
                    selection = .step(at: (event.location.x - inset) / span)
                })
        }
        .frame(height: 72)
        .background {
            if #available(iOS 26, *) { Capsule().fill(.clear).glassEffect(.regular, in: Capsule()) }
            else { Capsule().fill(.regularMaterial) }
        }
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("思考强度")
        .accessibilityValue(selection.rawValue)
        .accessibilityAdjustableAction { direction in
            let step = 1 / CGFloat(ChatEffort.allCases.count - 1)
            selection = .step(at: selection.fraction + (direction == .increment ? step : -step))
        }
    }
}

struct ChatFrost: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    var body: some View {
        ZStack {
            if solid {
                Color(uiColor: .systemBackground)
            } else {
                Rectangle().fill(.thickMaterial)
                Color(uiColor: .systemBackground).opacity(0.56)
            }
        }
        .padding(.top, -48)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 48)
                Color.black
            }.padding(.top, -48)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .allowsHitTesting(false)
    }
}

struct EffortPanel: View {
    @Binding var selection: ChatEffort
    @Binding var visible: Bool
    var body: some View {
        VStack(spacing: 14) {
            Button { visible = false } label: {
                HStack(spacing: 6) {
                    Text("DeepSeek").bold()
                    Text(selection.rawValue).foregroundStyle(.secondary)
                    Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(.secondary)
                }.font(.title3).frame(minHeight: 44)
            }.buttonStyle(.plain).accessibilityHint("收起思考强度选择器")
            EffortSlider(selection: $selection)
        }
        .frame(maxWidth: 460).padding(.horizontal, 28).padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background { ChatFrost() }
        .accessibilityAction(.escape) { visible = false }
    }
}
