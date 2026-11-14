import AppKit
import Combine
import ServiceManagement

final class IslandModel: ObservableObject {
    enum Activity: Hashable {
        case music, timer, charging, lowBattery, timerDone, bluetooth
    }

    @Published var isOpen = false {
        didSet {
            if isOpen { shelf.pruneMissing() } else { showMirror = false }
        }
    }
    @Published var showMirror = false {
        didSet { showMirror ? mirror.start() : mirror.stop() }
    }
    @Published private(set) var btEvent: BluetoothMonitor.Event?
    /// Slides the artwork after a swipe, as feedback.
    @Published var nudge: CGFloat = 0
    @Published var dropTargeted = false
    @Published var airDropTargeted = false
    @Published var draggingFiles = false
    @Published private(set) var flash: Activity?
    /// The timer ran out and the alarm is sounding until the user stops it.
    @Published private(set) var ringing = false
    @Published private(set) var ringStarted = Date()
    @Published var notch: CGSize

    let media = MediaController()
    let battery = BatteryMonitor()
    let timer = IslandTimer()
    let shelf = Shelf()
    let bluetooth = BluetoothMonitor()
    let mirror = Mirror()
    private let settings = SettingsWindow()

    private var bag = Set<AnyCancellable>()
    private var flashWork: DispatchWorkItem?
    private let alarm = AlarmSound()
    private var ringTimeout: DispatchWorkItem?
    private var lastLowWarning = 101

    init(notch: CGSize) {
        self.notch = notch
        for child in [media.objectWillChange, battery.objectWillChange, timer.objectWillChange, shelf.objectWillChange] {
            child.receive(on: DispatchQueue.main).sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        }
        battery.onPowerChange = { [weak self] plugged in
            if plugged, Prefs.showBattery { self?.show(.charging, for: 3.5) }
        }
        // Settings changes re-render the island at once.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &bag)
        battery.$level.sink { [weak self] level in self?.checkLow(level) }.store(in: &bag)
        timer.onStart = { TimerNotice.prepare() }
        timer.onFinish = { [weak self] in self?.startAlarm() }
    }

    func startServices() {
        media.start()
        bluetooth.onEvent = { [weak self] e in
            guard Prefs.showBluetooth else { return }
            self?.btEvent = e
            self?.show(.bluetooth, for: 3.5)
        }
        bluetooth.start()
    }

    /// What the closed island shows beside the notch, most urgent first.
    var activity: Activity? {
        if ringing { return .timerDone }
        if let flash { return flash }
        if timer.isRunning, Prefs.showTimer { return .timer }
        if media.isPlaying, Prefs.showMusic { return .music }
        return nil
    }

    // MARK: Geometry

    var topRadius: CGFloat { isOpen || ringing ? 14 : 6 }
    var bottomRadius: CGFloat { isOpen || ringing ? 28 : 10 }
    static let openBody = CGSize(width: 640, height: 146)
    static let mirrorBody = CGSize(width: 340, height: 196)
    /// The ringing island: the notch row plus a row for the message and buttons.
    /// Content flanks the notch (like iPhone's island), so it can sit at mid-height.
    static let alarmSide: CGFloat = 196
    static let alarmExtra: CGFloat = 30

    func sideWidth(for a: Activity) -> CGFloat {
        switch a {
        case .music: return notch.height + 16
        case .timer, .timerDone: return 74
        case .charging, .lowBattery: return 64
        case .bluetooth: return 84
        }
    }

    /// Full island size, including the flared top corners.
    var size: CGSize {
        if isOpen {
            let body = showMirror && !draggingFiles ? Self.mirrorBody : Self.openBody
            return CGSize(width: body.width + topRadius * 2, height: notch.height + body.height)
        }
        if ringing {
            return CGSize(width: notch.width + Self.alarmSide * 2 + topRadius * 2, height: notch.height + Self.alarmExtra)
        }
        let side = activity.map(sideWidth(for:)) ?? 0
        return CGSize(width: notch.width + side * 2 + topRadius * 2, height: notch.height)
    }

    // MARK: Transient activities

    func show(_ a: Activity, for seconds: TimeInterval) {
        flashWork?.cancel()
        flash = a
        let work = DispatchWorkItem { [weak self] in self?.flash = nil }
        flashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Alarm

    private func startAlarm() {
        isOpen = false
        ringStarted = Date()
        ringing = true
        alarm.start()
        TimerNotice.post(minutes: max(1, Int((timer.total / 60).rounded())))
        // Clock gives up eventually too; don't ring forever at an empty desk.
        let w = DispatchWorkItem { [weak self] in self?.stopAlarm() }
        ringTimeout = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: w)
    }

    func stopAlarm() {
        ringTimeout?.cancel()
        alarm.stop()
        TimerNotice.clear()
        ringing = false
    }

    func snooze(minutes: Double) {
        stopAlarm()
        timer.start(minutes: minutes)
    }

    func dismissFlash() {
        flashWork?.cancel()
        flash = nil
    }

    private func checkLow(_ level: Int) {
        guard battery.hasBattery, !battery.pluggedIn else {
            lastLowWarning = 101
            return
        }
        for threshold in [20, 10, 5] where level <= threshold && lastLowWarning > threshold {
            lastLowWarning = threshold
            if Prefs.showBattery { DispatchQueue.main.async { self.show(.lowBattery, for: 4) } }
            return
        }
    }

    func openSettings() {
        isOpen = false
        settings.show(model: self)
    }

    // MARK: Login item

    var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func toggleLaunchAtLogin() {
        do {
            if launchesAtLogin { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            NSLog("NotchIsland: login item: \(error)")
        }
        objectWillChange.send()
    }
}
