// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import CoreMedia
import Foundation
import UIKit
import VideoToolbox

final class VideoDecoderLayer {
    let displayLayer = AVSampleBufferDisplayLayer()

    private var isHevc = false
    private var formatDesc: CMVideoFormatDescription?
    private var vps: Data?
    private var sps: Data?
    private var pps: Data?

    private let lock = NSLock()
    private var frameTimestamps: [CFTimeInterval] = []
    private(set) var firstFrameDelivered = false
    private var isInBackground = false
    private var needsIdrAfterResume = false
    private var lastIdrRequestTime: CFTimeInterval = 0
    private var lifecycleObservers: [NSObjectProtocol] = []
    var onFirstFrame: (() -> Void)?

    init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        if #available(iOS 15.0, *) {
            displayLayer.preventsDisplaySleepDuringVideoPlayback = true
        }
        let bgObs = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.isInBackground = true
            self.lock.unlock()
        }
        let fgObs = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.isInBackground = false
            self.needsIdrAfterResume = true
            self.lastIdrRequestTime = 0
            self.lock.unlock()
            self.displayLayer.flush()
        }
        lifecycleObservers = [bgObs, fgObs]
    }

    deinit {
        for obs in lifecycleObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func configure(videoFormat: Int32, width: Int32, height: Int32, fps: Int32) {
        lock.lock()
        // VIDEO_FORMAT_MASK_H265 = 0x0100
        isHevc = (videoFormat & 0xFF00) != 0
        formatDesc = nil
        vps = nil
        sps = nil
        pps = nil
        firstFrameDelivered = false
        frameTimestamps.removeAll()
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.displayLayer.flushAndRemoveImage()
        }
    }

    func reset() {
        lock.lock()
        formatDesc = nil
        vps = nil
        sps = nil
        pps = nil
        frameTimestamps.removeAll()
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.displayLayer.flushAndRemoveImage()
        }
    }

    func currentFps() -> Int {
        let now = CACurrentMediaTime()
        lock.lock()
        frameTimestamps.removeAll { now - $0 > 1.0 }
        let count = frameTimestamps.count
        lock.unlock()
        return count
    }

    func submitAnnexB(bytes: UnsafePointer<UInt8>, length: Int, frameType: Int32) -> Int32 {
        guard length > 0 else { return 0 }

        lock.lock()
        let bg = isInBackground
        let waitingIdr = needsIdrAfterResume
        let nowCheck = CACurrentMediaTime()
        if bg {
            lock.unlock()
            // Keep Moonlight stream alive in background without feeding suspended VideoToolbox
            return 0
        }
        if waitingIdr {
            // FRAME_TYPE_IDR == 1 in Limelight.h
            if frameType == 1 {
                needsIdrAfterResume = false
                lock.unlock()
            } else {
                let shouldRequest = (nowCheck - lastIdrRequestTime) > 0.35
                if shouldRequest { lastIdrRequestTime = nowCheck }
                lock.unlock()
                return shouldRequest ? -1 : 0
            }
        } else {
            lock.unlock()
        }

        let slices = scanAnnexBNALs(bytes: bytes, length: length)
        if slices.isEmpty { return 0 }

        var paramChanged = false
        var vclSlices: [(offset: Int, length: Int)] = []
        vclSlices.reserveCapacity(slices.count)

        for slice in slices {
            guard slice.length > 0 else { continue }
            let firstByte = bytes[slice.offset]
            if isHevc {
                let nalType = (firstByte >> 1) & 0x3F
                switch nalType {
                case 32:
                    let d = Data(bytes: bytes.advanced(by: slice.offset), count: slice.length)
                    if vps != d { vps = d; paramChanged = true }
                case 33:
                    let d = Data(bytes: bytes.advanced(by: slice.offset), count: slice.length)
                    if sps != d { sps = d; paramChanged = true }
                case 34:
                    let d = Data(bytes: bytes.advanced(by: slice.offset), count: slice.length)
                    if pps != d { pps = d; paramChanged = true }
                case 35, 39, 40: // AUD / SEI
                    break
                default:
                    vclSlices.append(slice)
                }
            } else {
                let nalType = firstByte & 0x1F
                switch nalType {
                case 7:
                    let d = Data(bytes: bytes.advanced(by: slice.offset), count: slice.length)
                    if sps != d { sps = d; paramChanged = true }
                case 8:
                    let d = Data(bytes: bytes.advanced(by: slice.offset), count: slice.length)
                    if pps != d { pps = d; paramChanged = true }
                case 6, 9: // SEI / AUD
                    break
                default:
                    vclSlices.append(slice)
                }
            }
        }

        if paramChanged {
            rebuildFormatDescription()
        }

        guard let desc = formatDesc else {
            return -1 // DR_NEED_IDR
        }
        guard !vclSlices.isEmpty else { return 0 }

        var totalSize = 0
        for s in vclSlices { totalSize += 4 + s.length }

        var blockBuffer: CMBlockBuffer?
        let createRc = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: totalSize,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalSize,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createRc == kCMBlockBufferNoErr, let block = blockBuffer else {
            return -1
        }

        var writeOffset = 0
        for s in vclSlices {
            var lenBE = UInt32(s.length).bigEndian
            let lenRc = withUnsafeBytes(of: &lenBE) { raw -> OSStatus in
                guard let p = raw.baseAddress else { return -1 }
                return CMBlockBufferReplaceDataBytes(
                    with: p,
                    blockBuffer: block,
                    offsetIntoDestination: writeOffset,
                    dataLength: 4
                )
            }
            if lenRc != kCMBlockBufferNoErr { return -1 }
            writeOffset += 4

            let bodyRc = CMBlockBufferReplaceDataBytes(
                with: bytes.advanced(by: s.offset),
                blockBuffer: block,
                offsetIntoDestination: writeOffset,
                dataLength: s.length
            )
            if bodyRc != kCMBlockBufferNoErr { return -1 }
            writeOffset += s.length
        }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = totalSize

        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: desc,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sb = sampleBuffer else {
            return -1
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanFalse).toOpaque()
            )
        }

        if displayLayer.status == .failed {
            displayLayer.flush()
            return -1 // Request fresh IDR after decoder reset
        }
        displayLayer.enqueue(sb)

        let now = CACurrentMediaTime()
        var triggerFirst = false
        lock.lock()
        frameTimestamps.append(now)
        frameTimestamps.removeAll { now - $0 > 1.0 }
        if !firstFrameDelivered {
            firstFrameDelivered = true
            triggerFirst = true
        }
        lock.unlock()

        if triggerFirst {
            DispatchQueue.main.async { [weak self] in
                self?.onFirstFrame?()
            }
        }
        return 0
    }

    private func rebuildFormatDescription() {
        var newDesc: CMVideoFormatDescription?
        if isHevc {
            guard let vps, let sps, let pps else { return }
            let status: OSStatus = vps.withUnsafeBytes { vPtr in
                sps.withUnsafeBytes { sPtr in
                    pps.withUnsafeBytes { pPtr in
                        guard let vBase = vPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let sBase = sPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let pBase = pPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            return -1
                        }
                        let pointers: [UnsafePointer<UInt8>] = [vBase, sBase, pBase]
                        let sizes: [Int] = [vps.count, sps.count, pps.count]
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 3,
                            parameterSetPointers: pointers,
                            parameterSetSizes: sizes,
                            nalUnitHeaderLength: 4,
                            extensions: nil,
                            formatDescriptionOut: &newDesc
                        )
                    }
                }
            }
            if status == noErr { formatDesc = newDesc }
        } else {
            guard let sps, let pps else { return }
            let status: OSStatus = sps.withUnsafeBytes { sPtr in
                pps.withUnsafeBytes { pPtr in
                    guard let sBase = sPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let pBase = pPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return -1
                    }
                    let pointers: [UnsafePointer<UInt8>] = [sBase, pBase]
                    let sizes: [Int] = [sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 2,
                        parameterSetPointers: pointers,
                        parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &newDesc
                    )
                }
            }
            if status == noErr { formatDesc = newDesc }
        }
    }

    private func scanAnnexBNALs(bytes: UnsafePointer<UInt8>, length: Int) -> [(offset: Int, length: Int)] {
        var slices: [(offset: Int, length: Int)] = []
        slices.reserveCapacity(8)
        var i = 0
        var nalStart = -1

        while i < length {
            var scLen = 0
            if bytes[i] == 0 && i + 2 < length && bytes[i + 1] == 0 {
                if bytes[i + 2] == 1 {
                    scLen = 3
                } else if i + 3 < length && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    scLen = 4
                }
            }
            if scLen > 0 {
                if nalStart >= 0 && i > nalStart {
                    slices.append((nalStart, i - nalStart))
                }
                nalStart = i + scLen
                i += scLen
            } else {
                i += 1
            }
        }
        if nalStart >= 0 && length > nalStart {
            slices.append((nalStart, length - nalStart))
        }
        return slices
    }
}
