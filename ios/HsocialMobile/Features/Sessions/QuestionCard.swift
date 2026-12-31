import SwiftUI

/// 智能体提问：在手机上直接作答。
struct QuestionCard: View {
    let entry: SessionEntry
    let disabled: Bool
    /// nil 表示跳过不答。
    let onSubmit: ([String: JSONValue]?) async -> Bool

    @State private var drafts: [String: QuestionDraft] = [:]
    @State private var busy = false
    @State private var height: CGFloat = 200

    private var questions: [AgentQuestion] { entry.questions ?? [] }
    private func draft(_ q: AgentQuestion) -> QuestionDraft { drafts[q.id] ?? QuestionDraft(q) }
    private func bind(_ q: AgentQuestion) -> Binding<QuestionDraft> { Binding(get: { draft(q) }, set: { drafts[q.id] = $0 }) }
    private var ready: Bool { questions.allSatisfy { draft($0).isReady($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble").foregroundStyle(Theme.attentionDot)
                Text(entry.title ?? "等你回答").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                Spacer()
                if questions.count > 1 { Text("\(questions.count) 个问题").font(.system(size: 12)).foregroundStyle(Theme.ink3) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let message = entry.message, !message.isEmpty { Text(message).font(.system(size: 14)).foregroundStyle(Theme.ink2) }
                    ForEach(questions) { question($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { g in Color.clear.onAppear { height = g.size.height }.onChange(of: g.size.height) { _, h in height = h } })
            }
            .frame(height: min(height, 330))
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            HStack(spacing: 10) {
                Button("跳过") { submit(nil) }.buttonStyle(SecondaryRingButtonStyle(height: 46, radius: 14))
                Button {
                    var out: [String: JSONValue] = [:]
                    for q in questions { if let a = draft(q).answer(q) { out[q.id] = a } }
                    submit(out)
                } label: { Group { if busy { SquareSpinner(size: 14, tint: Theme.onInkFill) } else { Text("提交回答") } }.frame(maxWidth: .infinity) }
                    .buttonStyle(InkButtonStyle())
                    .disabled(!ready)
                    .accessibilityIdentifier("question.submit")
            }
            .disabled(busy || disabled)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.attentionDot, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 16, y: 4)
    }

    private func submit(_ answers: [String: JSONValue]?) {
        guard !busy else { return }
        busy = true
        Haptics.impact()
        Task { _ = await onSubmit(answers); busy = false }
    }

    @ViewBuilder private func question(_ q: AgentQuestion) -> some View {
        let d = bind(q)
        VStack(alignment: .leading, spacing: 8) {
            if let header = q.header, !header.isEmpty { Text(header).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink3) }
            if let prompt = q.prompt, !prompt.isEmpty {
                Text(prompt + (q.required == false ? "（可不填）" : "")).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            if q.isChoice {
                ForEach(q.choices) { o in option(o, on: d.wrappedValue.picked.contains(o.id), multi: q.kind == "multi") { d.wrappedValue.toggle(o.id, in: q) } }
                if q.acceptsCustom { field(q, d, q.kind == "multi" ? "补充其他选项" : "其他，或补充说明") }
            } else if q.kind == "boolean" {
                Picker(q.prompt ?? "", selection: Binding(get: { d.wrappedValue.flag ?? true }, set: { d.wrappedValue.flag = $0 })) { Text("是").tag(true); Text("否").tag(false) }.pickerStyle(.segmented)
            } else {
                field(q, d, q.kind == "number" ? "输入数字" : "输入回答")
            }
        }
        .onAppear { if drafts[q.id] == nil { drafts[q.id] = QuestionDraft(q) } }
    }

    private func option(_ o: AgentQuestion.Option, on: Bool, multi: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptics.select(); action() } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: on ? (multi ? "checkmark.square.fill" : "largecircle.fill.circle") : (multi ? "square" : "circle"))
                    .font(.system(size: 17)).foregroundStyle(on ? Theme.ink : Theme.faint)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(o.label).font(.system(size: 14.5, weight: .medium)).foregroundStyle(Theme.ink)
                        if o.recommended == true { Text("推荐").font(.system(size: 11)).foregroundStyle(Theme.ink3) }
                    }
                    if let text = o.description, !text.isEmpty { Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.ink3) }
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 44)
            .background(on ? Theme.subtle : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Theme.ink.opacity(0.5) : Theme.line, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func field(_ q: AgentQuestion, _ d: Binding<QuestionDraft>, _ hint: String) -> some View {
        Group {
            if q.isSecret == true { SecureField(hint, text: d.custom).textContentType(.oneTimeCode) }
            else { TextField(hint, text: d.custom, axis: .vertical).lineLimit(1...5).keyboardType(q.kind == "number" ? .numbersAndPunctuation : .default) }
        }
        .font(.system(size: 15)).padding(.horizontal, 12).padding(.vertical, 11)
        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// 对话里已经回答过的问题。
struct AnsweredQuestionView: View {
    let entry: SessionEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(entry.status == "answered" ? "你的回答" : "问题已跳过", systemImage: "questionmark.bubble").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink3)
            ForEach(entry.questions ?? []) { q in
                VStack(alignment: .leading, spacing: 2) {
                    Text(q.prompt ?? q.header ?? "").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                    if entry.status == "answered" { Text(entry.answerText(q) ?? "未填写").font(.system(size: 14.5, weight: .medium)).foregroundStyle(Theme.ink) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
    }
}
