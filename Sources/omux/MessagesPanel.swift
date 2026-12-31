import OmuxCore
import SwiftUI

/// One of the user's messages in a session, and what came of it.
struct OwnMessage: Identifiable, Equatable {
    /// Its place in the conversation.
    let id: Int
    let text: String
    let time: Date?
    var added = 0, removed = 0

    /// The user's messages in a conversation, oldest first. What is `known` of a turn that is over
    /// isn't counted again: older steps lose their text in time.
    static func all(in blocks: [ChatBlock], of tab: UUID, known: [OwnMessage] = []) -> [OwnMessage] {
        let counted = Dictionary(known.dropLast().map { ($0.id, $0) }) { $1 }
        return blocks.filter { $0.kind == .user && $0.pending == nil }.map { block in
            let words = SessionTranscript.ownWords(block.text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var message = OwnMessage(id: block.id, text: words.isEmpty ? block.images.isEmpty ? "Go on" : "Picture" : words, time: block.time)
            if let old = counted[block.id], old.text == message.text { message.added = old.added; message.removed = old.removed; return message }
            for file in TurnReview(tabID: tab, startingAt: block.id, blocks: blocks)?.files ?? [] { message.added += file.added; message.removed += file.removed }
            return message
        }
    }

    /// The day it was sent on: "Today", "Yesterday", "Monday 28 Dec".
    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "Yesterday"
        default: return date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        }
    }

    struct Day: Identifiable, Equatable {
        /// Its first message's place.
        let id: Int
        let name: String?
        var messages: [OwnMessage]
    }

    static func days(_ messages: [OwnMessage], now: Date = Date()) -> [Day] {
        var days: [Day] = []
        for message in messages {
            let name = message.time.map { day($0, now: now) } ?? days.last?.name
            if days.isEmpty || days[days.count - 1].name != name { days.append(Day(id: message.id, name: name, messages: [message])) }
            else { days[days.count - 1].messages.append(message) }
        }
        return days
    }
}

/// The user's own messages in the session, by day: a click shows one in the chat, and each has the
/// way back to it.
struct MessagesPanel: View {
    @EnvironmentObject private var store: Store
    let tabID: UUID
    @State private var model: SessionTranscript?

    var body: some View {
        ZStack {
            if let model { OwnMessages(model: model, tabID: tabID) }
            else if !isAgent { EmptyState(icon: "text.bubble", title: "No messages", detail: "What you write to an agent started with ▶ is listed here, with the way back to each message.") }
            else { Color.clear }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: open)
        .onChange(of: isAgent) { open() }
        .onDisappear {
            if let model { TranscriptModels.shared.hide(model) }
            model = nil
        }
    }

    private var isAgent: Bool { store.tab(tabID).map { store.transcriptProvider(of: $0).isAgent } ?? false }
    fileprivate static func empty(isLong: Bool = false) -> some View {
        EmptyState(icon: "text.bubble", title: isLong ? "No message in view" : "No messages yet",
                   detail: isLong ? "Only the end of this long conversation is shown. What you write now is listed here." : "What you write to the agent is listed here, with the way back to each message.")
    }

    private func open() {
        guard model == nil, isAgent, let tab = store.tab(tabID) else { return }
        let model = TranscriptModels.shared.model(for: tab, provider: store.transcriptProvider(of: tab), claudeFile: { [store, tabID] in store.claudeTranscriptURL(for: tabID) },
                                                  claudeFolder: { [store, tabID] in store.claudeProjectFolderURL(for: tabID) }, codexThread: { [store, tabID] in store.tab(tabID)?.codexThreadID })
        TranscriptModels.shared.show(model)
        self.model = model
    }
}

private struct OwnMessages: View {
    @EnvironmentObject private var store: Store
    @ObservedObject var model: SessionTranscript
    @ObservedObject private var desk = GoBackDesk.shared
    @ObservedObject private var peek = TerminalPeek.shared
    let tabID: UUID
    @State private var messages: [OwnMessage] = []

    var body: some View {
        let chat = SessionViewMode.chatIsUp(tabID, store: store), leaving = desk.leaving[tabID], first = GoBackDesk.offers(tabID, in: store) ? model.firstMessage ?? .max : .max
        VStack(spacing: 0) {
            if messages.isEmpty, model.loaded { MessagesPanel.empty(isLong: model.truncated).frame(maxHeight: .infinity) } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if model.truncated { note("The start of this conversation isn’t shown") }
                        ForEach(OwnMessage.days(messages)) { day in
                            if let name = day.name { note(name).padding(.top, day.id == messages.first?.id ? 0 : 10) }
                            ForEach(day.messages) { message in
                                OwnMessageRow(message: message, leaves: leaving.map { message.id >= $0 } ?? false, asked: desk.open[tabID]?.block == message.id && desk.open[tabID]?.step == .asking,
                                              back: message.id >= first ? { ask(message, in: chat) } : nil) {
                                    if chat { store.conversationJump = ConversationJump(tab: tabID, message: message.id) } else if message.id >= first { ask(message, in: chat) }
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                .defaultScrollAnchor(.bottom)
            }
            // Over a terminal there is no other place for it.
            if !chat { GoBackSlot(tabID: tabID, messages: model.written).padding(8) }
        }
        .onChange(of: model.version, initial: true) {
            let now = OwnMessage.all(in: model.blocks, of: tabID, known: messages)
            if now != messages { messages = now }
        }
    }

    private func ask(_ message: OwnMessage, in chat: Bool) {
        GoBackDesk.shared.ask(tabID, block: message.id, in: store)
        if chat { store.conversationJump = ConversationJump(tab: tabID, message: message.id) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.faint).padding(.horizontal, 10).frame(height: 24)
    }
}

private struct OwnMessageRow: View {
    let message: OwnMessage
    let leaves: Bool
    let asked: Bool
    let back: (() -> Void)?
    let show: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: show) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let time = message.time {
                    Text(time.formatted(date: .omitted, time: .shortened)).font(.system(size: 11).monospacedDigit()).foregroundStyle(WorkspaceStyle.faint).fixedSize()
                }
                Text(message.text).font(.system(size: 13)).foregroundStyle(leaves ? WorkspaceStyle.faint : asked ? WorkspaceStyle.ink : WorkspaceStyle.text)
                    .strikethrough(leaves, color: WorkspaceStyle.faint).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    if message.added > 0 { Text("+\(message.added)").foregroundStyle(WorkspaceStyle.mint) }
                    if message.removed > 0 { Text("−\(message.removed)").foregroundStyle(WorkspaceStyle.red) }
                }
                .font(.system(size: 11).monospacedDigit()).fixedSize()
                .opacity(hovered && back != nil ? 0 : leaves ? 0.6 : 1)
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(asked ? WorkspaceStyle.selected : hovered ? WorkspaceStyle.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(message.text.count > 40 ? String(message.text.prefix(600)) : "")
        .overlay(alignment: .trailing) {
            if let back, hovered {
                Button(action: back) { Image(systemName: "arrow.uturn.backward").font(.system(size: 11, weight: .medium)) }
                    .buttonStyle(IconButtonStyle(size: 24)).foregroundStyle(WorkspaceStyle.muted).named("Go back to before this message").padding(.trailing, 4)
            }
        }
        .onHover { hovered = $0 }
        .accessibilityAction(named: "Go back to before this message") { back?() }
    }
}
