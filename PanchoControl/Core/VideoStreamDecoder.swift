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
    private let lock = NSLock()
    private var codecMode: VideoCodecMode = .hevc
    private var buffer = [UInt8]()

    // H.264 parameter sets
    private var h264SPS: [UInt8]?
    private var h264PPS: [UInt8]?
    // HEVC parameter sets
    private var hevcVPS: [UInt8]?
    private var hevcSPS: [UInt8]?
    private var hevcPPS: [UInt8]?
    private var hevcParamsDirty = false
    private var pendingFlushBeforeNextKeyframe = false

    private var formatDescription: CMVideoFormatDescription?
    private var activeCodec: VideoCodecMode?
    private var receivedFirstKeyframe = false
    private var frameIndex: Int64 = 0
    private var statsStorage = VideoStreamStats()
    private var logHandler: (@Sendable (String) -> Void)?
    private weak var displayLayer: AVSampleBufferDisplayLayer?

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

    func attach(layer: AVSampleBufferDisplayLayer?) {
        lock.lock()
        let changed = (displayLayer !== layer)
        let cachedKeyframe = lastKeyframeSampleBuffer
        if changed {
            displayLayer = layer
            // If we don't have a cached keyframe yet, wait for the next IDR from the drone.
            if cachedKeyframe == nil {
                receivedFirstKeyframe = false
            }
        }
        lock.unlock()

        // Immediately prime a newly attached layer (e.g. returning from Missions tab)
        // with the latest cached keyframe so the screen never stays black.
        if changed, let layer, let keyframe = cachedKeyframe {
            DispatchQueue.main.async {
                if layer.sampleBufferRenderer.status == .failed || layer.sampleBufferRenderer.requiresFlushToResumeDecoding {
                    layer.sampleBufferRenderer.flush()
                }
                if layer.sampleBufferRenderer.isReadyForMoreMediaData {
                    layer.sampleBufferRenderer.enqueue(keyframe)
                }
            }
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
        buffer.removeAll(keepingCapacity: true)
        h264SPS = nil
        h264PPS = nil
        hevcVPS = nil
        hevcSPS = nil
        hevcPPS = nil
        hevcParamsDirty = false
        pendingFlushBeforeNextKeyframe = false
        formatDescription = nil
        activeCodec = nil
        receivedFirstKeyframe = false
        statsStorage = VideoStreamStats()
        if let layer = displayLayer {
            DispatchQueue.main.async {
                layer.sampleBufferRenderer.flush()
            }
        }
    }

    /// Feeds raw bytes from the `4A 57` RCLink video channel.
    func feed(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        lock.lock()
        statsStorage.packetsIn += 1
        buffer.append(contentsOf: bytes)

        let nals = extractCompleteNALUnitsLocked()
        for nal in nals {
            statsStorage.nalUnitsFound += 1
            processNALUnitLocked(nal)
        }

        if buffer.count > 512 * 1024 {
            buffer.removeFirst(buffer.count - 64 * 1024)
        }
        lock.unlock()
    }

    /// Splits strictly on 4-byte Annex-B `00 00 00 01` start codes (verified on DJI Neo 2 HEVC stream).
    private func extractCompleteNALUnitsLocked() -> [[UInt8]] {
        var starts = [Int]()
        let count = buffer.count
        guard count >= 8 else { return [] }

        var i = 0
        while i + 3 < count {
            if buffer[i] == 0x00 && buffer[i + 1] == 0x00 && buffer[i + 2] == 0x00 && buffer[i + 3] == 0x01 {
                starts.append(i)
                i += 4
                continue
            }
            i += 1
        }

        guard starts.count >= 2 else { return [] }

        var nals = [[UInt8]]()
        nals.reserveCapacity(starts.count - 1)
        for idx in 0..<(starts.count - 1) {
            let start = starts[idx] + 4
            let end = starts[idx + 1]
            if end > start {
                nals.append(Array(buffer[start..<end]))
            }
        }

        let keepFrom = starts.last!
        if keepFrom > 0 {
            buffer.removeFirst(keepFrom)
        }
        return nals
    }

    private func processNALUnitLocked(_ nal: [UInt8]) {
        guard let first = nal.first, !nal.isEmpty else { return }

        let tryHEVC = (codecMode == .hevc) || (codecMode == .auto && activeCodec != .h264)
        let tryH264 = (codecMode == .h264) || (codecMode == .auto && activeCodec != .hevc)

        if tryHEVC {
            let hevcType = (first >> 1) & 0x3F
            switch hevcType {
            case 32: // VPS
                let clean = trimTrailingZeros(nal)
                if hevcVPS != clean {
                    hevcVPS = clean
                    hevcParamsDirty = true
                }
                return
            case 33: // SPS
                let clean = trimTrailingZeros(nal)
                if hevcSPS != clean {
                    hevcSPS = clean
                    hevcParamsDirty = true
                }
                return
            case 34: // PPS
                let clean = trimTrailingZeros(nal)
                if hevcPPS != clean {
                    hevcPPS = clean
                    hevcParamsDirty = true
                }
                return
            case 16...21: // BLA / IDR_W_RADL / IDR_N_LP / CRA_NUT (keyframes)
                if hevcParamsDirty || formatDescription == nil {
                    rebuildHEVCFormatDescriptionLocked()
                    hevcParamsDirty = false
                }
                if activeCodec == .hevc, let fmt = formatDescription {
                    receivedFirstKeyframe = true
                    let shouldFlush = pendingFlushBeforeNextKeyframe
                    pendingFlushBeforeNextKeyframe = false
                    enqueueNALUnitLocked(nal, formatDescription: fmt, isSync: true, flushBeforeEnqueue: shouldFlush)
                    return
                }
            case 0...9: // Coded slice segments (TRAIL_N, TRAIL_R, etc.)
                // Wait for the next keyframe if a resolution/parameter-set change is pending
                if hevcParamsDirty || pendingFlushBeforeNextKeyframe {
                    return
                }
                if activeCodec == .hevc, receivedFirstKeyframe, let fmt = formatDescription {
                    enqueueNALUnitLocked(nal, formatDescription: fmt, isSync: false, flushBeforeEnqueue: false)
                    return
                }
            default:
                break
            }
        }

        if tryH264 {
            let h264Type = first & 0x1F
            switch h264Type {
            case 7: // SPS
                h264SPS = trimTrailingZeros(nal)
                rebuildH264FormatDescriptionLocked()
                return
            case 8: // PPS
                h264PPS = trimTrailingZeros(nal)
                rebuildH264FormatDescriptionLocked()
                return
            case 5: // IDR keyframe
                if activeCodec == .h264, let fmt = formatDescription {
                    receivedFirstKeyframe = true
                    enqueueNALUnitLocked(nal, formatDescription: fmt, isSync: true)
                    return
                }
            case 1: // Non-IDR slice
                if activeCodec == .h264, receivedFirstKeyframe, let fmt = formatDescription {
                    enqueueNALUnitLocked(nal, formatDescription: fmt, isSync: false)
                    return
                }
            default:
                break
            }
        }
    }

    private func trimTrailingZeros(_ data: [UInt8]) -> [UInt8] {
        var end = data.count
        while end > 1 && data[end - 1] == 0x00 {
            end -= 1
        }
        return Array(data[0..<end])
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
                    // Resolution / SPS changed mid-stream (e.g. 960x720 <-> 1920x1080):
                    // defer the flush so it executes atomically right before the matching IDR keyframe on main queue.
                    pendingFlushBeforeNextKeyframe = true
                    lastKeyframeSampleBuffer = nil
                    logHandler?("🎬 Cambio de formato HEVC: \(dims.width)×\(dims.height) — sincronizando con próximo keyframe")
                } else {
                    logHandler?("🎬 HEVC FormatDescription OK: \(dims.width)×\(dims.height) (VPS=\(vps.count)B, SPS=\(sps.count)B, PPS=\(pps.count)B)")
                }
            }
        } else if !hadDesc {
            logHandler?("⚠️ Error creando HEVC FormatDescription (status=\(status), VPS=\(vps.count)B, SPS=\(sps.count)B, PPS=\(pps.count)B)")
        }
    }

    private func enqueueNALUnitLocked(
        _ nal: [UInt8],
        formatDescription: CMVideoFormatDescription,
        isSync: Bool,
        flushBeforeEnqueue: Bool = false
    ) {
        guard let layer = displayLayer else { return }

        let totalSize = 4 + nal.count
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

        var lengthBE = UInt32(nal.count).bigEndian
        _ = withUnsafeBytes(of: &lengthBE) { ptr in
            CMBlockBufferReplaceDataBytes(
                with: ptr.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: 4
            )
        }
        _ = nal.withUnsafeBufferPointer { ptr in
            CMBlockBufferReplaceDataBytes(
                with: ptr.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 4,
                dataLength: nal.count
            )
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

        let frameNum = statsStorage.framesEnqueued + 1
        statsStorage.framesEnqueued = frameNum
        let logCb = logHandler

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

        DispatchQueue.main.async { [weak self] in
            let renderer = layer.sampleBufferRenderer
            if flushBeforeEnqueue {
                renderer.flush()
            }
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                let reason = renderer.status == .failed
                    ? (renderer.error?.localizedDescription ?? "failed")
                    : "requiresFlushToResumeDecoding"
                logCb?("⚠️ Video renderer reset (\(reason)) — flushing & recovering on keyframe")
                renderer.flush()
                if !isSync {
                    if let self {
                        self.lock.lock()
                        self.receivedFirstKeyframe = false
                        self.lock.unlock()
                    }
                    return
                }
            }
            if !renderer.isReadyForMoreMediaData && isSync {
                // Unstick congested decoder immediately on a fresh keyframe instead of dropping the IDR
                renderer.flush()
            }
            if renderer.isReadyForMoreMediaData {
                renderer.enqueue(sampleBuffer)
            }
            if frameNum == 1 {
                logCb?("🎬 Primer keyframe HEVC enviado a pantalla!")
            }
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
