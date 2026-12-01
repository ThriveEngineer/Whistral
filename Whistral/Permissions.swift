//
//  Permissions.swift
//  Whistral
//

import ApplicationServices
import AppKit
import AVFoundation
import Combine
import IOKit.hid

enum PermissionStatus: Equatable {
    case granted
    case denied
    case notDetermined
}

enum Permissions {

    // MARK: - Microphone

    static var microphone: PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    static func requestMicrophone(_ completion: @escaping (PermissionStatus) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async { completion(microphone) }
        }
    }

    // MARK: - Accessibility

    /// Required to observe the dictation shortcut and to insert text
    /// in the frontmost app.
    static var accessibility: PermissionStatus {
        AXIsProcessTrusted() ? .granted : .denied
    }

    /// Asks macOS to show its Accessibility permission prompt.
    static func requestAccessibility() {
        let promptOptions = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(promptOptions)
    }

    // MARK: - Input Monitoring

    /// Required for the global CGEventTap that observes keyboard shortcuts.
    static var inputMonitoring: PermissionStatus {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted:
            return .granted
        case kIOHIDAccessTypeDenied:
            return .denied
        default:
            return .notDetermined
        }
    }

    /// Asks macOS to request permission to listen for keyboard events.
    static func requestInputMonitoring() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    static func openPrivacyPane(_ path: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(path)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Lightweight observable wrapper so SwiftUI views can react to permission changes.
final class PermissionMonitor: ObservableObject {

    static let shared = PermissionMonitor()

    @Published var microphone: PermissionStatus = Permissions.microphone
    @Published var accessibility: PermissionStatus = Permissions.accessibility
    @Published var inputMonitoring: PermissionStatus = Permissions.inputMonitoring

    private var timer: AnyCancellable?
    private var didRequestAccessibility = false
    private var didRequestInputMonitoring = false

    /// Poll interval while any permission is still missing. Fast so the
    /// hotkey activates as soon as the user grants the last one.
    private static let activePollInterval: TimeInterval = 1.0
    /// Once all three permissions are granted they rarely revert, so back
    /// off to a slower poll to reduce idle system-API calls.
    private static let idlePollInterval: TimeInterval = 5.0

    func startPolling() {
        guard timer == nil else { return }
        schedulePoll(after: Self.activePollInterval)
    }

    /// Dedicated background queue for permission polling — the system calls
    /// (AXIsProcessTrusted, IOHIDCheckAccess, AVCaptureDevice.authorizationStatus)
    /// can each take a few ms and should not run on the main run loop.
    private let pollQueue = DispatchQueue(label: "app.whistral.permission-poll")

    private func schedulePoll(after interval: TimeInterval) {
        timer = Timer.publish(every: interval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self else { return }
                // Do the (potentially slow) system API calls off the main thread.
                self.pollQueue.async { [weak self] in
                    guard let self else { return }
                    let newMic = Permissions.microphone
                    let newAX = Permissions.accessibility
                    let newInputMonitoring = Permissions.inputMonitoring
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if newMic != self.microphone { self.objectWillChange.send(); self.microphone = newMic }
                        if newAX != self.accessibility { self.objectWillChange.send(); self.accessibility = newAX }
                        if newInputMonitoring != self.inputMonitoring {
                            self.objectWillChange.send()
                            self.inputMonitoring = newInputMonitoring
                        }
                        // Back off to the idle interval once everything is granted;
                        // speed back up if any permission is later revoked.
                        let allGranted = newMic == .granted && newAX == .granted && newInputMonitoring == .granted
                        let target = allGranted ? Self.idlePollInterval : Self.activePollInterval
                        if interval != target {
                            self.timer?.cancel()
                            self.timer = nil
                            self.schedulePoll(after: target)
                        }
                    }
                }
            }
    }

    func requestMicrophone() {
        Permissions.requestMicrophone { [weak self] status in
            self?.objectWillChange.send()
            self?.microphone = status
        }
    }

    func requestAccessibility() {
        guard accessibility != .granted, !didRequestAccessibility else { return }
        didRequestAccessibility = true
        Permissions.requestAccessibility()
    }

    func requestInputMonitoring() {
        guard inputMonitoring != .granted, !didRequestInputMonitoring else { return }
        didRequestInputMonitoring = true
        Permissions.requestInputMonitoring()
    }
}
