// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import Foundation
import os

/// Low-latency CoreAudio pull-based PCM player using AVAudioSourceNode + ring buffer.
final class AudioPlayerEngine: @unchecked Sendable {
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var ringLock = os_unfair_lock_s()

    // Interleaved Float32 ring buffer (~170ms capacity at 48kHz stereo)
    private let capacitySamples = 16384
    private var ring: [Float]
    private var readIndex = 0
    private var writeIndex = 0
    private var availableSamples = 0
    private var channels = 2
    private var sampleRate: Double = 48000
    private var localMuted = false
    private var observersRegistered = false

    init() {
        ring = [Float](repeating: 0, count: 16384)
    }

    func configure(sampleRate: Int32, channels: Int32) {
        let sr = Double(sampleRate > 0 ? sampleRate : 48000)
        let ch = Int(channels > 0 ? channels : 2)

        DispatchQueue.main.async { [weak self] in
            self?.setupEngineOnMain(sampleRate: sr, channels: ch)
        }
    }

    private func setupEngineOnMain(sampleRate: Double, channels: Int) {
        stopOnMain()
        self.sampleRate = sampleRate
        self.channels = channels

        os_unfair_lock_lock(&ringLock)
        readIndex = 0
        writeIndex = 0
        availableSamples = 0
        os_unfair_lock_unlock(&ringLock)

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setPreferredSampleRate(sampleRate)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
        } catch {
            // Continue with default session settings
        }

        registerObserversIfNeeded()

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: false
        ) else { return }

        let newEngine = AVAudioEngine()
        let chCount = channels
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let frames = Int(frameCount)
            let needed = frames * chCount

            os_unfair_lock_lock(&self.ringLock)
            let muted = self.localMuted
            let avail = self.availableSamples
            if muted || avail < chCount {
                if muted && avail > 0 {
                    // Drain buffer while muted so unmuting has zero stale lag
                    let drop = min(avail, needed)
                    self.readIndex = (self.readIndex + drop) % self.capacitySamples
                    self.availableSamples -= drop
                }
                os_unfair_lock_unlock(&self.ringLock)
                for buf in abl {
                    if let ptr = buf.mData {
                        memset(ptr, 0, Int(buf.mDataByteSize))
                    }
                }
                return noErr
            }

            let framesToRead = min(frames, avail / chCount)
            for f in 0..<framesToRead {
                for c in 0..<min(chCount, abl.count) {
                    let sample = self.ring[self.readIndex]
                    self.readIndex = (self.readIndex + 1) % self.capacitySamples
                    if let mData = abl[c].mData {
                        mData.assumingMemoryBound(to: Float.self)[f] = sample
                    }
                }
            }
            self.availableSamples -= framesToRead * chCount
            os_unfair_lock_unlock(&self.ringLock)

            // Zero-fill any remaining frames if buffer underran
            if framesToRead < frames {
                for c in 0..<min(chCount, abl.count) {
                    if let mData = abl[c].mData {
                        let ptr = mData.assumingMemoryBound(to: Float.self)
                        for f in framesToRead..<frames {
                            ptr[f] = 0
                        }
                    }
                }
            }
            return noErr
        }

        newEngine.attach(node)
        newEngine.connect(node, to: newEngine.mainMixerNode, format: format)
        newEngine.mainMixerNode.outputVolume = 1.0
        newEngine.prepare()

        do {
            try newEngine.start()
            self.engine = newEngine
            self.sourceNode = node
        } catch {
            self.engine = nil
            self.sourceNode = nil
        }
    }

    func setLocalMuted(_ muted: Bool) {
        os_unfair_lock_lock(&ringLock)
        localMuted = muted
        os_unfair_lock_unlock(&ringLock)
    }

    func enqueuePCM(samples: UnsafePointer<Int16>, frameCount: Int, channels: Int) {
        let count = frameCount * channels
        guard count > 0 else { return }
        let scale: Float = 1.0 / 32768.0

        os_unfair_lock_lock(&ringLock)
        // If latency builds beyond ~65ms (6400 samples @ 48kHz stereo), drop oldest samples
        let maxLatencySamples = 6400
        if availableSamples + count > maxLatencySamples {
            let overflow = (availableSamples + count) - maxLatencySamples
            let drop = min(availableSamples, (overflow / max(1, channels)) * max(1, channels))
            readIndex = (readIndex + drop) % capacitySamples
            availableSamples -= drop
        }

        let writable = min(count, capacitySamples - availableSamples)
        for i in 0..<writable {
            ring[writeIndex] = Float(samples[i]) * scale
            writeIndex = (writeIndex + 1) % capacitySamples
        }
        availableSamples += writable
        os_unfair_lock_unlock(&ringLock)
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.stopOnMain()
        }
    }

    private func stopOnMain() {
        if let eng = engine {
            eng.stop()
            if let node = sourceNode {
                eng.detach(node)
            }
        }
        engine = nil
        sourceNode = nil
    }

    private func registerObserversIfNeeded() {
        guard !observersRegistered else { return }
        observersRegistered = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteOrInterruption),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteOrInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
    }

    @objc private func handleAudioRouteOrInterruption() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let eng = self.engine else { return }
            if !eng.isRunning {
                try? AVAudioSession.sharedInstance().setActive(true)
                try? eng.start()
            }
        }
    }
}
