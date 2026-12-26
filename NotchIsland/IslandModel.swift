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
    /// The hardware notch. On a screen without one: zero width, and the menu bar's height.
    @Published var notch: CGSize
    /// Without a notch (MacBook Neo, iMac, external displays) the island is a floating pill.
    @Published var hasNotch: Bool
    /// A full-screen app covers the island's screen. Only tracked without a notch.
    @Published var fullScreen = false
    /// Extra distance from the top edge, for trying the floating island on a Mac with a notch.
    var debugInset: CGFloat = 0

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

    init(notch: CGSize, hasNotch: Bool) {
        self.notch = notch
        self.hasNotch = hasNotch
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

    /// What the closed island shows, most urgent first.
    var activity: Activity? {
        if ringing { return .timerDone }
        if let flash { return flash }
        if showsTimerBubble { return .music }  // the timer has its own bubble
        if timer.isRunning, Prefs.showTimer { return .timer }
        if media.isPlaying, Prefs.showMusic { return .music }
        return nil
    }

    /// Floating, a running timer sits in a second bubble next to the music.
    var showsTimerBubble: Bool {
        !hasNotch && !ringing && flash == nil && timer.isRunning && Prefs.showTimer && media.isPlaying && Prefs.showMusic
    }

    /// Floating and idle, a small pill marks where the island is, unless the user hid it.
    var showsIdlePill: Bool { !hasNotch && Prefs.idleStyle != .hidden }
    var showsIdleBattery: Bool { !hasNotch && Prefs.idleStyle == .battery && battery.hasBattery }

    /// Out of the way of a full-screen app; only the timer's alarm still comes through.
    var isConcealed: Bool { !hasNotch && fullScreen && Prefs.hideInFullScreen && !ringing }

    func tapped() {
        guard !isOpen, !ringing else { return }  // the ringing island has its own buttons
        isOpen = true
    }

    // MARK: Geometry

    var topRadius: CGFloat { isOpen || ringing ? 14 : hasNotch ? 6 : 0 }
    var bottomRadius: CGFloat { isOpen || ringing ? 28 : hasNotch ? 10 : pillHeight / 2 }
    /// The open island's top row: beside the notch, or a row of its own.
    var headerHeight: CGFloat { hasNotch ? notch.height : 32 }

    // The floating pill, before and after the user's size setting.
    var pillScale: CGFloat { hasNotch ? 1 : Prefs.islandScale }
    var pillHeight: CGFloat { 20 * pillScale }
    static let bubbleGap: CGFloat = 4

    /// Distance from the screen's top edge: the closed pill is centered in the menu bar.
    var topGap: CGFloat {
        guard !hasNotch else { return 0 }
        return debugInset + (isOpen || ringing ? 5 : max(2, (notch.height - pillHeight) / 2))
    }

    /// By the timer's full length, so the pill doesn't change width while it counts down.
    private var timerTextWidth: CGFloat { timer.total >= 3600 ? 54 : timer.total >= 600 ? 40 : 31 }
    var bubbleWidth: CGFloat { (timerTextWidth + 17) * pillScale }

    private var pillWidth: CGFloat {
        func percent(_ level: Int) -> CGFloat { level >= 100 ? 86 : 78 }
        switch activity {
        case .music: return 60
        case .timer: return timerTextWidth + 45
        case .timerDone: return 104
        case .charging, .lowBattery: return percent(battery.level)
        case .bluetooth:
            guard let e = btEvent, e.connected else { return 128 }
            return e.battery.map(percent) ?? 112
        case nil: return showsIdleBattery ? percent(battery.level) + 6 : 44
        }
    }

    static let openBody = CGSize(width: 640, height: 146)
    static let mirrorBody = CGSize(width: 340, height: 196)
    /// The ringing island: the notch row plus a row for the message and buttons.
    /// Content flanks the notch (like iPhone's island), so it can sit at mid-height.
    static let alarmSide: CGFloat = 196
    static let alarmExtra: CGFloat = 30
    /// Stands in for the notch's height when the ringing island floats.
    static let floatingAlarmRow: CGFloat = 26

    func sideWidth(for a: Activity) -> CGFloat {
        switch a {
        case .music: return notch.height + 16
        case .timer, .timerDone: return 74
        case .charging, .lowBattery: return 64
        case .bluetooth: return 84
        }
    }

    /// The island with its timer bubble, if there is one.
    var size: CGSize {
        var s = mainSize
        if showsTimerBubble, !isOpen { s.width += Self.bubbleGap + bubbleWidth }
        return s
    }

    /// Full island size, including the flared top corners.
    var mainSize: CGSize {
        if isOpen {
            let body = showMirror && !draggingFiles ? Self.mirrorBody : Self.openBody
            return CGSize(width: body.width + topRadius * 2, height: headerHeight + body.height)
        }
        if ringing {
            return CGSize(width: notch.width + Self.alarmSide * 2 + topRadius * 2, height: (hasNotch ? notch.height : Self.floatingAlarmRow) + Self.alarmExtra)
        }
        if !hasNotch { return CGSize(width: pillWidth * pillScale, height: pillHeight) }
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
