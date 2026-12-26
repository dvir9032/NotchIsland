import AppKit
import IOKit
import SwiftUI

/// The Mac this copy runs on, for showing in the settings. The island's design doesn't depend on
/// the name: IslandController asks the screen itself for a notch, so future models work too.
enum ThisMac {
    /// "MacBook Neo", "MacBook Pro (14-inch, …)"; the bare model identifier if macOS gives no name.
    static let name: String = marketingName ?? identifier

    private static var marketingName: String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data else { return nil }
        let name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        return name.isEmpty ? nil : name
    }

    private static var identifier: String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "Mac" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// The floating island's color. All dark, so the white content stays readable.
enum IslandColor: String, CaseIterable {
    case black, indigo, rose, green

    var color: Color {
        switch self {
        case .black: return .black
        case .indigo: return Color(red: 0.18, green: 0.16, blue: 0.48)
        case .rose: return Color(red: 0.40, green: 0.13, blue: 0.23)
        case .green: return Color(red: 0.09, green: 0.27, blue: 0.16)
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .black: return "Black"
        case .indigo: return "Indigo"
        case .rose: return "Rose"
        case .green: return "Green"
        }
    }
}

/// What the floating island shows when nothing is happening.
enum IdleStyle: String, CaseIterable {
    case handle, hidden, battery

    var title: LocalizedStringKey {
        switch self {
        case .handle: return "Small handle"
        case .hidden: return "Nothing"
        case .battery: return "Battery level"
        }
    }
}

/// User preferences; every switch defaults to on.
enum Prefs {
    private static func flag(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static var showMusic: Bool { flag("showMusic") }
    static var showTimer: Bool { flag("showTimer") }
    static var showBattery: Bool { flag("showBattery") }
    static var showBluetooth: Bool { flag("showBluetooth") }
    static var showMirrorButton: Bool { flag("showMirrorButton") }
    static var hoverDelay: Double { UserDefaults.standard.object(forKey: "hoverDelay") as? Double ?? 0.2 }

    // Only for screens without a notch, where the island floats.
    static var hideInFullScreen: Bool { flag("hideInFullScreen") }
    static var islandColor: IslandColor { IslandColor(rawValue: UserDefaults.standard.string(forKey: "islandColor") ?? "") ?? .black }
    static var idleStyle: IdleStyle { IdleStyle(rawValue: UserDefaults.standard.string(forKey: "idleStyle") ?? "") ?? .handle }
    static var islandScale: CGFloat {
        let s = UserDefaults.standard.object(forKey: "islandScale") as? Double ?? 1
        return CGFloat(min(1.2, max(0.8, s)))
    }
}

struct SettingsView: View {
    @ObservedObject var model: IslandModel
    @AppStorage("showMusic") private var showMusic = true
    @AppStorage("showTimer") private var showTimer = true
    @AppStorage("showBattery") private var showBattery = true
    @AppStorage("showBluetooth") private var showBluetooth = true
    @AppStorage("showMirrorButton") private var showMirrorButton = true
    @AppStorage("hoverDelay") private var hoverDelay = 0.2
    @AppStorage("alarmSound") private var alarmSound = AlarmSound.defaultName
    @AppStorage("hideInFullScreen") private var hideInFullScreen = true
    @AppStorage("islandColor") private var islandColor = IslandColor.black
    @AppStorage("idleStyle") private var idleStyle = IdleStyle.handle
    @AppStorage("islandScale") private var islandScale = 1.0

    var body: some View {
        Form {
            Section {
                LabeledContent("This Mac") { Text(verbatim: ThisMac.name) }
                LabeledContent("Island design") {
                    model.hasNotch ? Text("Around the notch") : Text("Floating pill")
                }
            } footer: {
                Text("Chosen automatically for the screen the island is on.")
            }
            Section {
                Toggle("Music playing", isOn: $showMusic)
                Toggle("Running timer", isOn: $showTimer)
                Toggle("Charging and low battery", isOn: $showBattery)
                Toggle("Bluetooth devices connecting", isOn: $showBluetooth)
            } header: {
                model.hasNotch ? Text("Show beside the notch") : Text("Show in the island")
            }
            if !model.hasNotch {
                Section("Look") {
                    Picker("Color", selection: $islandColor) {
                        ForEach(IslandColor.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("When idle", selection: $idleStyle) {
                        ForEach(IdleStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Slider(value: $islandScale, in: 0.8...1.2, step: 0.05) { Text("Size") }
                    Toggle("Hide in full screen", isOn: $hideInFullScreen)
                }
            }
            Section("Opening") {
                Picker("Hover speed", selection: $hoverDelay) {
                    Text("Fast").tag(0.1)
                    Text("Normal").tag(0.2)
                    Text("Slow").tag(0.45)
                }
                Toggle("Mirror button", isOn: $showMirrorButton)
            }
            Section("Timer") {
                Picker("Alarm sound", selection: $alarmSound) {
                    ForEach(AlarmSound.available, id: \.self) { Text($0).tag($0) }
                }
                .onChange(of: alarmSound) { _, name in AlarmSound.preview(name) }
            }
            Section {
                Toggle("Launch at login", isOn: Binding(get: { model.launchesAtLogin }, set: { _ in model.toggleLaunchAtLogin() }))
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .fixedSize()
    }
}

final class SettingsWindow {
    private var window: NSWindow?

    func show(model: IslandModel) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            w.title = String(localized: "Notch Island Settings")
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
