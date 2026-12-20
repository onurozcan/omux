import Combine
import SwiftUI

struct ReadingModeButton: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var inspector = SessionInspector.shared

    var body: some View {
        let focus = inspector.layout.focus
        Button { store.switchReadingMode() } label: {
            HStack(spacing: 5) {
                Image(systemName: focus ? "scope" : "list.bullet.rectangle")
                ViewThatFits(in: .horizontal) {
                    Text(focus ? "Focus" : "Review").font(.system(size: 11, weight: .medium)).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .padding(.horizontal, 7).frame(height: 22)
            .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(focus ? "Switch to Review and show the inspector" : "Switch to Focus and hide the inspector")
        .accessibilityLabel(focus ? "Switch to Review" : "Switch to Focus")
    }
}

/// Only explicit gestures add context to a prompt. Nothing here submits it.
@MainActor
final class PromptShelf: ObservableObject {
    static let shared = PromptShelf()
    @Published private(set) var items: [UUID: [PromptContext]] = [:]
    let focus = PassthroughSubject<UUID, Never>()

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
                            .background(.primary.opacity(selection == index ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 7))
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
                            .font(.system(size: 11.5, design: .monospaced))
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
        .background(Color(nsColor: theme.background))
    }
}
