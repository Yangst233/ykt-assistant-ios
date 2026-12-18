import SwiftUI

struct ChatTurnView: View {
    let turn: SlideThread.Turn
    var active = false
    var partial: AICompletion?
    var elapsed: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                if let names = turn.attachmentNames, !names.isEmpty {
                    Text(names.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                Text(turn.question).textSelection(.enabled).padding(14)
                    .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 20))
                    .padding(.leading, 36)
                MessageActions(text: turn.question, date: turn.sentAt, count: turn.inputTokens, input: true)
            }.frame(maxWidth: .infinity, alignment: .trailing)
            let trace = turn.reasoning ?? partial?.reasoning ?? ""
            let thinking = active && (partial?.text.isEmpty ?? true)
            if thinking || !trace.isEmpty {
                ThinkingIndicator(active: thinking, trace: trace, seconds: turn.thinkingSeconds ?? elapsed)
            }
            if let reply = turn.reply ?? partial?.text, !reply.isEmpty {
                if AIPreferences.current.markdown { ChatMarkdown(reply, streaming: active) }
                else { Text(reply).textSelection(.enabled) }
                if !active {
                    if turn.reply == nil { Text("回答未完成").font(.caption).foregroundStyle(.secondary) }
                    MessageActions(text: reply, date: turn.receivedAt, count: turn.outputTokens, input: false)
                }
            }
        }
    }
}

enum TokenDisplay {
    static func compact(_ count: Int) -> String {
        guard count >= 1000 else { return String(count) }
        let millions = count >= 999_995
        let value = Double(count) / (millions ? 1_000_000 : 1000)
        let format = FloatingPointFormatStyle<Double>.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0...2))
        return value.formatted(format) + (millions ? "M" : "K")
    }
}

private struct MessageActions: View {
    let text: String
    let date: Date?
    let count: Int?
    let input: Bool
    @State private var copied = false

    @State private var showCount = false
    private var tokens: Int { count ?? max(1, (text.utf8.count + 2) / 3) }
    private var label: String { count == nil ? "文字约" : input ? "整轮输入" : "输出" }

    var body: some View {
        HStack(spacing: 8) {
            if let date {
                Text(date, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute().locale(Locale(identifier: "zh_CN")))
            }
            Button { showCount = true } label: {
                Text("\(label) \(TokenDisplay.compact(tokens)) tokens")
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label) \(tokens) tokens")
            .alert("\(label) \(tokens) tokens", isPresented: $showCount) {
                Button("好") {}
            } message: {
                Text(count == nil ? "服务未提供用量，按本条文字估算，不含图片和上下文。" :
                    input ? "服务返回的本轮输入总量，包含图片、提示词和上下文。" : "服务返回的本轮输出总量，可能包含思考消耗。")
            }
            Button {
                UIPasteboard.general.string = text
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.subheadline).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(copied ? "已复制" : input ? "复制问题" : "复制回答")
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}

struct ChatMarkdown: View {
    enum Block {
        case body(String), heading(Int, String), list(String, String), quote(String), code(String), divider
        case table([[String]])
    }
    let blocks: [Block]
    let streaming: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    init(_ text: String, streaming: Bool = false) {
        blocks = Self.parse(text)
        self.streaming = streaming
    }

    static func inline(_ text: String) -> AttributedString {
        // Some providers put whitespace before the closing emphasis delimiter.
        let normalized = text.replacingOccurrences(of: #"\*\*([^\n*]+?)\s+\*\*"#,
                                                  with: "**$1**", options: .regularExpression)
        return (try? AttributedString(markdown: normalized, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    static func parse(_ source: String) -> [Block] {
        let lines = source.components(separatedBy: "\n")
        var output: [Block] = []
        var index = 0
        func cells(_ line: String) -> [String] {
            var value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("|") { value.removeFirst() }
            if value.hasSuffix("|") && !value.hasSuffix("\\|") { value.removeLast() }
            return value.replacingOccurrences(of: "\\|", with: "\u{0}").components(separatedBy: "|").map {
                $0.replacingOccurrences(of: "\u{0}", with: "|")
                    .replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            index += 1
            if line.isEmpty { continue }
            if line.hasPrefix("~~~") || line.hasPrefix("\u{60}\u{60}\u{60}") {
                let fence = String(line.prefix(3))
                let start = index
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { index += 1 }
                output.append(.code(lines[start..<index].joined(separator: "\n")))
                index += 1
            } else if line.contains("|"), index < lines.count, lines[index].contains("|"),
                      cells(lines[index]).allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil }) {
                var rows = [cells(line)]
                index += 1
                while index < lines.count && lines[index].contains("|") {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                output.append(.table(rows))
            } else if ["---", "***", "___"].contains(line) {
                output.append(.divider)
            } else if line.hasPrefix(">") {
                output.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else if let prefix = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                output.append(.heading(line.prefix { $0 == "#" }.count, String(line[prefix.upperBound...])))
            } else if let prefix = line.range(of: #"^(?:[-+*]|\d+[.)])\s+"#, options: .regularExpression) {
                let marker = line[prefix].trimmingCharacters(in: .whitespaces)
                output.append(.list(marker.count == 1 ? "•" : marker, String(line[prefix.upperBound...])))
            } else { output.append(.body(line)) }
        }
        return output
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks.indices, id: \.self) { index in
                block(blocks[index])
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 4)), removal: .identity))
            }
        }.lineSpacing(4).textSelection(.enabled)
            .animation(streaming && !reduced ? .easeOut(duration: 0.16) : nil, value: blocks.count)
    }

    @ViewBuilder private func block(_ value: Block) -> some View {
        switch value {
        case .body(let text): Text(Self.inline(text))
        case .heading(let level, let text):
            Text(Self.inline(text)).font(level == 1 ? .title2 : level == 2 ? .title3 : .headline).bold().padding(.top, 6)
        case .list(let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary)
                Text(Self.inline(text))
            }
        case .quote(let text):
            Text(Self.inline(text)).foregroundStyle(.secondary).padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
        case .divider: Divider()
        case .code(let code):
            ScrollView(.horizontal) {
                Text(verbatim: code).font(.system(.footnote, design: .monospaced)).fixedSize().padding(12)
            }.background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        case .table(let rows):
            let columns = rows.map(\.count).max() ?? 0
            Group {
                if columns <= 2 { table(rows, columns) }
                else { ScrollView(.horizontal) { table(rows, columns).frame(width: CGFloat(columns) * 174) } }
            }.background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func table(_ rows: [[String]], _ columns: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { row in
                if row > 0 { Divider() }
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<columns, id: \.self) { col in
                        Text(Self.inline(col < rows[row].count ? rows[row][col] : ""))
                            .fontWeight(row == 0 ? .semibold : .regular)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(width: columns == 2 && col == 0 ? 104 : nil, alignment: .leading)
                    }
                }.padding(.vertical, 10)
            }
        }.font(.subheadline).padding(.horizontal, 12)
    }
}
