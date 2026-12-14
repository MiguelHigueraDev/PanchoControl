import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import SwiftUI
import UIKit
import VideoToolbox

enum VideoCodecMode: String, Sendable, CaseIterable, Identifiable {
    case hevc = "HEVC"
    case auto = "Auto"
    case h264 = "H.264"

    var id: String { rawValue }
}

struct VideoStreamStats: Sendable, Equatable {
    var packetsIn = 0
    var nalUnitsFound = 0
    var framesEnqueued = 0
    var detectedCodec = "Buscando..."
    var resolution = ""
    var hasFormatDescription = false
}

/// Hardware-accelerated Annex-B HEVC / H.264 decoder feeding an `AVSampleBufferDisplayLayer`.
final class VideoStreamDecoder: @unchecked Sendable {
    // The MFi reader also delivers telemetry. It must never wait on a renderer,
    // the MP4 writer, or a VideoToolbox session being reconfigured.
    private struct PendingVideo {
        var packets = [[UInt8]]()
        var byteCount = 0
        var discontinuity = false
    }
    private let pending = LockedValue(PendingVideo())
    private let videoQueue = DispatchQueue(label: "com.pancho.video", qos: .userInitiated)
    private let lock = NSLock()
    private var codecMode: VideoCodecMode = .hevc
    private var buffer = [UInt8]()
    private var hasStartCode = false
    private var hevcSlices = [[UInt8]]()
    private var hevcSliceBytes = 0
    private static let maxPictureSize = 2 * 1024 * 1024

    // H.264 parameter sets
    private var h264SPS: [UInt8]?
    private var h264PPS: [UInt8]?
    // HEVC parameter sets
    private var hevcVPS: [UInt8]?
    private var hevcSPS: [UInt8]?
    private var hevcPPS: [UInt8]?
    private var hevcParamsDirty = false

    private var formatDescription: CMVideoFormatDescription?
    private var activeCodec: VideoCodecMode?
    private var frameIndex: Int64 = 0
    private var statsStorage = VideoStreamStats()
    private var logHandler: (@Sendable (String) -> Void)?
    private weak var renderer: AVSampleBufferVideoRenderer?
    private var displayNeedsKeyframe = true
    private var consecutiveBusyFrames = 0

    // Local MP4 passthrough recording (zero re-encoding)
    private var assetWriter: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var writerSessionStarted = false
    private var recordingURL: URL?

    // On-demand hardware snapshot via VideoToolbox
    private var pendingSnapshotCompletion: (@Sendable (URL?) -> Void)?
    private var lastKeyframeSampleBuffer: CMSampleBuffer?

    // Optional live AI pixel-buffer tap (~6 fps when Vision AI toggle is ON)
    private var aiTapEnabled = false
    private var aiFrameCallback: (@Sendable (CVPixelBuffer) -> Void)?
    private var aiDecompressionSession: VTDecompressionSession?
    private var lastAIFeedUptime: TimeInterval = 0

    var mode: VideoCodecMode {
        get {
            lock.lock(); defer { lock.unlock() }
            return codecMode
        }
        set {
            lock.lock()
            codecMode = newValue
            resetLocked()
            lock.unlock()
        }
    }

    var stats: VideoStreamStats {
        lock.lock(); defer { lock.unlock() }
        return statsStorage
    }

    func setLogHandler(_ handler: (@Sendable (String) -> Void)?) {
        lock.lock()
        logHandler = handler
        lock.unlock()
    }

    func setAIFrameTap(enabled: Bool, callback: (@Sendable (CVPixelBuffer) -> Void)? = nil) {
        lock.lock()
        aiTapEnabled = enabled
        if let callback { aiFrameCallback = callback }
        if !enabled, let s = aiDecompressionSession {
            VTDecompressionSessionInvalidate(s)
            aiDecompressionSession = nil
        }
        lock.unlock()
    }

    @MainActor
    func attach(layer: AVSampleBufferDisplayLayer?) {
        let next = layer?.sampleBufferRenderer
        lock.lock()
        defer { lock.unlock() }
        guard renderer !== next else { return }
        renderer = next
        displayNeedsKeyframe = true
        if let keyframe = lastKeyframeSampleBuffer {
            displayLocked(keyframe, isSync: true)
        }
    }

    func reset() {
        lock.lock()
        resetLocked()
        lock.unlock()
    }

    // MARK: - Local MP4 Passthrough Recording

    var currentRecordingURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return recordingURL
    }

    @discardableResult
    func startRecording() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard assetWriter == nil, let fmt = formatDescription else { return false }

        let dir = Self.capturesDirectory()
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let url = dir.appendingPathComponent("Neo2_\(f.string(from: Date())).mp4")

        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: fmt)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { return false }
            writer.add(input)
            guard writer.startWriting() else { return false }

            assetWriter = writer
            writerInput = input
            writerSessionStarted = false
            recordingURL = url
            return true
        } catch {
            logHandler?("⚠️ Error iniciando grabación MP4: \(error.localizedDescription)")
            return false
        }
    }

    func stopRecording(completion: @escaping @Sendable (URL?) -> Void) {
        lock.lock()
        guard let writer = assetWriter, let input = writerInput, let url = recordingURL else {
            lock.unlock()
            completion(nil)
            return
        }
        let started = writerSessionStarted
        assetWriter = nil
        writerInput = nil
        writerSessionStarted = false
        recordingURL = nil
        lock.unlock()

        if !started {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            completion(nil)
            return
        }

        input.markAsFinished()
        writer.finishWriting {
            let success = (writer.status == .completed)
            if success {
                DispatchQueue.main.async {
                    if UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(url.path) {
                        UISaveVideoAtPathToSavedPhotosAlbum(url.path, nil, nil, nil)
                    }
                }
                completion(url)
            } else {
                completion(nil)
            }
        }
    }

    // MARK: - Hardware HEVC Snapshot

    func requestSnapshot(completion: @escaping @Sendable (URL?) -> Void) {
        lock.lock()
        if let keyframe = lastKeyframeSampleBuffer, let fmt = formatDescription {
            lock.unlock()
            decodeAndSaveSnapshot(sampleBuffer: keyframe, formatDescription: fmt, completion: completion)
            return
        }
        guard formatDescription != nil else {
            lock.unlock()
            completion(nil)
            return
        }
        pendingSnapshotCompletion = completion
        lock.unlock()
    }

    private func decodeAndSaveSnapshot(
        sampleBuffer: CMSampleBuffer,
        formatDescription: CMVideoFormatDescription,
        completion: @escaping @Sendable (URL?) -> Void
    ) {
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: nil,
            imageBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ] as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        guard status == noErr, let session else {
            completion(nil)
            return
        }

        var flagsOut = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: &flagsOut
        ) { status, _, imageBuffer, _, _ in
            guard status == noErr, let pixelBuffer = imageBuffer else {
                completion(nil)
                return
            }
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let context = CIContext()
            guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else {
                completion(nil)
                return
            }
            let uiImage = UIImage(cgImage: cgImage)
            guard let jpeg = uiImage.jpegData(compressionQuality: 0.92) else {
                completion(nil)
                return
            }
            let dir = Self.capturesDirectory()
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let url = dir.appendingPathComponent("Neo2_\(f.string(from: Date())).jpg")
            do {
                try jpeg.write(to: url, options: .atomic)
                DispatchQueue.main.async {
                    UIImageWriteToSavedPhotosAlbum(uiImage, nil, nil, nil)
                }
                completion(url)
            } catch {
                completion(nil)
            }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        VTDecompressionSessionInvalidate(session)
        if decodeStatus != noErr {
            completion(nil)
        }
    }

    private func decodeFrameForAILocked(
        sampleBuffer: CMSampleBuffer,
        formatDescription: CMVideoFormatDescription,
        callback: @escaping @Sendable (CVPixelBuffer) -> Void
    ) {
        if aiDecompressionSession == nil {
            var session: VTDecompressionSession?
            let status = VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                formatDescription: formatDescription,
                decoderSpecification: nil,
                imageBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                ] as CFDictionary,
                outputCallback: nil,
                decompressionSessionOut: &session
            )
            if status == noErr {
                aiDecompressionSession = session
            }
        }
        guard let session = aiDecompressionSession else { return }
        var flagsOut = VTDecodeInfoFlags()
        _ = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: &flagsOut
        ) { status, _, imageBuffer, _, _ in
            if status == noErr, let pb = imageBuffer {
                callback(pb)
            }
        }
    }

    private static func capturesDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = docs.appendingPathComponent("PanchoCaptures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func resetLocked() {
        pending.value = PendingVideo()
        buffer.removeAll(keepingCapacity: true)
        hasStartCode = false
        discardPictureLocked()
        h264SPS = nil
        h264PPS = nil
        hevcVPS = nil
        hevcSPS = nil
        hevcPPS = nil
        hevcParamsDirty = false
        formatDescription = nil
        activeCodec = nil
        statsStorage = VideoStreamStats()
        if let completion = pendingSnapshotCompletion {
            pendingSnapshotCompletion = nil
            DispatchQueue.main.async { completion(nil) }
        }
        if let session = aiDecompressionSession {
            VTDecompressionSessionInvalidate(session)
            aiDecompressionSession = nil
        }
        renderer?.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    /// Feeds raw bytes from the `4A 57` RCLink video channel.
    func feed(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        let schedule = pending.withLock { input in
            let wasEmpty = input.packets.isEmpty
            if input.byteCount + bytes.count > Self.maxPictureSize || input.packets.count >= 1024 {
                input = PendingVideo(discontinuity: true)
            }
            input.packets.append(bytes)
            input.byteCount += bytes.count
            return wasEmpty
        }
        if schedule {
            videoQueue.async { [weak self] in self?.drainVideo() }
        }
    }

    private func drainVideo() {
        lock.lock()
        defer { lock.unlock() }
        let batch = pending.withLock { input in
            defer { input = PendingVideo() }
            return input
        }
        if batch.discontinuity {
            buffer.removeAll(keepingCapacity: true)
            hasStartCode = false
            discardPictureLocked()
            logHandler?("⚠️ Descarte de video atrasado, esperando keyframe")
        }
        statsStorage.packetsIn += batch.packets.count
        for packet in batch.packets { parseLocked(packet) }
    }

    private func parseLocked(_ bytes: [UInt8]) {
        // Both Annex-B prefixes end in 00 00 01. Only the last two bytes of
        // the previous packet can still be part of a new prefix.
        var i = max(0, buffer.count - 2)
        buffer.append(contentsOf: bytes)
        var start = 0
        while i + 2 < buffer.count {
            guard buffer[i] == 0, buffer[i + 1] == 0, buffer[i + 2] == 1 else {
                i += 1
                continue
            }
            var end = i
            while end > start, buffer[end - 1] == 0 { end -= 1 }
            if hasStartCode, end > start {
                finishPictureIfNeededLocked(before: buffer[start..<end])
                statsStorage.nalUnitsFound += 1
                processNALUnitLocked(Array(buffer[start..<end]))
            }
            hasStartCode = true
            i += 3
            start = i
        }
        // The next slice header is enough to release the preceding picture.
        // Waiting for the entire next NAL would add a frame of live latency.
        finishPictureIfNeededLocked(before: buffer[start...])
        if !hasStartCode || buffer.count - start > Self.maxPictureSize {
            if hasStartCode { discardPictureLocked() }
            hasStartCode = false
            start = max(0, buffer.count - 2)
        }
        if start > 0 { buffer.removeFirst(start) }
    }

    private func discardPictureLocked() {
        hevcSlices.removeAll(keepingCapacity: true)
        hevcSliceBytes = 0
        lastKeyframeSampleBuffer = nil
        displayNeedsKeyframe = true
    }

    private func finishPictureIfNeededLocked(before next: ArraySlice<UInt8>) {
        guard let first = hevcSlices.first, let header = next.first else { return }
        // HEVC first_slice_segment_in_pic_flag follows the two-byte NAL header.
        if (header >> 1) < 32 {
            guard next.count >= 3, next[next.startIndex + 2] & 0x80 != 0 else { return }
        }
        defer {
            hevcSlices.removeAll(keepingCapacity: true)
            hevcSliceBytes = 0
        }
        let isSync = (16...21).contains(first[0] >> 1)
        if isSync && (hevcParamsDirty || formatDescription == nil) {
            rebuildHEVCFormatDescriptionLocked()
        }
        guard !hevcParamsDirty, activeCodec == .hevc, let fmt = formatDescription,
              isSync || lastKeyframeSampleBuffer != nil else { return }
        enqueueAccessUnitLocked(hevcSlices, formatDescription: fmt, isSync: isSync)
    }

    private func processNALUnitLocked(_ nal: [UInt8]) {
        guard let first = nal.first else { return }

        let tryHEVC = (codecMode == .hevc) || (codecMode == .auto && activeCodec != .h264)
        let tryH264 = (codecMode == .h264) || (codecMode == .auto && activeCodec != .hevc)

        if tryHEVC {
            let hevcType = (first >> 1) & 0x3F
            switch hevcType {
            case 32: // VPS
                if hevcVPS != nal {
                    hevcVPS = nal
                    hevcParamsDirty = true
                }
                return
            case 33: // SPS
                if hevcSPS != nal {
                    hevcSPS = nal
                    hevcParamsDirty = true
                }
                return
            case 34: // PPS
                if hevcPPS != nal {
                    hevcPPS = nal
                    hevcParamsDirty = true
                }
                return
            case 0...9, 16...21: // TRAIL / RADL / RASL and BLA / IDR / CRA
                guard nal.count >= 3, first & 0x80 == 0, nal[1] & 7 != 0 else { return }
                if nal[2] & 0x80 == 0 {
                    // Ignore orphan continuations when joining mid-picture.
                    guard let initial = hevcSlices.first, initial[0] == first else { return }
                }
                guard hevcSliceBytes + nal.count + 4 <= Self.maxPictureSize else {
                    discardPictureLocked()
                    return
                }
                hevcSlices.append(nal)
                hevcSliceBytes += nal.count + 4
                return
            default:
                break
            }
        }

        if tryH264 {
            let h264Type = first & 0x1F
            switch h264Type {
            case 7: // SPS
                h264SPS = nal
                rebuildH264FormatDescriptionLocked()
                return
            case 8: // PPS
                h264PPS = nal
                rebuildH264FormatDescriptionLocked()
                return
            case 5: // IDR keyframe
                if activeCodec == .h264, let fmt = formatDescription {
                    enqueueAccessUnitLocked([nal], formatDescription: fmt, isSync: true)
                    return
                }
            case 1: // Non-IDR slice
                if activeCodec == .h264, lastKeyframeSampleBuffer != nil, let fmt = formatDescription {
                    enqueueAccessUnitLocked([nal], formatDescription: fmt, isSync: false)
                    return
                }
            default:
                break
            }
        }
    }

    private func rebuildH264FormatDescriptionLocked() {
        guard let sps = h264SPS, let pps = h264PPS else { return }
        let hadDesc = (formatDescription != nil)
        var desc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBufferPointer { spsBuf in
            pps.withUnsafeBufferPointer { ppsBuf in
                guard let spsPtr = spsBuf.baseAddress, let ppsPtr = ppsBuf.baseAddress else { return -1 }
                let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &desc
                )
            }
        }
        if status == noErr, let desc {
            formatDescription = desc
            activeCodec = .h264
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            statsStorage.detectedCodec = "H.264"
            statsStorage.resolution = "\(dims.width)×\(dims.height)"
            statsStorage.hasFormatDescription = true
            if !hadDesc {
                logHandler?("🎬 H.264 FormatDescription OK: \(dims.width)×\(dims.height) (SPS=\(sps.count)B, PPS=\(pps.count)B)")
            }
        } else if !hadDesc {
            logHandler?("⚠️ Error creando H.264 FormatDescription (status=\(status))")
        }
    }

    private func rebuildHEVCFormatDescriptionLocked() {
        guard let vps = hevcVPS, let sps = hevcSPS, let pps = hevcPPS else { return }
        let hadDesc = (formatDescription != nil)
        var desc: CMVideoFormatDescription?
        let status: OSStatus = vps.withUnsafeBufferPointer { vpsBuf in
            sps.withUnsafeBufferPointer { spsBuf in
                pps.withUnsafeBufferPointer { ppsBuf in
                    guard let vpsPtr = vpsBuf.baseAddress,
                          let spsPtr = spsBuf.baseAddress,
                          let ppsPtr = ppsBuf.baseAddress else { return -1 }
                    let pointers: [UnsafePointer<UInt8>] = [vpsPtr, spsPtr, ppsPtr]
                    let sizes: [Int] = [vps.count, sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 3,
                        parameterSetPointers: pointers,
                        parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &desc
                    )
                }
            }
        }
        if status == noErr, let desc {
            let formatChanged: Bool
            if let existing = formatDescription {
                formatChanged = !CMFormatDescriptionEqual(existing, otherFormatDescription: desc)
            } else {
                formatChanged = true
            }
            hevcParamsDirty = false
            formatDescription = desc
            activeCodec = .hevc
            if formatChanged {
                if let old = aiDecompressionSession {
                    VTDecompressionSessionInvalidate(old)
                    aiDecompressionSession = nil
                }
                let dims = CMVideoFormatDescriptionGetDimensions(desc)
                statsStorage.detectedCodec = "HEVC"
                statsStorage.resolution = "\(dims.width)×\(dims.height)"
                statsStorage.hasFormatDescription = true
                if hadDesc {
                    displayNeedsKeyframe = true
                    lastKeyframeSampleBuffer = nil
                    logHandler?("🎬 Cambio de formato HEVC: \(dims.width)×\(dims.height)")
                } else {
                    logHandler?("🎬 HEVC FormatDescription OK: \(dims.width)×\(dims.height) (VPS=\(vps.count)B, SPS=\(sps.count)B, PPS=\(pps.count)B)")
                }
            }
        } else if !hadDesc {
            logHandler?("⚠️ Error creando HEVC FormatDescription (status=\(status), VPS=\(vps.count)B, SPS=\(sps.count)B, PPS=\(pps.count)B)")
        }
    }

    private func enqueueAccessUnitLocked(
        _ slices: [[UInt8]],
        formatDescription: CMVideoFormatDescription,
        isSync: Bool
    ) {
        guard isSync || renderer != nil || assetWriter != nil || aiTapEnabled else { return }

        let totalSize = slices.reduce(0) { $0 + 4 + $1.count }
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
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
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else { return }

        var offset = 0
        for nal in slices {
            var lengthBE = UInt32(nal.count).bigEndian
            let lengthStatus = withUnsafeBytes(of: &lengthBE) { ptr in
                CMBlockBufferReplaceDataBytes(with: ptr.baseAddress!, blockBuffer: blockBuffer,
                                              offsetIntoDestination: offset, dataLength: 4)
            }
            let dataStatus = nal.withUnsafeBufferPointer { ptr in
                CMBlockBufferReplaceDataBytes(with: ptr.baseAddress!, blockBuffer: blockBuffer,
                                              offsetIntoDestination: offset + 4, dataLength: nal.count)
            }
            guard lengthStatus == noErr, dataStatus == noErr else { return }
            offset += 4 + nal.count
        }

        frameIndex += 1
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: frameIndex, timescale: 30),
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = totalSize
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            if !isSync {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }

        displayLocked(sampleBuffer, isSync: isSync)

        // Cache latest keyframe for instant snapshot + fulfill pending snapshot if any
        var snapshotToFulfill: (@Sendable (URL?) -> Void)?
        if isSync {
            lastKeyframeSampleBuffer = sampleBuffer
            if let pending = pendingSnapshotCompletion {
                pendingSnapshotCompletion = nil
                snapshotToFulfill = pending
            }
        }

        // Append to local MP4 writer if recording (start session on first keyframe)
        if let writer = assetWriter, let input = writerInput, writer.status == .writing {
            if !writerSessionStarted {
                if isSync {
                    writer.startSession(atSourceTime: timing.presentationTimeStamp)
                    writerSessionStarted = true
                }
            }
            if writerSessionStarted && input.isReadyForMoreMediaData {
                input.append(sampleBuffer)
            }
        }

        if let snapshotToFulfill {
            let fmt = formatDescription
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.decodeAndSaveSnapshot(sampleBuffer: sampleBuffer, formatDescription: fmt, completion: snapshotToFulfill)
            }
        }

        // Feed ~6 fps hardware-decoded CVPixelBuffer to Apple Vision AI when toggle is ON
        if aiTapEnabled, let aiCb = aiFrameCallback {
            let now = ProcessInfo.processInfo.systemUptime
            if isSync || (now - lastAIFeedUptime >= 0.16) {
                lastAIFeedUptime = now
                decodeFrameForAILocked(sampleBuffer: sampleBuffer, formatDescription: formatDescription, callback: aiCb)
            }
        }
    }

    // AVSampleBufferVideoRenderer supports background submission. Serialize the
    // flush and its matching sync sample with the parser, independent of UI work.
    private func displayLocked(_ sample: CMSampleBuffer, isSync: Bool) {
        guard let renderer else { return }
        if !displayNeedsKeyframe && (renderer.status == .failed || renderer.requiresFlushToResumeDecoding) {
            logHandler?("⚠️ Video: \(renderer.error?.localizedDescription ?? "decoder interrumpido"), esperando keyframe")
            displayNeedsKeyframe = true
        }
        guard isSync || !displayNeedsKeyframe else { return }

        // Readiness is advisory for a live source. Allow a short burst without
        // breaking the reference chain, but never queue an unlimited backlog.
        if renderer.isReadyForMoreMediaData {
            consecutiveBusyFrames = 0
        } else if isSync {
            displayNeedsKeyframe = true
        } else {
            consecutiveBusyFrames += 1
            if consecutiveBusyFrames > 3 {
                logHandler?("⚠️ Video saturado, esperando keyframe")
                displayNeedsKeyframe = true
                return
            }
        }

        if displayNeedsKeyframe {
            renderer.flush()
            consecutiveBusyFrames = 0
            displayNeedsKeyframe = false
        }
        renderer.enqueue(sample)
        statsStorage.framesEnqueued += 1
        if statsStorage.framesEnqueued == 1 {
            logHandler?("🎬 Primer keyframe \(statsStorage.detectedCodec) enviado a pantalla!")
        }
    }
}

// MARK: - SwiftUI Video Surface

struct LiveVideoSurfaceView: UIViewRepresentable {
    let decoder: VideoStreamDecoder

    func makeUIView(context: Context) -> VideoLayerContainerView {
        let view = VideoLayerContainerView()
        decoder.attach(layer: view.displayLayer)
        return view
    }

    func updateUIView(_ uiView: VideoLayerContainerView, context: Context) {
        decoder.attach(layer: uiView.displayLayer)
    }
}

final class VideoLayerContainerView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspectFill
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
