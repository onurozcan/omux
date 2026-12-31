import Combine
import SwiftUI

/// A button of the header that names itself while there is room, and is its symbol when there isn't.
private struct HeaderButtonLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title).font(.system(size: 11, weight: .medium)).fixedSize()
            }
            Image(systemName: symbol)
        }
        .padding(.horizontal, 7).frame(height: 22)
        .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

/// The terminal a chat runs in, one click away, and the way back from it. It names where the
/// click goes.
struct TerminalButton: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var peek = TerminalPeek.shared
    let tabID: UUID

    var body: some View {
        let peeking = peek.tabs.contains(tabID)
        Button { peek.toggle(tabID, store: store) } label: {
            HeaderButtonLabel(title: peeking ? "Chat" : "Terminal", symbol: peeking ? "text.bubble" : "terminal")
        }
        .buttonStyle(.plain)
        .help(peeking ? "Show chat (⌥⌘P)" : "Show terminal (⌥⌘P)")
        .accessibilityLabel(peeking ? "Show chat" : "Show terminal")
    }
}

/// The other way to read a session, one click away. It names where the click goes too.
struct ReadingModeButton: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var inspector = SessionInspector.shared

    var body: some View {
        let focus = inspector.layout.focus
        Button { store.switchReadingMode() } label: {
            HeaderButtonLabel(title: focus ? "Review" : "Focus", symbol: focus ? "list.bullet.rectangle" : "scope")
        }
        .buttonStyle(.plain)
        .help(focus ? "Switch to Review, with the right panel beside the chat" : "Switch to Focus, the chat by itself")
        .accessibilityLabel(focus ? "Switch to Review" : "Switch to Focus")
    }
}

/// Only explicit gestures add context to a prompt. Nothing here submits it.
@MainActor
final class PromptShelf: ObservableObject {
    static let shared = PromptShelf()
    @Published private(set) var items: [UUID: [PromptContext]] = [:]
    let focus = PassthroughSubject<UUID, Never>()
    /// A letter for a session's message box, typed while its conversation had the keyboard.
    let typed = PassthroughSubject<(UUID, String), Never>()

    func add(_ context: PromptContext, to id: UUID) {
        var list = items[id] ?? []
        if let index = list.firstIndex(where: { $0.id == context.id }) { list[index] = context }
        else { list.append(context) }
        items[id] = list
        focus.send(id)
    }

    func remove(_ context: PromptContext, from id: UUID) {
        items[id]?.removeAll { $0.id == context.id }
    }

    func clear(_ id: UUID) {
        if items[id] != nil { items[id] = nil }
    }

    func reuse(_ prompt: String, in id: UUID) {
        let draft = ComposeDrafts.text[id] ?? ""
        if draft != prompt {
            ComposeDrafts.text[id] = draft.isEmpty ? prompt : draft + "\n\n" + prompt
            ComposeDrafts.version += 1
            ComposeDrafts.save()
        }
        focus.send(id)
    }
}

struct AddContextButton: View {
    @ObservedObject private var shelf = PromptShelf.shared
    let target: UUID
    let title: String
    let context: PromptContext

    var body: some View {
        let included = shelf.items[target]?.contains(context) == true
        Button { shelf.add(context, to: target) } label: {
            Label(included ? "Added to prompt" : title, systemImage: included ? "checkmark" : "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(10)
        .disabled(included)
        .help("Attach to the next draft. Review it before sending.")
    }
}

struct TurnChangesPanel: View {
    let turn: TurnReview
    let theme: Theme
    @State private var selection = 0

    var body: some View {
        let file = turn.files[selection]
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("This turn").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                Button("All changes") { SessionInspector.shared.turn = nil }
                    .buttonStyle(PromptButtonStyle()).fixedSize()
                    .help("Leave the recorded turn and show current Git changes")
            }
            .panelHeader()
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(turn.files.indices, id: \.self) { index in
                        let item = turn.files[index]
                        Button { selection = index } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text").foregroundStyle(.secondary)
                                Text(item.name).font(.system(size: 12, weight: selection == index ? .medium : .regular))
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 2)
                                Stat(added: item.added, removed: item.removed)
                            }
                            .padding(.horizontal, 8).frame(height: 30)
                            .background(.primary.opacity(selection == index ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(item.path)
                    }
                }
            }
            .frame(height: CGFloat(min(turn.files.count, 5) * 32))
            .padding(7)
            Hairline()
            Text(file.path).lineLimit(1).truncationMode(.head).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10).help(file.path)
            ScrollView {
                let lines = file.patch.components(separatedBy: "\n")
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { index in
                        let line = lines[index]
                        let tint: Color = line.hasPrefix("+") ? Palette.done : line.hasPrefix("-") ? Palette.error : .clear
                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(line.hasPrefix("@@") ? Color.secondary : Color.primary)
                            .textSelection(.enabled)
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(tint.opacity(0.12))
                    }
                }
            }
            .id(file.id)
            .frame(maxHeight: .infinity)
            AddContextButton(target: turn.tabID, title: "Add diff to prompt",
                             context: .diff(path: file.path, patch: file.patch))
        }
        .background(theme.surface)
    }
}
