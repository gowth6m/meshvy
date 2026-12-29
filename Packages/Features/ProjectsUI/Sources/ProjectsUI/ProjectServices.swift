import AppKit
import Foundation
import ProjectKit
import UserNotifications

/// Every open project's engine, so a coordinator can reach another project's
/// coordinator. Both projects must allow it in their settings.
final class EngineDirectory: ProjectDirectory, @unchecked Sendable {
    private let lock = NSLock()
    private var engines: [String: ProjectEngine] = [:]

    func add(_ engine: ProjectEngine, id: String) { lock.withLock { engines[id] = engine } }
    func remove(_ id: String) { _ = lock.withLock { engines.removeValue(forKey: id) } }
    /// Every open engine, for other apps over MCP.
    func all() -> [ProjectEngine] { lock.withLock { Array(engines.values) } }

    func peers(of id: String) async -> [(id: String, name: String)] {
        let others = lock.withLock { engines.filter { $0.key != id } }
        var peers: [(id: String, name: String)] = []
        for engine in others.values {
            let state = await engine.state
            if state.settings.crossProjectMessages && !state.isArchived {
                peers.append((state.id, state.settings.name))
            }
        }
        return peers.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func deliver(_ text: String, from id: String, fromName: String, to target: String) async -> Bool {
        guard target != id, let engine = lock.withLock({ engines[target] }) else { return false }
        return await engine.receive(fromProject: fromName, text)
    }
}

/// Posts a macOS notification when a project reaches a moment its settings
/// ask about, and opens that thread when the notification is clicked.
@MainActor
final class ProjectNotifier: NSObject, UNUserNotificationCenterDelegate {
    private weak var model: ProjectsModel?
    private var authorized = false
    private var asked = false

    /// Bundled apps only: UNUserNotificationCenter needs a bundle identifier.
    private var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    func changes(from before: ProjectState, to after: ProjectState, in project: ProjectHandle, model: ProjectsModel?) {
        self.model = model
        let prefs = after.settings.notifications
        guard !after.isArchived else { return }
        if prefs.onlyInBackground && NSApp?.isActive == true { return }

        for thread in after.threads {
            let old = before.threads.first { $0.id == thread.id }
            let newMessages = thread.messages.dropFirst(old?.messages.count ?? 0)
            guard let latest = newMessages.last(where: { ($0.author.kind == .thread || $0.author.kind == .system) && $0.kind != .turnLog }) else { continue }
            let title = "\(after.settings.name) · \(thread.title)"
            if prefs.needsYou, latest.kind == .decision || latest.kind == .error || latest.update == .needsYou {
                post(title: title, body: latest.kind == .error ? "The thread stopped: \(latest.text)" : Markdown.plain(latest.text),
                     project: after.id, thread: thread.id)
            } else if prefs.ready, latest.update == .ready {
                post(title: title, body: Markdown.plain(latest.text), project: after.id, thread: thread.id)
            } else if prefs.finished, latest.update == .result {
                post(title: title, body: Markdown.plain(latest.text), project: after.id, thread: thread.id)
            }
        }
        if prefs.coordinatorReplies {
            let fresh = after.coordinator.messages.dropFirst(before.coordinator.messages.count)
            if let reply = fresh.last(where: { $0.author.kind == .coordinator && ($0.kind == .text || $0.kind == .decision) }) {
                post(title: after.settings.name, body: Markdown.plain(reply.text), project: after.id, thread: Conversation.coordinatorID)
            }
        }
    }

    /// Asks macOS for permission, once, when a project first wants to notify.
    func requestAuthorization() {
        guard available, !asked else { return }
        asked = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in self.authorized = granted }
        }
    }

    private func post(title: String, body: String, project: String, thread: String) {
        guard available else { return }
        requestAuthorization()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(body.prefix(240))
        content.sound = .default
        content.userInfo = ["project": project, "thread": thread]
        let request = UNNotificationRequest(identifier: "\(project).\(thread)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let project = info["project"] as? String
        let thread = info["thread"] as? String
        Task { @MainActor in
            if let project { self.model?.open(project: project, thread: thread) }
            NSApp.activate(ignoringOtherApps: true)
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
