// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import Foundation
import os

/// Low-latency CoreAudio pull-based PCM player using AVAudioSourceNode + jitter-buffered ring buffer.
final class AudioPlayerEngine: @unchecked Sendable {
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var ringLock = os_unfair_lock_s()

    // Interleaved Float32 ring buffer (~340ms capacity at 48kHz stereo)
    private let capacitySamples = 32768
    private var ring: [Float]
    private var readIndex = 0
    private var writeIndex = 0
    private var availableSamples = 0
    private var buffering = true
    private var channels = 2
    private var sampleRate: Double = 48000
    private var localMuted = false
    private var observersRegistered = false

    // 25ms jitter prebuffer (2400 samples @ 48kHz stereo) prevents micro-underrun crackles
    private var prebufferSamples: Int {
        Int(sampleRate * 0.025) * channels
    }
    // Trim only if latency exceeds ~140ms, trimming back to ~45ms
    private var maxLatencySamples: Int {
        Int(sampleRate * 0.140) * channels
    }
    private var targetLatencySamples: Int {
        Int(sampleRate * 0.045) * channels
    }

    init() {
        ring = [Float](repeating: 0, count: 32768)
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
        buffering = true
        os_unfair_lock_unlock(&ringLock)

        let session = AVAudioSession.sharedInstance()
        do {
            // Use .playback (never .playAndRecord) so AirPods/Bluetooth stay in full high-quality A2DP stereo
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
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
        let prebuf = prebufferSamples
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let frames = Int(frameCount)
            let needed = frames * chCount

            os_unfair_lock_lock(&self.ringLock)
            let muted = self.localMuted
            let avail = self.availableSamples

            if muted {
                if avail > 0 {
                    let drop = min(avail, needed)
                    self.readIndex = (self.readIndex + drop) % self.capacitySamples
                    self.availableSamples -= drop
                }
                os_unfair_lock_unlock(&self.ringLock)
                for buf in abl {
                    if let ptr = buf.mData { memset(ptr, 0, Int(buf.mDataByteSize)) }
                }
                return noErr
            }

            if self.buffering {
                if avail < prebuf {
                    os_unfair_lock_unlock(&self.ringLock)
                    for buf in abl {
                        if let ptr = buf.mData { memset(ptr, 0, Int(buf.mDataByteSize)) }
                    }
                    return noErr
                }
                self.buffering = false
            }

            let outChannels = abl.count
            let availFrames = avail / max(1, chCount)
            let framesToRead = min(frames, availFrames)

            for f in 0..<framesToRead {
                for c in 0..<chCount {
                    let sample = self.ring[self.readIndex]
                    self.readIndex = (self.readIndex + 1) % self.capacitySamples
                    if c < outChannels, let mData = abl[c].mData {
                        mData.assumingMemoryBound(to: Float.self)[f] = sample
                    }
                }
            }
            self.availableSamples -= framesToRead * chCount

            if framesToRead < frames {
                // Zero-fill only the remaining tail; re-enter prebuffer only if completely dry
                if self.availableSamples == 0 {
                    self.buffering = true
                }
                os_unfair_lock_unlock(&self.ringLock)
                for c in 0..<outChannels {
                    if let mData = abl[c].mData {
                        let ptr = mData.assumingMemoryBound(to: Float.self)
                        for f in framesToRead..<frames {
                            ptr[f] = 0
                        }
                    }
                }
                return noErr
            }

            os_unfair_lock_unlock(&self.ringLock)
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
        if !muted { buffering = true }
        os_unfair_lock_unlock(&ringLock)
    }

    func enqueuePCM(samples: UnsafePointer<Int16>, frameCount: Int, channels: Int) {
        let count = frameCount * channels
        guard count > 0 else { return }
        let scale: Float = 1.0 / 32768.0

        os_unfair_lock_lock(&ringLock)
        let maxLat = maxLatencySamples
        if availableSamples + count > maxLat {
            let target = targetLatencySamples
            let excess = max(0, (availableSamples + count) - target)
            let alignedDrop = (excess / max(1, channels)) * max(1, channels)
            let drop = min(availableSamples, alignedDrop)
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
        resumeIfNeeded()
    }

    func resumeIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let eng = self.engine else { return }
            if !eng.isRunning {
                try? AVAudioSession.sharedInstance().setActive(true)
                try? eng.start()
            }
        }
    }
}
