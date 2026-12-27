import SwiftUI

/// The conversation lives with the open budget, even if the sheet is dismissed.
@MainActor @Observable
private final class BudgetConversation {
    struct Turn: Identifiable {
        let id = UUID()
        let question: String
        var answer = ""
        var failure: String?
    }

    private(set) var turns: [Turn] = []
    private var session = UUID()
    private var request: Task<Void, Never>?
    var sending: Bool { request != nil }
    var draft = ""

    func send(using connection: ActualChat) {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sending, !question.isEmpty, question.utf16.count <= 4000 else { return }
        draft = ""
        let index = turns.count
        turns.append(Turn(question: question))
        request = Task {
            do {
                try await connection.ask(question, session: session) { [weak self] text in
                    guard !Task.isCancelled, let self else { return }
                    self.turns[index].answer += text
                }
            } catch {
                guard !Task.isCancelled else { return }
                turns[index].failure = (error as? ChatFailure ?? .unavailable).localizedDescription
            }
            if !Task.isCancelled { request = nil }
        }
    }

    func stop() {
        guard let request else { return }
        request.cancel()
        self.request = nil
        turns[turns.count - 1].failure = "Reply stopped."
    }

    func reset() {
        stop()
        turns.removeAll()
        draft = ""
        session = UUID()
    }
}

struct AskActualButton: View {
    let budget: String
    @State private var conversation = BudgetConversation()
    @State private var showing = false
    @State private var connection: ActualChat?

    var body: some View {
        Button("Ask Actual", systemImage: "bubble.left.and.text.bubble.right") {
            connection = ActualChat.saved(for: budget)
            showing = true
        }
        .accessibilityIdentifier("budget.askActual")
        .sheet(isPresented: $showing) {
            NavigationStack {
                if let connection {
                    ChatSheet(chat: conversation, connection: connection)
                } else {
                    ChatSetup(budget: budget) { self.connection = $0 }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Close") { showing = false } }
                        }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .chatConnectionChanged)) { _ in
            conversation.reset()
            connection = ActualChat.saved(for: budget)
        }
    }
}

private extension Notification.Name {
    static let chatConnectionChanged = Notification.Name("ActualNative.ChatConnectionChanged")
}

struct ChatSetup: View {
    let budget: String
    var connected: (ActualChat) -> Void = { _ in }
    @State private var code = ""
    @State private var current: ActualChat?
    @State private var error: String?
    @State private var checking = false
    @State private var confirmRemoval = false

    var body: some View {
        ThemedForm {
            Section {
                Label("Ask Actual", systemImage: "bubble.left.and.text.bubble.right.fill")
                    .font(.title2.bold()).foregroundStyle(ActualTheme.accent)
                Text("Ask about spending, balances and transactions in the synced copy of this budget. Chat can’t edit your budget.")
            }
            if let current {
                Section("Connected") {
                    Label(current.endpoint.host ?? "Hermes", systemImage: "checkmark.circle.fill")
                    Button("Disconnect", role: .destructive) { confirmRemoval = true }
                        .confirmationDialog("Remove the chat key from this device?", isPresented: $confirmRemoval) {
                            Button("Disconnect", role: .destructive) {
                                do {
                                    try current.forget()
                                    self.current = nil
                                    error = nil
                                    NotificationCenter.default.post(name: .chatConnectionChanged, object: nil)
                                } catch { self.error = error.localizedDescription }
                            }
                        } message: { Text("This won’t erase conversations stored by Hermes.") }
                }
            } else {
                Section {
                    SecureField("Pairing code", text: $code)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("chat.code")
                    if let host = (try? ActualChat(code: code, budget: budget))?.endpoint.host {
                        LabeledContent("Server", value: host)
                    }
                    Button {
                        checking = true
                    } label: {
                        if checking { ProgressView() } else { Text("Connect to Hermes") }
                    }.disabled(code.isEmpty || checking)
                } header: { Text("Private connection") } footer: {
                    Text("Paste the full pairing code from your own server. The key stays in this device’s Keychain.")
                }.disabled(checking)
            }
            if let error { Section { Text(error).foregroundStyle(ActualTheme.negative) } }
            Section("Privacy") {
                Text("Connecting sends this budget’s file ID to your chat server. When you ask a question, Hermes stores the conversation and sends your question and relevant financial data to OpenRouter and its model provider. Only connect to a server you trust.")
            }
        }
        .navigationTitle("Budget chat").navigationBarTitleDisplayMode(.inline)
        .onAppear { current = ActualChat.saved(for: budget) }
        .task(id: checking) {
            guard checking else { return }
            defer { checking = false }
            do {
                let chat = try ActualChat(code: code, budget: budget)
                try await chat.check()
                try Task.checkCancellation()
                try chat.save()
                code = ""
                error = nil
                current = chat
                NotificationCenter.default.post(name: .chatConnectionChanged, object: nil)
                connected(chat)
            } catch {
                if !Task.isCancelled { self.error = (error as? ChatFailure ?? .unavailable).localizedDescription }
            }
        }
    }
}

private struct ChatSheet: View {
    @Bindable var chat: BudgetConversation
    let connection: ActualChat
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @FocusState private var composing: Bool
    @State private var confirmNew = false
    @State private var followsBottom = true

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if chat.turns.isEmpty { suggestions }
                    ForEach(chat.turns) { turn in
                        VStack(alignment: .leading, spacing: 14) {
                            Text(verbatim: turn.question)
                                .foregroundStyle(ActualTheme.onAccent)
                                .padding(.horizontal, 16).padding(.vertical, 11)
                                .background(ActualTheme.accent, in: RoundedRectangle(cornerRadius: 19))
                                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 32)
                            if !turn.answer.isEmpty {
                                Text(verbatim: turn.answer).textSelection(.enabled).lineSpacing(3)
                            }
                            if let failure = turn.failure {
                                Text(failure).font(.callout).foregroundStyle(.secondary)
                                Button("Edit question") { chat.draft = turn.question; composing = true }
                                    .disabled(chat.sending)
                            } else if turn.answer.isEmpty {
                                HStack { ProgressView(); Text("Checking your budget…").foregroundStyle(.secondary) }
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(20).frame(maxWidth: 680).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY < 120
            } action: { _, nearEnd in followsBottom = nearEnd }
            .onChange(of: chat.turns.count, initial: true) { _, count in
                if count > 0 { reader.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: chat.turns.last?.answer) { _, _ in
                if followsBottom { reader.scrollTo("end", anchor: .bottom) }
            }
            .safeAreaInset(edge: .bottom) { composer }
        }
        .background(ActualTheme.background)
        .navigationTitle("Ask Actual").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("New chat", systemImage: "square.and.pencil") { confirmNew = true }
                    .disabled(chat.turns.isEmpty && chat.draft.isEmpty)
                    .confirmationDialog("Start a new chat?", isPresented: $confirmNew) {
                        Button("New chat") { chat.reset() }
                    } message: { Text("This clears the conversation on this device. Hermes keeps its own history.") }
            }
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.largeTitle).foregroundStyle(ActualTheme.accent)
            Text(model.overview?.budgetName ?? "Your budget").font(.title.bold())
            Text("Ask about your synced budget. Recent edits may take a minute to appear.")
                .foregroundStyle(.secondary).padding(.bottom, 8)
            suggestion("Where did my money go in " + model.selectedMonth.formatted(.dateTime.month(.wide).year()) + "?", "chart.pie")
            suggestion("Which categories are over budget this month?", "exclamationmark.circle")
            suggestion("What were my largest purchases last month?", "cart")
        }.padding(.top, 30)
    }

    private func suggestion(_ question: String, _ symbol: String) -> some View {
        Button { chat.draft = question; composing = true } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 24)
                Text(question).multilineTextAlignment(.leading).foregroundStyle(Color.primary)
                Spacer()
                Image(systemName: "arrow.up.left").font(.footnote)
            }.padding(16).background(ActualTheme.surface, in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            let tooLong = chat.draft.utf16.count > 4000
            if tooLong { Text("Shorten your question to 4,000 characters.").font(.caption) }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask about your budget", text: $chat.draft, axis: .vertical)
                    .focused($composing).lineLimit(1...5).padding(.leading, 10).padding(.vertical, 11)
                if chat.sending {
                    Button("Stop", systemImage: "stop.fill") { chat.stop() }
                } else {
                    Button("Send", systemImage: "arrow.up") {
                        composing = false
                        chat.send(using: connection)
                    }.disabled(tooLong || chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.glassProminent).controlSize(.large)
            .padding(6).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28))
            Text("Hermes • Read only • Check important figures in Actual").font(.caption2).foregroundStyle(.secondary)
        }.padding(.horizontal, 14).padding(.bottom, 6).frame(maxWidth: 680)
    }
}
