import AppKit
import Carbon.HIToolbox
import SwiftUI
import ServiceManagement

struct Shortcut: Codable, Equatable {
    var code: UInt32
    var modifiers: UInt32
    static let keys: [(String, UInt32)] = {
        let functionCodes: [UInt32] = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let codes: [UInt32] = [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6,29,18,19,20,21,23,22,26,28,25]
        return functionCodes.enumerated().map { ("F" + String($0.offset+1), $0.element) } +
            zip(letters, codes).map { (String($0.0), $0.1) }
    }()
    var valid: Bool {
        guard let label = Self.keys.first(where: { $0.1 == code })?.0 else { return false }
        return label.count > 1 || modifiers != 0
    }
}

private let hotKeySignature: OSType = 0x4D536874
private func receiveHotKey(_ next: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var key = EventHotKeyID()
    let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
    guard result == noErr, key.signature == hotKeySignature, let mode = CaptureMode(rawValue: Int(key.id)) else {
        return OSStatus(eventNotHandledErr)
    }
    let hotKeys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
    DispatchQueue.main.async { hotKeys.action?(mode) }
    return noErr
}

final class HotKeys {
    var action: ((CaptureMode) -> Void)?
    private var handler: EventHandlerRef?
    private var refs: [CaptureMode: EventHotKeyRef] = [:]
    private(set) var values: [CaptureMode: Shortcut] = [:]
    private(set) var issues: [String] = []
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), receiveHotKey, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        for mode in CaptureMode.allCases {
            if let data = defaults.data(forKey: "hotKey.\(mode.rawValue)"),
               let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data) {
                do { try set(shortcut, for: mode) }
                catch { issues.append(mode.title + "：" + error.localizedDescription) }
            }
        }
    }
    deinit {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
    func set(_ key: Shortcut?, for mode: CaptureMode) throws {
        if let key {
            if values[mode] == key { return }
            guard handler != nil, key.valid else { throw ShotError("请选择功能键，或为字母和数字添加修饰键。") }
            guard !values.values.contains(key) else { throw ShotError("这个快捷键已分配给其他截图方式。") }
            var newRef: EventHotKeyRef?
            let id = EventHotKeyID(signature: hotKeySignature, id: UInt32(mode.rawValue))
            let status = RegisterEventHotKey(key.code, key.modifiers, id, GetApplicationEventTarget(), 0, &newRef)
            guard status == noErr, let newRef else { throw ShotError("系统未能注册此快捷键（\(status)），请换一个。") }
            if let old = refs[mode] { UnregisterEventHotKey(old) }
            refs[mode] = newRef
            values[mode] = key
            defaults.set(try JSONEncoder().encode(key), forKey: "hotKey.\(mode.rawValue)")
        } else {
            if let ref = refs.removeValue(forKey: mode) { UnregisterEventHotKey(ref) }
            values.removeValue(forKey: mode)
            defaults.removeObject(forKey: "hotKey.\(mode.rawValue)")
        }
    }
}

struct ShortcutRow: View {
    let mode: CaptureMode
    let hotKeys: HotKeys
    @State var code: Int
    @State var modifiers: UInt32
    @State var message = ""
    init(mode: CaptureMode, hotKeys: HotKeys) {
        self.mode = mode
        self.hotKeys = hotKeys
        _code = State(initialValue: hotKeys.values[mode].map { Int($0.code) } ?? -1)
        _modifiers = State(initialValue: hotKeys.values[mode]?.modifiers ?? 0)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(mode.title)
                Picker("", selection: $code) {
                    Text("未设置").tag(-1)
                    ForEach(Shortcut.keys, id: \.1) { name, value in Text(name).tag(Int(value)) }
                }.labelsHidden().frame(width: 84)
                ForEach([( "⌘", cmdKey), ("⌥", optionKey), ("⌃", controlKey), ("⇧", shiftKey)], id: \.0) { glyph, flag in
                    Toggle(glyph, isOn: Binding(get: { modifiers & UInt32(flag) != 0 }, set: { on in
                        if on { modifiers |= UInt32(flag) } else { modifiers &= ~UInt32(flag) }
                    })).toggleStyle(.button).disabled(code < 0)
                }
                Button("应用") {
                    do {
                        try hotKeys.set(code < 0 ? nil : Shortcut(code: UInt32(code), modifiers: modifiers), for: mode)
                        message = "已应用"
                    } catch { message = error.localizedDescription }
                }
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .onChange(of: code) { _, _ in message = "" }
        .onChange(of: modifiers) { _, _ in message = "" }
    }
}

struct PreferencesView: View {
    let hotKeys: HotKeys
    @State private var login = SMAppService.mainApp.status
    @State private var error = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("全局快捷键").font(.headline)
            Text("单独使用 F1–F20 时，取消全部修饰键。").font(.callout)
            ForEach(CaptureMode.allCases, id: \.self) { mode in ShortcutRow(mode: mode, hotKeys: hotKeys) }
            ForEach(hotKeys.issues, id: \.self) { Text($0).font(.caption) }
            Divider()
            Toggle("登录 Mac 时启动 MouseShot", isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: { enabled in
                do {
                    if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    error = ""
                } catch let problem { error = problem.localizedDescription }
                login = SMAppService.mainApp.status
            }))
            if login == .requiresApproval {
                Button("在系统设置中允许登录项") { SMAppService.openSystemSettingsLoginItems() }
            }
            if !error.isEmpty { Text(error).font(.caption) }
        }.padding(20).frame(minWidth: 430, alignment: .leading)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login = SMAppService.mainApp.status }
    }
}
