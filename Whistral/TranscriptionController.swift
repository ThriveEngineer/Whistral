//
//  TranscriptionController.swift
//  Whistral
//
//  Orchestrates a dictation session: hotkey → HUD → audio capture → engine
//  streaming → final text insertion.
//

import AppKit
import Combine
import Foundation

@MainActor
final class TranscriptionController: NSObject, ObservableObject {

    // MARK: - Dependencies

    let hud = HUDController()
    let audio = AudioCaptureEngine()
    /// The engine that owns the current dictation session, captured at
    /// startSession() so a mid-session model switch in Settings can't reroute
    /// stop()/cancel() to a different engine and strand the old session
    /// (its .final would never arrive and the watchdog would kill the text).
    private var sessionEngine: (any SpeechEngine)?
    private let settings: SettingsStore

    // MARK: - State

    enum SessionPhase: Equatable {
        case idle
        case starting
        case recording
        case finalizing
    }

    @Published private(set) var phase: SessionPhase = .idle
    /// Bumped on every start; stale engine events are ignored.
    private var sessionToken = 0

    /// Latest full text of the current dictation (all segments so far).
    private var currentText = ""
    /// Set when Esc was pressed during recording/finalizing.
    private var cancelled = false
    /// Queued start while the engine is still loading.
    private var pendingStart = false
    /// Re-arm counter for the pending-start watchdog (bumped on modelState
    /// progress so a long download doesn't drop a queued session).
    private var pendingStartWatchdogEpoch = 0
    /// Bundle ID of the app that was frontmost when capture began, so we can
    /// detect focus changes before pasting.
    private var captureFrontmostBundleID: String?

    private var cancellables = Set<AnyCancellable>()

    // MARK: - Sound feedback

    /// Subtle start/stop cues played at session boundaries, per HIG feedback
    /// guidance. Uses standard system sounds only — no bundled assets.
    /// Cancel stays silent on purpose: dropping a dictation needs no fanfare.
    private enum SessionSounds {
        private static var startSound: NSSound? = NSSound(named: NSSound.Name("Tink"))
        private static var stopSound: NSSound? = NSSound(named: NSSound.Name("Pop"))

        static func playStart() { startSound?.play() }
        static func playStop() { stopSound?.play() }

        static func maybePlayStart(enabled: Bool) {
            guard enabled else { return }
            playStart()
        }

        static func maybePlayStop(enabled: Bool) {
            guard enabled else { return }
            playStop()
        }
    }

    init(settings: SettingsStore) {
        self.settings = settings
        super.init()
        wireObservers()
    }

    private func wireObservers() {
        audio.onAudio = { [weak self] samples in
            guard let self, case .recording = self.phase else { return }
            (self.sessionEngine ?? AppModel.shared.activeEngine).sendAudio(samples: samples)
        }
        audio.onLevel = { [weak hud = self.hud] level in
            hud?.reportRawLevel(level)
        }

        NotificationCenter.default.publisher(for: NSNotification.Name("Whistral.escPressed"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.cancel() }
            .store(in: &cancellables)
    }

    // MARK: - Hotkey entry points

    func hotkeyDown() {
        switch settings.triggerMode {
        case .hold:
            startSession()
        case .toggle:
            if phase == .recording || phase == .starting {
                stopSession()
            } else if phase == .idle {
                startSession()
            }
        }
    }

    func hotkeyUp() {
        guard settings.triggerMode == .hold else { return }
        if phase == .recording || phase == .starting {
            stopSession()
        }
    }

    // MARK: - Session lifecycle

    func startSession() {
        guard phase == .idle else { return }
        guard Permissions.microphone == .granted else {
            requestMicrophoneThenStart()
            return
        }
        guard Permissions.accessibility == .granted else {
            showNeedsAccessibility()
            return
        }

        currentText = ""
        cancelled = false
        sessionToken += 1
        // Capture the engine for this session: every session-lifecycle call
        // (sendAudio/start/stop/cancel) goes to this instance, even if the
        // user switches models in Settings mid-session.
        sessionEngine = AppModel.shared.activeEngine

        switch AppModel.shared.engineState {
        case .ready:
            beginCapture()
        case .loading, .bootstrapping, .downloadingModel:
            // Engine is warming up; queue the session to start when ready.
            queuePendingStart()
        case .error(let message):
            hud.showListening()
            hud.update(text: "Engine error: \(message). Check the Engine pane in Settings.")
            phase = .starting
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                if self?.phase == .starting { self?.resetToIdle() }
            }
        case .notInstalled, .stopped:
            // Engine may still be bootstrapping or crashed earlier; ask for a
            // restart and queue the session for when it becomes ready.
            AppModel.shared.ensureEngineRunning()
            queuePendingStart()
        }
    }

    /// Shows the HUD and queues a session start for when the engine is ready.
    /// A progress-aware watchdog clears the queue only when readiness truly
    /// never arrives: any modelState loading/downloading event re-arms the
    /// 30 s window, so legitimate long first-run downloads (queue-deferred
    /// loads) don't drop a session the user already started.
    private func queuePendingStart() {
        pendingStart = true
        phase = .starting
        hud.showListening()
        hud.update(text: "Preparing the speech engine…")
        armPendingStartWatchdog()
    }

    /// (Re)arms the 30 s pending-start watchdog. Re-arming bumps `epoch`,
    /// so previously scheduled timers become no-ops.
    private func armPendingStartWatchdog() {
        pendingStartWatchdogEpoch += 1
        let epoch = pendingStartWatchdogEpoch
        let token = sessionToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 30.0) { [weak self] in
            guard let self else { return }
            guard self.pendingStart, self.pendingStartWatchdogEpoch == epoch,
                  self.sessionToken == token else { return }
            self.pendingStart = false
            if self.phase == .starting {
                self.audio.stop()
                self.phase = .idle
                self.hud.update(text: "The engine is taking too long to start. Try again, or check Settings.")
                AppModel.shared.lastError = "Engine start timed out. Try again; if it keeps happening, check the Engine pane in Settings."
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                    // A session may have started during the message window;
                    // don't bury its HUD.
                    guard let self, self.sessionToken == token, self.phase == .idle else { return }
                    self.hud.hide()
                }
            }
        }
    }

    private func beginCapture() {
        phase = .starting
        hud.showListening()
        captureFrontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        // Assign BEFORE starting capture: a hardware reconfiguration firing in
        // the start()'s observer-registration window must never find a nil
        // handler (callbacks are main-queue, so nothing interleaves inside the
        // synchronous block, but the ordering invariant is held explicitly).
        audio.onInterrupted = { [weak self] in
            self?.handleAudioInterrupt()
        }
        do {
            // Start cue BEFORE the mic opens so the blip is never captured or
            // collides with capture via a playback-driven route change.
            // Tradeoff, accepted deliberately: if audio.start() throws below,
            // the session fails right after a start blip. The zero-overlap
            // alternative (delaying capture until the cue finishes) is
            // rejected — it would add dictation-start latency.
            SessionSounds.maybePlayStart(enabled: settings.soundFeedback)
            try audio.start()
            (sessionEngine ?? AppModel.shared.activeEngine).start(delayMs: settings.transcriptionDelayMs, sessionToken: sessionToken)
            phase = .recording
            scheduleMaxDurationWatchdog()
            if settings.llmCorrection, FoundationModelsCorrector.isAvailable {
                FoundationModelsCorrector.prewarm(
                    style: settings.llmCorrectionStyle,
                    mode: settings.llmCorrectionMode
                )
            }
        } catch {
            hud.update(text: error.localizedDescription)
            phase = .idle
            let token = sessionToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                // A session may have started during the message window;
                // don't bury its HUD.
                guard let self, self.sessionToken == token, self.phase == .idle else { return }
                self.hud.hide()
            }
        }
    }

    /// Audio hardware reconfigured mid-session (device change, rate change).
    /// End the capture and flush what was heard so far — nothing is lost.
    private func handleAudioInterrupt() {
        guard phase == .recording || phase == .starting else { return }
        // Pass the reason through so it survives the showTranscribing() below:
        // the user should still see it during finalization.
        stopSession(finalizingMessage: "Audio input changed; finishing…")
    }

    /// Safety net for a lost hotkey-up in hold mode (Secure Input, tap
    /// disabled by the system, ...): cap dictation at 5 minutes.
    private func scheduleMaxDurationWatchdog() {
        let token = sessionToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 300.0) { [weak self] in
            guard let self, self.sessionToken == token else { return }
            if self.phase == .recording || self.phase == .starting {
                self.stopSession()
            }
        }
    }

    /// Ends the recording and waits for the engine's final text. An optional
    /// reason (e.g. audio interruption) is shown in the HUD during finalization
    /// instead of the default transcribing text.
    func stopSession(finalizingMessage: String? = nil) {
        guard phase == .recording || phase == .starting else { return }
        if phase == .starting {
            // Still never actually started capturing; treat as cancel.
            resetToIdle()
            return
        }
        phase = .finalizing
        audio.stop()
        hud.showTranscribing()
        if let finalizingMessage {
            hud.update(text: finalizingMessage)
        }
        (sessionEngine ?? AppModel.shared.activeEngine).stop()
        // Final text arrives via engine event (didReceiveEvent). A watchdog
        // force-resets if the engine never replies (process death, hang).
        let token = sessionToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 45.0) { [weak self] in
            guard let self, self.phase == .finalizing, self.sessionToken == token else { return }
            AppModel.shared.lastError = "Transcription did not finish, so the dictation ended. Try again."
            self.resetToIdle()
        }
    }

    func cancel() {
        guard phase == .recording || phase == .starting || phase == .finalizing else { return }
        cancelled = true
        audio.stop()
        (sessionEngine ?? AppModel.shared.activeEngine).cancel()
        // Intentionally silent: a cancelled dictation gets no sound cue, only
        // the HUD going away. (resetToIdle() therefore plays nothing here.)
        resetToIdle()
    }

    /// Ends the session and returns to idle. Pass `hideHUD: false` when a
    /// message must stay on the HUD a little longer; the caller hides it then.
    private func resetToIdle(hideHUD: Bool = true) {
        phase = .idle
        pendingStart = false
        // Bump the token so delayed closures that captured an older token
        // (45 s watchdog, LLM correction Task, HUD-hide timers) become no-ops
        // after the reset — a slow correction can no longer deliverText late.
        sessionToken += 1
        // Release the engine captured for this session.
        sessionEngine = nil
        audio.stop() // idempotent; also covers error-driven exits mid-recording
        // Release the on-device LLM corrector sessions so the Foundation
        // Model's memory is freed while idle. They are re-created by prewarm()
        // at the next dictation start.
        if settings.llmCorrection {
            FoundationModelsCorrector.clearSessions()
        }
        if hideHUD {
            hud.hide()
        }
    }

    /// Accessibility is missing: keeps the start path non-blocking (no modal,
    /// no activation — the old `NSAlert.runModal` stalled the main run loop and
    /// stole focus) by riding the message on the HUD like every other state,
    /// with a delayed, token/phase-guarded hide (same pattern as mic denial).
    /// The `Whistral.needsAccessibility` notification this replaced had no
    /// receiver anywhere and is gone.
    private func showNeedsAccessibility() {
        let token = sessionToken
        hud.showListening()
        hud.update(text: "Accessibility access is needed to dictate. Allow it in System Settings > Privacy & Security > Accessibility.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            // A session may have started during the message window;
            // don't bury its HUD.
            guard let self, self.sessionToken == token, self.phase == .idle else { return }
            self.hud.hide()
        }
    }

    private func requestMicrophoneThenStart() {
        phase = .starting
        let token = sessionToken
        hud.showListening()
        hud.update(text: "Microphone access is needed to dictate…")
        Permissions.requestMicrophone { [weak self] status in
            guard let self else { return }
            if status == .granted {
                // The user may have released the hotkey while the system
                // dialog was up (the release ran resetToIdle). Only start if
                // the press is still current.
                guard self.phase == .starting else { return }
                self.phase = .idle
                self.startSession()
            } else {
                if self.phase == .starting { self.phase = .idle }
                self.hud.showListening()
                self.hud.update(text: "Microphone access is needed to dictate. Allow it in System Settings > Privacy & Security > Microphone.")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                    // A session may have started during the message window;
                    // don't bury its HUD.
                    guard let self, self.sessionToken == token, self.phase == .idle else { return }
                    self.hud.hide()
                }
            }
        }
        // In hold mode, a lost key-up (focus switch, tap timeout) would keep
        // the mic on forever; cap every recording session as a safety net.
        scheduleMaxDurationWatchdog()
    }

    // MARK: - Engine events

    func handleEngineEvent(_ event: EngineEvent) {
        switch event {
        case .partial(_, _, let text):
            guard phase == .recording || phase == .starting else { return }
            currentText = text
            hud.update(text: text.isEmpty ? "Start speaking…" : text)

        case .segment, .sessionStarted:
            break

        case .final(let text, let token):
            // Stale finals from an aborted session must not insert into a
            // fresh one: require the current phase AND a matching session
            // token (echoed by the engine on session events).
            guard phase == .finalizing else { return }
            guard token == nil || token == sessionToken else { return }
            insertFinalText(text, token: sessionToken)

        case .cancelled(let token):
            // Same guard: a late 'cancelled' must not kill a live session.
            guard token == nil || token == sessionToken else { return }
            if phase == .finalizing || phase == .starting {
                resetToIdle()
            }

        case .modelState(let state):
            // An engine that stops or errors mid-finalization can never send
            // .final: reset now instead of holding the HUD up until the 45 s
            // watchdog fires. (.stopped during finalizing resets silently;
            // the watchdog remains as backstop.)
            if phase == .finalizing {
                switch state {
                case .stopped, .error:
                    resetToIdle()
                default:
                    break
                }
            }
            // Load/download progress proves the engine is alive: a queued
            // session's watchdog is re-armed instead of firing mid-download.
            if pendingStart {
                switch state {
                case .loading, .downloadingModel:
                    armPendingStartWatchdog()
                default:
                    break
                }
            }
            maybeStartPendingSession()

        case .error(let message):
            if phase == .recording || phase == .finalizing {
                hud.update(text: message)
                let token = sessionToken
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    guard let self, self.sessionToken == token else { return }
                    self.resetToIdle()
                }
            }
            AppModel.shared.lastError = message

        case .ready, .fileTranscript:
            break
        }
    }

    private func insertFinalText(_ text: String, token: Int) {
        guard !cancelled, sessionToken == token else { resetToIdle(); return }

        // This final passed the phase/token guard in handleEngineEvent, so it
        // is current: this is the only place a transcript gets recorded.
        AppModel.shared.recordTranscript(text)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only current, non-empty finals become "the last transcript"; empty
        // abort finals (engine error paths) must not clobber the previous
        // good one.
        if !trimmed.isEmpty {
            AppModel.shared.lastTranscript = trimmed
        }

        // ── LLM correction (Apple Foundation Model, on-device) ─────────────
        // When enabled, run the transcript through the on-device language
        // model to remove fillers, resolve self-corrections ("I meant 11am"),
        // and clean up false starts.  The HUD stays visible while the model
        // runs.  Falls back to the raw transcript on any error.
        if settings.llmCorrection, !trimmed.isEmpty, FoundationModelsCorrector.isAvailable {
            Task { @MainActor in
                // Safety: abort if a newer session started while we were
                // scheduled (e.g. the user pressed the hotkey again fast).
                guard self.sessionToken == token, !self.cancelled else { return }

                // Brief pause so the loading spinner is visible before switching to the broom
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard self.sessionToken == token, !self.cancelled else { return }

                self.hud.showCleaning()
                let status = self.settings.llmCorrectionMode == .speed ? "Quick clean…" : "Cleaning up…"
                self.hud.update(text: status)
                let corrected = await FoundationModelsCorrector.correct(
                    text: trimmed,
                    style: self.settings.llmCorrectionStyle,
                    mode: self.settings.llmCorrectionMode
                )
                // Re-check token after the await — a new session may have
                // started during the async correction call.
                guard self.sessionToken == token, !self.cancelled else { return }
                self.deliverText(corrected, token: token)
            }
        } else {
            deliverText(trimmed, token: token)
        }
    }

    /// Performs the actual insertion/clipboard/HUD flow for a finalised,
    /// optionally corrected transcript.  Called from `insertFinalText`.
    private func deliverText(_ trimmed: String, token: Int) {
        guard !cancelled, sessionToken == token else { resetToIdle(); return }

        // Post-processing pipeline: snippet expansion → voice commands → polish.
        // Runs on the final text (after optional LLM correction) so structural
        // commands and snippets apply to the cleaned transcript.
        let processed = TextPostProcessor.process(
            trimmed,
            snippetsEnabled: settings.snippetsEnabled,
            snippets: settings.snippets,
            voiceCommandsEnabled: settings.voiceCommandsEnabled
        )

        var insertionFailed = false
        if settings.autoInsert, !processed.isEmpty {
            if Permissions.accessibility == .granted {
                if !TextInserter.insert(
                    processed,
                    method: settings.insertionMethod,
                    expectedBundleID: captureFrontmostBundleID
                ) {
                    insertionFailed = true
                }
            } else {
                // Accessibility is missing: the text would be silently dropped.
                insertionFailed = true
            }
        }

        // Subtle completion cue, played only after insertion has been kicked
        // off so sound can never delay the text (NSSound.play is async). It is
        // the "transcription done" cue, so it stays silent on the
        // insertion-failed path (incl. accessibility denied) below.
        if !insertionFailed {
            SessionSounds.maybePlayStop(enabled: settings.soundFeedback)
        }

        if insertionFailed {
            // The transcript lives on in Recent Transcripts; put it on the
            // clipboard so it is not lost, and say so instead of refading the
            // HUD as if nothing happened.
            // Copy-only on purpose: re-attempting insertion (paste's Cmd+V)
            // after a failure would double-paste into the app that failed.
            TextInserter.copyToPasteboard(processed)
            // Ending the session without hiding the HUD: the message below
            // stays up briefly. sessionToken is unchanged, so it guards the
            // delayed hide against a fresh session started in the meantime.
            resetToIdle(hideHUD: false)
            let hideToken = sessionToken
            hud.showListening()
            hud.micLevel = 0 // session is over: flat bars, not a frozen waveform
            hud.update(text: "Insertion failed — transcript copied to clipboard. Press ⌘V to paste.")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let self, self.sessionToken == hideToken, self.phase == .idle else { return }
                self.hud.hide()
            }
        } else {
            resetToIdle()
        }
    }

    private func maybeStartPendingSession() {
        guard pendingStart else { return }
        switch AppModel.shared.engineState {
        case .ready:
            pendingStart = false
            phase = .idle
            startSession()
        case .error(let message):
            // The load failed or the engine crashed while we were queued; bail
            // out visibly instead of waiting for a readiness that never comes.
            pendingStart = false
            audio.stop()
            phase = .starting
            hud.update(text: message)
            AppModel.shared.lastError = message
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                if self?.phase == .starting { self?.resetToIdle() }
            }
        default:
            break
        }
    }
}
