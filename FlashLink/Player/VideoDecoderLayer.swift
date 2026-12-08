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
    var onFirstFrame: (() -> Void)?

    init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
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
        let data = Data(bytes: bytes, count: length)
        let nals = splitAnnexBNALs(data)
        if nals.isEmpty { return 0 }

        var paramChanged = false
        var vclNals: [Data] = []

        for nal in nals {
            guard let firstByte = nal.first else { continue }
            if isHevc {
                let nalType = (firstByte >> 1) & 0x3F
                switch nalType {
                case 32:
                    if vps != nal { vps = nal; paramChanged = true }
                case 33:
                    if sps != nal { sps = nal; paramChanged = true }
                case 34:
                    if pps != nal { pps = nal; paramChanged = true }
                case 35, 39, 40: // AUD / SEI
                    break
                default:
                    vclNals.append(nal)
                }
            } else {
                let nalType = firstByte & 0x1F
                switch nalType {
                case 7:
                    if sps != nal { sps = nal; paramChanged = true }
                case 8:
                    if pps != nal { pps = nal; paramChanged = true }
                case 6, 9: // SEI / AUD
                    break
                default:
                    vclNals.append(nal)
                }
            }
        }

        if paramChanged {
            rebuildFormatDescription()
        }

        guard let desc = formatDesc else {
            // Need IDR with parameter sets
            return -1 // DR_NEED_IDR
        }
        guard !vclNals.isEmpty else { return 0 }

        // Build AVCC/HVCC length-prefixed payload
        var totalSize = 0
        for nal in vclNals { totalSize += 4 + nal.count }

        var avccData = Data(capacity: totalSize)
        for nal in vclNals {
            var lenBE = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &lenBE) { avccData.append(contentsOf: $0) }
            avccData.append(nal)
        }

        var blockBuffer: CMBlockBuffer?
        let status = avccData.withUnsafeMutableBytes { raw -> OSStatus in
            guard let ptr = raw.baseAddress else { return -1 }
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
            guard createRc == kCMBlockBufferNoErr, let blockBuffer else { return createRc }
            return CMBlockBufferReplaceDataBytes(
                with: ptr,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: totalSize
            )
        }
        guard status == kCMBlockBufferNoErr, let block = blockBuffer else {
            return -1
        }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = totalSize
        var timing = CMSampleTimingInfo(
            duration: CMTime.invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: CMTime.invalid
        )

        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: desc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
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
        }

        if displayLayer.status == .failed {
            displayLayer.flush()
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

    private func splitAnnexBNALs(_ data: Data) -> [Data] {
        var nals: [Data] = []
        let count = data.count
        var i = 0
        var nalStart = -1

        data.withUnsafeBytes { raw in
            guard let bytes = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            while i < count {
                var scLen = 0
                if i + 3 < count && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    scLen = 4
                } else if i + 2 < count && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 1 {
                    scLen = 3
                }
                if scLen > 0 {
                    if nalStart >= 0 && i > nalStart {
                        nals.append(Data(bytes: bytes.advanced(by: nalStart), count: i - nalStart))
                    }
                    nalStart = i + scLen
                    i += scLen
                } else {
                    i += 1
                }
            }
            if nalStart >= 0 && count > nalStart {
                nals.append(Data(bytes: bytes.advanced(by: nalStart), count: count - nalStart))
            }
        }
        return nals
    }
}
