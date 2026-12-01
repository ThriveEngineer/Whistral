//
//  AudioCaptureEngine.swift
//  Whistral
//
//  Captures microphone audio and delivers 16 kHz mono Float32 chunks to the
//  transcription controller, plus a smoothed level (0...1) for the HUD meters.
//

import AVFoundation
import Foundation
import os.log
import Accelerate

final class AudioCaptureEngine: NSObject {

    static let targetSampleRate: Double = 16000
    static let targetChannelCount: AVAudioChannelCount = 1

    /// Created lazily in start() and released in stop() so the audio engine
    /// (and its internal buffers) don't sit in memory while idle.
    private var engine: AVAudioEngine?

    /// Called from a realtime audio thread with converted 16 kHz mono samples.
    var onAudio: (([Float32]) -> Void)?
    /// Called from the audio thread with a smoothed 0...1 input level.
    var onLevel: ((Float) -> Void)?
    /// Called on the main queue when the audio hardware reconfigures
    /// (default device changed, sample rate change, ...) mid-capture.
    var onInterrupted: (() -> Void)?

    private var isCapturing = false
    private var workItem: DispatchWorkItem?
    private var configObserver: NSObjectProtocol?

    func start() throws {
        guard !isCapturing else { return }

        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else {
            self.engine = nil
            throw AudioCaptureError.noInputDevice
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: Self.targetChannelCount,
            interleaved: false
        ) else {
            self.engine = nil
            throw AudioCaptureError.conversionFailed
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            self.engine = nil
            throw AudioCaptureError.conversionFailed
        }

        let tapFormat = inputFormat
        // macOS 27.0 deprecated installTap(onBus:bufferSize:format:block:) in
        // favor of installTapOnBus:bufferSize:format:error:block: (Swift refines
        // it to __installTap, throwing instead of taking an NSError out-param).
        // Same tap semantics otherwise — same block type, same removeTap
        // lifetime; installation failures now surface as a thrown error instead
        // of silently leaving no tap installed.
        do {
            try engine.inputNode.__installTap(onBus: 0, bufferSize: 2048, format: tapFormat, error: ()) { [weak self] buffer, _ in
                self?.handleBuffer(buffer, converter: converter, targetFormat: targetFormat)
            }
        } catch {
            self.engine = nil
            throw error
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            // Walk the tap back so a failed start can't leak it, and release
            // the engine so it doesn't linger after a failed start.
            input.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
            throw error
        }
        isCapturing = true

        // If the audio hardware reconfigures mid-session (default device or
        // rate change), the tap format and converter go stale; end the held
        // session gracefully instead of feeding the engine garbage.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self, weak engine] _ in
            guard let self, let engine, self.isCapturing, self.engine === engine else { return }
            self.stop()
            self.onInterrupted?()
        }
    }

    func stop() {
        guard isCapturing else { return }
        isCapturing = false
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        // Release the engine so its buffers and audio units are freed while idle.
        self.engine = nil
    }

    var capturing: Bool { isCapturing }

    // MARK: - Conversion

    private func handleBuffer(_ buffer: AVAudioPCMBuffer,
                              converter: AVAudioConverter,
                              targetFormat: AVAudioFormat) {
        guard let channelData = buffer.floatChannelData else { return }

        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }

        // Input level for the waveform meters (hardware-rate mono average
        // across all channels). Uses vDSP for the sum-of-squares across all
        // channels instead of per-sample Swift loops — faster and lower
        // memory pressure on the realtime audio thread.
        let channelCount = Int(buffer.format.channelCount)
        var sumSq: Float = 0
        for ch in 0..<channelCount {
            let ptr = channelData[ch]
            var partial: Float = 0
            vDSP_svesq(ptr, 1, &partial, vDSP_Length(frames))
            sumSq += partial
        }
        let rms = sqrt(sumSq / Float(max(channelCount * frames, 1)))
        let level = min(1, pow(rms * 6.0, 0.6))
        onLevel?(level)

        let ratio = Self.targetSampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(frames) * ratio) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
        var conversionError: NSError?
        var inputConsumed = false

        let status = converter.convert(to: outBuffer, error: &conversionError) { _, outStatus in
            if inputConsumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            inputConsumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        if let conversionError {
            os_log("Audio conversion error: %{public}@", type: .error, String(describing: conversionError))
            return
        }

        guard status != .error, let outData = outBuffer.floatChannelData else { return }
        let outFrames = Int(outBuffer.frameLength)
        guard outFrames > 0 else { return }

        let samples = Array(UnsafeBufferPointer(start: outData[0], count: outFrames))
        onAudio?(samples)
    }
}

enum AudioCaptureError: LocalizedError {
    case noInputDevice
    case conversionFailed

    var errorDescription: String? {
        switch self {
        case .noInputDevice:
            return "No microphone found. Connect a microphone and try again."
        case .conversionFailed:
            return "Whistral could not set up audio processing for this microphone. Try choosing a different input device in System Settings > Sound."
        }
    }
}
