import AppKit
import UserNotifications

/// macOS notifications for sessions you aren't looking at. Clicking one opens its session.
/// Only works when omux runs as an app bundle: the notification center traps in a bare
/// binary (`swift run`), so there it does nothing.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private let center: UNUserNotificationCenter? =
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil

    /// What a notification can be answered with, without opening the session.
    enum Question {
        case permission(PermissionRequest)
        case choices(AgentQuestions)

        /// The titles of its buttons, or none when it is better looked at: a long command, a change
        /// to a file, several questions.
        @MainActor var buttons: [String] {
            switch self {
            case .permission(let request):
                return request.brief ? [request.approval, request.denial].compactMap { $0 } : []
            case .choices(let input):
                guard input.form == nil, input.prompts.count == 1, let prompt = input.prompts.first, !prompt.multiple, !prompt.secret else { return [] }
                let choices = prompt.choices.map(\.label)
                return (2...4).contains(choices.count) && choices.allSatisfy { $0.count <= 40 } ? choices : []
            }
        }
    }

    /// What each session's notification asks. Its token goes with the notification: an answer to an
    /// older one counts for nothing.
    private(set) var asked: [UUID: (token: String, question: Question)] = [:]
    private var categories: [UUID: UNNotificationCategory] = [:]

    /// Call before launch finishes, so a click on a notification reaches us.
    func activate() {
        center?.delegate = self
    }

    /// Notes what a session asks, and gives the token its notification carries. nil without buttons.
    func ask(_ id: UUID, _ question: Question?) -> String? {
        categories[id] = nil
        guard let question, !question.buttons.isEmpty else { asked[id] = nil; return nil }
        let token = UUID().uuidString
        asked[id] = (token, question)
        // On a locked Mac nothing is allowed.
        let actions = question.buttons.enumerated().map { UNNotificationAction(identifier: String($0), title: $1, options: .authenticationRequired) }
        categories[id] = UNNotificationCategory(identifier: token, actions: actions, intentIdentifiers: [])
        return token
    }

    /// A button of a notification was pressed. When the session asks something else by now, or
    /// nothing, it is opened instead: nothing is answered that wasn't read.
    func answer(_ id: UUID, token: String?, button: Int, in store: Store) {
        guard let token, let asked = asked[id], asked.token == token, asked.question.buttons.indices.contains(button) else { return store.reveal(id) }
        self.asked[id] = nil
        switch asked.question {
        case .permission(let request):
            let allows = asked.question.buttons[button] == request.approval
            if !store.answerPermission(id, request: request, choice: allows ? .allow : .deny) { store.reveal(id) }
        case .choices(let input):
            guard !input.sending, let prompt = input.prompts.first, store.answer(input, with: button, for: prompt, in: id) else { return store.reveal(id) }
        }
    }

    /// The macOS alert sounds, by name, plus "Default".
    nonisolated static let sounds = ["Default", "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    /// Plays the sound chosen in Settings. Sound-only notifications are just this.
    func playSound() {
        let name = UserDefaults.standard.string(forKey: Prefs.notifySound) ?? ""
        let sound = NSSound(named: name.isEmpty || name == "Default" ? "Glass" : name) ?? NSSound(named: "Glass")
        sound?.play()
    }

    /// Shows a notification for a session, replacing the one it showed before.
    /// With "sound only" in Settings, plays the sound and shows nothing.
    func post(tabID: UUID, title: String, subtitle: String?, body: String, question: Question? = nil) {
        let token = ask(tabID, question)
        let soundOnly = UserDefaults.standard.string(forKey: Prefs.notifyStyle) == "sound"
        let customSound = (UserDefaults.standard.string(forKey: Prefs.notifySound) ?? "").isEmpty == false
            && UserDefaults.standard.string(forKey: Prefs.notifySound) != "Default"
        if soundOnly || customSound { playSound() }
        guard let center, !soundOnly else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle, !subtitle.isEmpty { content.subtitle = subtitle }
        content.body = body
        // A custom sound is played above, as the notification can't play system sounds by name.
        content.sound = customSound ? nil : .default
        content.threadIdentifier = tabID.uuidString
        content.userInfo = ["tabID": tabID.uuidString, "token": token ?? ""]
        if let token { content.categoryIdentifier = token }
        let request = UNNotificationRequest(identifier: tabID.uuidString, content: content, trigger: nil), known = Set(categories.values)
        Task {
            guard await isAuthorized(center) else { return }
            if token != nil {
                center.setNotificationCategories(known)
                // They are there once they can be read back: a notification posted before has no buttons.
                _ = await center.notificationCategories()
            }
            try? await center.add(request)
        }
    }

    /// Removes a session's notification from Notification Center once you've seen the session.
    func clear(tabID: UUID) {
        asked[tabID] = nil
        categories[tabID] = nil
        center?.removeDeliveredNotifications(withIdentifiers: [tabID.uuidString])
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        guard let center else { return .denied }
        return await center.notificationSettings().authorizationStatus
    }

    /// Asks now, for the welcome sheet. Returns the resulting status.
    func requestAuthorization() async -> UNAuthorizationStatus {
        guard let center else { return .denied }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        return await center.notificationSettings().authorizationStatus
    }

    /// Asks for permission the first time there is something to show, not at launch.
    private func isAuthorized(_ center: UNUserNotificationCenter) async -> Bool {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return true
        case .notDetermined: return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default: return false
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// omux only posts for sessions you aren't watching, so show them even while it's in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo, token = info["token"] as? String, action = response.actionIdentifier
        guard let raw = info["tabID"] as? String, let id = UUID(uuidString: raw) else { return }
        await MainActor.run {
            if let button = Int(action) { self.answer(id, token: token, button: button, in: .shared) } else { Store.shared.reveal(id) }
        }
    }
}
