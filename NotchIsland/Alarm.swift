import AppKit
import UserNotifications

/// The timer's ring: three chimes, a pause, again, until stopped. Loud enough to notice from
/// across the room, like Clock's timer.
final class AlarmSound {
    static let defaultName = "Glass"

    /// The system alert sounds (/System/Library/Sounds), by name.
    static let available: [String] = {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? []
        return files.filter { $0.hasSuffix(".aiff") }.map { String($0.dropLast(5)) }.sorted()
    }()

    static var chosen: String { UserDefaults.standard.string(forKey: "alarmSound") ?? defaultName }

    private var ticker: Timer?
    private var step = 0

    func start() {
        stop()
        step = 0
        tick()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.tick() }
    }

    func stop() {
        ticker?.invalidate()
        ticker = nil
    }

    static func preview(_ name: String) {
        NSSound(named: name)?.play()
    }

    private func tick() {
        // 7 steps of 0.3 s: chime, chime, chime, then about a second of quiet.
        if step % 7 < 3, let s = NSSound(named: Self.chosen)?.copy() as? NSSound {
            s.play()
        }
        step += 1
    }
}

/// A system notification as well, for when the island is out of sight (another display).
enum TimerNotice {
    private static let id = "notchisland.timer"

    /// Ask once, when a timer starts, so the prompt doesn't land on top of the ring.
    static func prepare() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(minutes: Int) {
        let c = UNUserNotificationCenter.current()
        c.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else { return }
            let n = UNMutableNotificationContent()
            n.title = String(localized: "Time's up")
            n.body = String(localized: "Your \(minutes)-minute timer is done.")
            n.sound = .default
            c.add(UNNotificationRequest(identifier: id, content: n, trigger: nil))
        }
    }

    static func clear() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}
