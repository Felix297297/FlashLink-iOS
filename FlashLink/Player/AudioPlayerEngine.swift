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
        stop()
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
        localMuted = muted
        playerNode.volume = muted ? 0.0 : 1.0
    }

    func enqueuePCM(samples: UnsafePointer<Int16>, frameCount: Int, channels: Int) {
        guard started, let format = audioFormat, frameCount > 0 else { return }

        lock.lock()
        let backlog = queuedBuffers
        lock.unlock()
        // Drop stale frames if latency builds up (> ~45ms)
        if backlog > 8 { return }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        guard let floatChannels = buffer.floatChannelData else { return }

        let scale: Float = 1.0 / 32768.0
        for ch in 0..<channels {
            let dst = floatChannels[ch]
            for f in 0..<frameCount {
                dst[f] = Float(samples[f * channels + ch]) * scale
            }
        }

        lock.lock()
        queuedBuffers += 1
        lock.unlock()

        playerNode.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.queuedBuffers = max(0, self.queuedBuffers - 1)
            self.lock.unlock()
        }
    }

    func stop() {
        if started {
            playerNode.stop()
            engine.stop()
            engine.detach(playerNode)
            started = false
        }
        lock.lock()
        queuedBuffers = 0
        lock.unlock()
    }
}
