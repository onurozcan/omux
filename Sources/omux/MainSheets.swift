import SwiftUI

/// The sheets over the main window, one at a time. Apart from the store, which every view of a
/// session or project watches: opening a sheet draws none of them again.
@MainActor
final class Sheets: ObservableObject {
    static let shared = Sheets()

    @Published var quickSwitcher = false
    @Published var conversationSearch = false
    @Published var recentSessions = false
    @Published var remoteProject = false
    /// What the New Remote Project sheet starts with, when asked for with a machine and folder.
    var remoteDraft: (host: String, folder: String) = ("", "")
    @Published var welcome = false
    @Published var editingTabID: UUID?
    @Published var editingGroupID: UUID?
    /// The project a "New Session in Worktree" sheet is open for.
    @Published var newWorktreeGroupID: UUID?
    var newWorktreeProvider: SessionProvider?
}

extension View {
    /// Shows the sheet that is asked for.
    func sheets(_ store: Store) -> some View { modifier(MainSheets(store: store)) }
}

private struct MainSheets: ViewModifier {
    @ObservedObject private var sheets = Sheets.shared
    let store: Store

    func body(content: Content) -> some View {
        content
            .sheet(item: $sheets.newWorktreeGroupID) { sheet(WorktreeSheet(groupID: $0)) }
            .sheet(isPresented: $sheets.quickSwitcher) { sheet(WorkspaceSwitcher()) }
            .sheet(isPresented: $sheets.conversationSearch) { sheet(ConversationSearchView()) }
            .sheet(isPresented: $sheets.recentSessions) { sheet(RecentSessionsSheet()) }
            .sheet(isPresented: $sheets.remoteProject) { sheet(RemoteProjectSheet()) }
            .sheet(isPresented: $sheets.welcome) { sheet(WelcomeSheet()) }
            .sheet(item: $sheets.editingTabID) { sheet(TabEditSheet(tabID: $0)) }
            .sheet(item: $sheets.editingGroupID) { sheet(GroupEditSheet(groupID: $0)) }
    }

    private func sheet(_ content: some View) -> some View { content.environmentObject(store).sheetSurface()
    }
}
