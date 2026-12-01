//
//  SettingsStore.swift
//  Whistral
//

import AppKit
import Carbon.HIToolbox
import Combine
import Foundation
import SwiftUI

enum TriggerMode: String, CaseIterable, Identifiable {
    case hold = "hold"
    case toggle = "toggle"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hold: return "Hold and speak"
        case .toggle: return "Press to start and stop"
        }
    }

    var helpText: String {
        switch self {
        case .hold: return "Hold the shortcut while you speak, release to insert the text."
        case .toggle: return "Press the shortcut to start, press again to stop."
        }
    }
}

enum InsertionMethod: String, CaseIterable, Identifiable {
    case clipboard = "clipboard"
    case keystrokes = "keystrokes"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .clipboard: return "Paste (recommended)"
        case .keystrokes: return "Simulate keystrokes"
        }
    }
}

enum VoxtralMode: String, CaseIterable, Identifiable {
    case speed = "speed"
    case medium = "medium"
    case quality = "quality"
    case custom = "custom"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .speed:   return "Speed (Fast) -- 240 ms delay"
        case .medium:  return "Medium -- 480 ms delay"
        case .quality: return "Quality (Accurate) -- 720 ms delay"
        case .custom:  return "Custom"
        }
    }
}

/// All persisted user settings. Backed by UserDefaults.
final class SettingsStore: ObservableObject {

    static let shared = SettingsStore()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - Keys

    private enum Key {
        static let hotkeyKeyCode = "hotkey.keyCode"
        static let hotkeyModifiers = "hotkey.modifiers"
        static let triggerMode = "triggerMode"
        static let autoInsert = "autoInsert"
        static let insertionMethod = "insertionMethod"
        static let modelID = "modelID"
        static let transcriptionDelayMs = "transcriptionDelayMs"
        static let launchAtLogin = "launchAtLogin"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let soundFeedback = "soundFeedback"
        static let llmCorrection = "llmCorrection"
        static let llmCorrectionStyle = "llmCorrectionStyle"
        static let llmCorrectionMode = "llmCorrectionMode"
        static let voxtralMode = "voxtralMode"
        static let voiceCommandsEnabled = "voiceCommandsEnabled"
        static let snippetsEnabled = "snippetsEnabled"
        static let snippets = "snippets"
        static let idleUnloadMinutes = "idleUnloadMinutes"
        static let lastSeenVersion = "lastSeenVersion"
        static let transcriptHistory = "transcriptHistory"
    }

    /// Maximum number of transcripts kept in the persisted history.
    static let historyLimit = 100

    // MARK: - Values

    @Published var hotkeyCode: UInt32 = UInt32(kVK_Function) {
        didSet { defaults.set(Int(hotkeyCode), forKey: Key.hotkeyKeyCode); objectWillChange.send() }
    }
    @Published var hotkeyModifiers: UInt64 = 0 {
        didSet { defaults.set(Int(hotkeyModifiers), forKey: Key.hotkeyModifiers); objectWillChange.send() }
    }
    @Published var triggerMode: TriggerMode = .hold {
        didSet { defaults.set(triggerMode.rawValue, forKey: Key.triggerMode); objectWillChange.send() }
    }
    @Published var autoInsert: Bool = true {
        didSet { defaults.set(autoInsert, forKey: Key.autoInsert); objectWillChange.send() }
    }
    @Published var insertionMethod: InsertionMethod = .clipboard {
        didSet { defaults.set(insertionMethod.rawValue, forKey: Key.insertionMethod); objectWillChange.send() }
    }
    @Published var modelID: String = AppModel.defaultModelID {
        didSet { defaults.set(modelID, forKey: Key.modelID); objectWillChange.send() }
    }
    @Published var transcriptionDelayMs: Int = 480 {
        didSet { defaults.set(transcriptionDelayMs, forKey: Key.transcriptionDelayMs); objectWillChange.send() }
    }
    @Published var launchAtLogin: Bool = false {
        didSet { defaults.set(launchAtLogin, forKey: Key.launchAtLogin); objectWillChange.send() }
    }
    @Published var hasCompletedOnboarding: Bool = false {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Key.hasCompletedOnboarding); objectWillChange.send() }
    }
    @Published var soundFeedback: Bool = true {
        didSet { defaults.set(soundFeedback, forKey: Key.soundFeedback); objectWillChange.send() }
    }
    /// Run the on-device Foundation Model to fix grammar and misspeakings.
    @Published var llmCorrection: Bool = true {
        didSet { defaults.set(llmCorrection, forKey: Key.llmCorrection); objectWillChange.send() }
    }
    /// How aggressively the LLM should rewrite the transcript.
    @Published var llmCorrectionStyle: CorrectionStyle = .natural {
        didSet { defaults.set(llmCorrectionStyle.rawValue, forKey: Key.llmCorrectionStyle); objectWillChange.send() }
    }
    /// Speed (low latency) vs Quality (deeper context) for Apple Foundation Model.
    @Published var llmCorrectionMode: CorrectionMode = .speed {
        didSet { defaults.set(llmCorrectionMode.rawValue, forKey: Key.llmCorrectionMode); objectWillChange.send() }
    }
    /// Speed vs Quality preset for Voxtral speech-to-text.
    @Published var voxtralMode: VoxtralMode = .medium {
        didSet { defaults.set(voxtralMode.rawValue, forKey: Key.voxtralMode); objectWillChange.send() }
    }
    /// Voice formatting commands ("new paragraph", "bullet", "comma", …).
    @Published var voiceCommandsEnabled: Bool = true {
        didSet { defaults.set(voiceCommandsEnabled, forKey: Key.voiceCommandsEnabled); objectWillChange.send() }
    }
    /// Snippet / text expansion enabled.
    @Published var snippetsEnabled: Bool = true {
        didSet { defaults.set(snippetsEnabled, forKey: Key.snippetsEnabled); objectWillChange.send() }
    }
    /// User-defined snippets, persisted as JSON.
    @Published var snippets: [Snippet] = [] {
        didSet { persistSnippets(); objectWillChange.send() }
    }
    /// Minutes of dictation idle time after which the speech model is unloaded
    /// from memory. 0 = disabled (default).
    @Published var idleUnloadMinutes: Int = 0 {
        didSet { defaults.set(idleUnloadMinutes, forKey: Key.idleUnloadMinutes); objectWillChange.send() }
    }
    /// Last app version the user has seen (drives the "What's new" sheet).
    /// Empty on the very first launch.
    @Published var lastSeenVersion: String = "" {
        didSet { defaults.set(lastSeenVersion, forKey: Key.lastSeenVersion); objectWillChange.send() }
    }

    private func persistSnippets() {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(snippets) {
            defaults.set(data, forKey: Key.snippets)
        }
    }

    private func restoreSnippets() -> [Snippet] {
        guard let data = defaults.data(forKey: Key.snippets),
              let decoded = try? JSONDecoder().decode([Snippet].self, from: data) else {
            return []
        }
        return decoded
    }

    // MARK: - Transcript history

    /// Persisted transcript history (newest first), capped at `historyLimit`.
    func loadHistory() -> [String] {
        guard let data = defaults.data(forKey: Key.transcriptHistory),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(SettingsStore.historyLimit))
    }

    /// Saves the transcript history as JSON, capped at `historyLimit` entries.
    func saveHistory(_ history: [String]) {
        let capped = Array(history.prefix(SettingsStore.historyLimit))
        if let data = try? JSONEncoder().encode(capped) {
            defaults.set(data, forKey: Key.transcriptHistory)
        }
    }

    func applyVoxtralMode(_ mode: VoxtralMode) {
        voxtralMode = mode
        switch mode {
        case .speed:
            transcriptionDelayMs = 240
        case .medium:
            transcriptionDelayMs = 480
        case .quality:
            transcriptionDelayMs = 720
        case .custom:
            break
        }
    }

    // MARK: - Restore

    func load() {
        if let storedCode = defaults.object(forKey: Key.hotkeyKeyCode) as? Int,
           let storedMods = defaults.object(forKey: Key.hotkeyModifiers) as? Int {
            if storedCode == 49 && storedMods == Int(CGEventFlags.maskAlternate.rawValue) {
                // Migrate previous default (⌥Space) to new default (Fn)
                hotkeyCode = UInt32(kVK_Function)
                hotkeyModifiers = 0
            } else {
                hotkeyCode = UInt32(storedCode)
                hotkeyModifiers = UInt64(storedMods)
            }
        } else {
            hotkeyCode = UInt32(kVK_Function)
            hotkeyModifiers = 0
        }
        triggerMode = (defaults.string(forKey: Key.triggerMode)).flatMap(TriggerMode.init) ?? .hold
        autoInsert = defaults.object(forKey: Key.autoInsert) as? Bool ?? true
        insertionMethod = (defaults.string(forKey: Key.insertionMethod)).flatMap(InsertionMethod.init) ?? .clipboard
        modelID = defaults.string(forKey: Key.modelID) ?? AppModel.defaultModelID
        transcriptionDelayMs = defaults.object(forKey: Key.transcriptionDelayMs) as? Int ?? 480
        launchAtLogin = defaults.object(forKey: Key.launchAtLogin) as? Bool ?? false
        hasCompletedOnboarding = defaults.object(forKey: Key.hasCompletedOnboarding) as? Bool ?? false
        soundFeedback = defaults.object(forKey: Key.soundFeedback) as? Bool ?? true
        llmCorrection = defaults.object(forKey: Key.llmCorrection) as? Bool ?? true
        llmCorrectionStyle = (defaults.string(forKey: Key.llmCorrectionStyle)).flatMap(CorrectionStyle.init) ?? .natural
        llmCorrectionMode = (defaults.string(forKey: Key.llmCorrectionMode)).flatMap(CorrectionMode.init) ?? .speed
        voxtralMode = (defaults.string(forKey: Key.voxtralMode)).flatMap(VoxtralMode.init) ?? (transcriptionDelayMs <= 240 ? .speed : (transcriptionDelayMs == 480 ? .medium : (transcriptionDelayMs == 720 ? .quality : .custom)))
        voiceCommandsEnabled = defaults.object(forKey: Key.voiceCommandsEnabled) as? Bool ?? true
        snippetsEnabled = defaults.object(forKey: Key.snippetsEnabled) as? Bool ?? true
        snippets = restoreSnippets()
        idleUnloadMinutes = defaults.object(forKey: Key.idleUnloadMinutes) as? Int ?? 0
        lastSeenVersion = defaults.string(forKey: Key.lastSeenVersion) ?? ""
    }

    // MARK: - Display

    /// Human-readable shortcut, e.g. "⌥Space" or "F5".
    var hotkeyDisplay: String {
        var out = ""
        let flags = CGEventFlags(rawValue: hotkeyModifiers)
        if flags.contains(.maskCommand) { out += "⌘" }
        if flags.contains(.maskAlternate) { out += "⌥" }
        if flags.contains(.maskControl) { out += "⌃" }
        if flags.contains(.maskShift) { out += "⇧" }
        out += Keys.name(forCode: hotkeyCode)
        return out
    }

    var transcriptionDelayOptions: [Int] {
        [80, 160, 240, 320, 400, 480, 720, 960, 1200, 2400]
    }

    /// Idle-unload choices: 0 = Off, then minutes.
    var idleUnloadOptions: [Int] {
        [0, 5, 10, 15, 30, 60]
    }
}
