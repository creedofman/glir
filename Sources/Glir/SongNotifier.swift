import AppKit
import UserNotifications
import GlirCore

/// Optional banner (with the cover) when the song changes. Off by default; asks for permission when first turned on.
@MainActor
final class SongNotifier: NSObject, UNUserNotificationCenterDelegate {
    private let store: LibraryStore
    private let player: PlayerController
    private var lastId: Int64?
    /// Notifications need a real app bundle (not `swift run`).
    static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    init(store: LibraryStore, player: PlayerController) {
        self.store = store
        self.player = player
        super.init()
        if Self.isAvailable { UNUserNotificationCenter.current().delegate = self }
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .playerStateChanged, object: nil)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner])
    }

    /// Asks macOS for permission. `done(true)` when banners are allowed.
    static func requestAccess(_ done: @escaping @MainActor (Bool, String?) -> Void) {
        guard isAvailable else { done(false, "Notifications need the packaged Glir app."); return }
        let c = UNUserNotificationCenter.current()
        c.getNotificationSettings { s in
            if s.authorizationStatus == .denied {
                DispatchQueue.main.async { MainActor.assumeIsolated { done(false, "Notifications for Glir are turned off in System Settings ▸ Notifications.") } }
                return
            }
            c.requestAuthorization(options: [.alert]) { granted, error in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        done(granted, granted ? nil : (error?.localizedDescription ?? "macOS didn't allow notifications for Glir. You can change this in System Settings ▸ Notifications."))
                    }
                }
            }
        }
    }

    @objc private func changed() {
        let id = player.currentTrackId
        defer { lastId = id }
        guard Prefs.songNotifications, Self.isAvailable, let id, id != lastId, player.isPlaying, let t = player.currentTrack else { return }
        let content = UNMutableNotificationContent()
        content.title = t.title
        content.body = [t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " — ")
        if let img = CoverLoader.image(for: t, store: store), let tiff = img.tiffRepresentation,
           let jpeg = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("glir-cover-\(id).jpg")
            if (try? jpeg.write(to: f)) != nil, let att = try? UNNotificationAttachment(identifier: "cover", url: f) { content.attachments = [att] }
        }
        let req = UNNotificationRequest(identifier: "glir.nowplaying", content: content, trigger: nil)   // same id replaces the previous banner
        UNUserNotificationCenter.current().add(req) { e in if let e { log("notification failed: \(e)") } }
    }
}
