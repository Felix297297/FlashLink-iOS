// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import Foundation

final class AudioPlayerEngine {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var audioFormat: AVAudioFormat?
    private let lock = NSLock()
    private var queuedBuffers = 0
    private var localMuted = false
    private var started = false

    func configure(sampleRate: Int32, channels: Int32) {
        lock.lock()
        defer { lock.unlock() }
        stopLocked()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setPreferredSampleRate(Double(sampleRate))
        try? session.setPreferredIOBufferDuration(0.005)
        try? session.setActive(true)

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(sampleRate),
            channels: AVAudioChannelCount(channels),
            interleaved: false
        ) else { return }

        audioFormat = format
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        playerNode.volume = localMuted ? 0.0 : 1.0

        do {
            try engine.start()
            playerNode.play()
            started = true
        } catch {
            started = false
        }
    }

    func setLocalMuted(_ muted: Bool) {
        lock.lock()
        localMuted = muted
        playerNode.volume = muted ? 0.0 : 1.0
        lock.unlock()
    }

    func enqueuePCM(samples: UnsafePointer<Int16>, frameCount: Int, channels: Int) {
        lock.lock()
        guard started, engine.isRunning, let format = audioFormat, frameCount > 0, queuedBuffers <= 8 else {
            lock.unlock()
            return
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)) else {
            lock.unlock()
            return
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        guard let floatChannels = buffer.floatChannelData else {
            lock.unlock()
            return
        }

        let scale: Float = 1.0 / 32768.0
        for ch in 0..<channels {
            let dst = floatChannels[ch]
            for f in 0..<frameCount {
                dst[f] = Float(samples[f * channels + ch]) * scale
            }
        }

        queuedBuffers += 1
        playerNode.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.queuedBuffers = max(0, self.queuedBuffers - 1)
            self.lock.unlock()
        }
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopLocked()
        lock.unlock()
    }

    private func stopLocked() {
        if started {
            playerNode.stop()
            engine.stop()
            engine.detach(playerNode)
            started = false
        }
        queuedBuffers = 0
    }
}
