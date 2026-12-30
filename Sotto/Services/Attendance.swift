import AppKit

/// Whether anybody can see the pill and reach the keys. While the screen is
/// locked, the Mac sleeps or another user is at it, no dictation goes on.
@MainActor
final class Attendance {
    private var watches: [(NotificationCenter, NSObjectProtocol)] = []

    init(_ controller: DictationController, _ captions: CaptionsController? = nil) {
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping @MainActor (DictationController) -> Void) {
            watches.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak controller] _ in
                MainActor.assumeIsolated { if let controller { act(controller) } }
            }))
        }
        let screen = DistributedNotificationCenter.default(), mac = NSWorkspace.shared.notificationCenter
        // Captions on their own are for whoever watches: they rest, and go on by themselves. A meeting goes on.
        for (center, gone, back, why) in [
            (screen as NotificationCenter, .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"), .locked),
            (mac, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, .otherUser),
            (mac, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, .asleep),
            // Not every Mac locks at once, and open sound would keep this one awake behind dark displays.
            (mac, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .dark),
        ] as [(NotificationCenter, Notification.Name, Notification.Name, CaptionsController.Absence)] {
            on(center, gone) { [weak captions] _ in captions?.pause(for: why) }
            on(center, back) { [weak captions] _ in captions?.isBack(from: why) }
        }
        on(screen, .init("com.apple.screenIsLocked")) { $0.leftAlone(.locked) }
        on(screen, .init("com.apple.screenIsUnlocked")) { $0.isBack(from: .locked) }
        on(mac, NSWorkspace.sessionDidResignActiveNotification) { $0.leftAlone(.otherUser) }
        on(mac, NSWorkspace.sessionDidBecomeActiveNotification) { $0.isBack(from: .otherUser) }
        on(mac, NSWorkspace.willSleepNotification) { $0.leftAlone(.asleep) }
        on(mac, NSWorkspace.didWakeNotification) { $0.isBack(from: .asleep) }
    }

    deinit { watches.forEach { $0.0.removeObserver($0.1) } }
}
