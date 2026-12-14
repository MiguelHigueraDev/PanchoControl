import CoreGraphics
import CoreVideo
import Foundation
import Vision

enum AIDetectionKind: String, Sendable, Equatable {
    case person
    case animal
    case tracked
}

/// A single AI detection or tracked object in normalized SwiftUI top-left coordinates [0..1].
struct AIDetectionBox: Identifiable, Sendable, Equatable {
    let id: UUID
    let label: String
    let confidence: Float
    /// Normalized rect with origin at top-left (x: 0..1, y: 0..1).
    let rect: CGRect
    let kind: AIDetectionKind

    init(id: UUID = UUID(), label: String, confidence: Float, rect: CGRect, kind: AIDetectionKind) {
        self.id = id
        self.label = label
        self.confidence = confidence
        self.rect = rect
        self.kind = kind
    }
}

/// Real-time on-device Vision AI engine running on the iPhone Neural Engine.
/// Supports human/animal detection + tap-to-track any object on the 1080p HEVC feed.
final class VisionAIEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.pancho.vision.ai", qos: .userInitiated)
    private let lock = NSLock()
    private var isBusy = false
    private var enabledStorage = false

    private var sequenceHandler = VNSequenceRequestHandler()
    private var trackedObservation: VNDetectedObjectObservation?
    private var resultHandler: (@Sendable ([AIDetectionBox]) -> Void)?

    var isEnabled: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return enabledStorage
        }
        set {
            lock.lock()
            enabledStorage = newValue
            if !newValue {
                trackedObservation = nil
                sequenceHandler = VNSequenceRequestHandler()
            }
            lock.unlock()
            if !newValue {
                resultHandler?([])
            }
        }
    }

    func setResultHandler(_ handler: (@Sendable ([AIDetectionBox]) -> Void)?) {
        lock.lock()
        resultHandler = handler
        lock.unlock()
    }

    /// Starts tracking an arbitrary object around a normalized top-left tap point (x: 0..1, y: 0..1).
    func startTracking(atNormalizedTopLeft point: CGPoint) {
        let boxW: CGFloat = 0.14
        let boxH: CGFloat = 0.22
        // Convert top-left SwiftUI point to Vision bottom-left coordinate space
        let visionY = 1.0 - point.y
        let rect = CGRect(
            x: max(0.0, min(1.0 - boxW, point.x - boxW / 2.0)),
            y: max(0.0, min(1.0 - boxH, visionY - boxH / 2.0)),
            width: boxW,
            height: boxH
        )
        lock.lock()
        sequenceHandler = VNSequenceRequestHandler()
        trackedObservation = VNDetectedObjectObservation(boundingBox: rect)
        lock.unlock()
    }

    func clearTracking() {
        lock.lock()
        trackedObservation = nil
        sequenceHandler = VNSequenceRequestHandler()
        lock.unlock()
    }

    /// Processes a decoded 1080p CVPixelBuffer on the Neural Engine (drops frames if busy).
    func process(pixelBuffer: CVPixelBuffer) {
        lock.lock()
        guard enabledStorage, !isBusy else {
            lock.unlock()
            return
        }
        isBusy = true
        let currentTracked = trackedObservation
        lock.unlock()

        let boxedBuffer = UncheckedPixelBuffer(pixelBuffer)
        queue.async { [weak self] in
            guard let self else { return }
            let boxes = self.runVisionRequests(on: boxedBuffer.buffer, tracked: currentTracked)
            self.lock.lock()
            self.isBusy = false
            let cb = self.resultHandler
            let stillEnabled = self.enabledStorage
            self.lock.unlock()
            if stillEnabled {
                cb?(boxes)
            }
        }
    }

    private func runVisionRequests(on pixelBuffer: CVPixelBuffer, tracked: VNDetectedObjectObservation?) -> [AIDetectionBox] {
        var results = [AIDetectionBox]()

        // 1. Object Tracker (if user tapped an object on screen)
        if let obs = tracked {
            let trackReq = VNTrackObjectRequest(detectedObjectObservation: obs)
            trackReq.trackingLevel = .fast
            do {
                try sequenceHandler.perform([trackReq], on: pixelBuffer)
                if let updated = trackReq.results?.first as? VNDetectedObjectObservation, updated.confidence > 0.25 {
                    lock.lock()
                    trackedObservation = updated
                    lock.unlock()
                    results.append(AIDetectionBox(
                        label: String(format: "Objetivo %.0f%%", updated.confidence * 100),
                        confidence: updated.confidence,
                        rect: visionToTopLeft(updated.boundingBox),
                        kind: .tracked
                    ))
                } else {
                    lock.lock()
                    trackedObservation = nil
                    lock.unlock()
                }
            } catch {
                lock.lock()
                trackedObservation = nil
                lock.unlock()
            }
        }

        // 2. Human + Animal Detection (Apple Neural Engine)
        let humanReq = VNDetectHumanRectanglesRequest()
        humanReq.upperBodyOnly = false
        let animalReq = VNRecognizeAnimalsRequest()

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([humanReq, animalReq])

            if let humans = humanReq.results {
                for h in humans where h.confidence >= 0.45 {
                    results.append(AIDetectionBox(
                        label: String(format: "Persona %.0f%%", h.confidence * 100),
                        confidence: h.confidence,
                        rect: visionToTopLeft(h.boundingBox),
                        kind: .person
                    ))
                }
            }

            if let animals = animalReq.results {
                for a in animals where a.confidence >= 0.45 {
                    let topLabel = a.labels.first?.identifier ?? "Animal"
                    let esLabel = topLabel == "Dog" ? "Perro" : (topLabel == "Cat" ? "Gato" : topLabel)
                    results.append(AIDetectionBox(
                        label: String(format: "%@ %.0f%%", esLabel, a.confidence * 100),
                        confidence: a.confidence,
                        rect: visionToTopLeft(a.boundingBox),
                        kind: .animal
                    ))
                }
            }
        } catch {
            // Skip frame on transient Vision error
        }

        return results
    }

    private func visionToTopLeft(_ r: CGRect) -> CGRect {
        CGRect(x: r.origin.x, y: 1.0 - r.origin.y - r.size.height, width: r.size.width, height: r.size.height)
    }
}

private struct UncheckedPixelBuffer: @unchecked Sendable {
    let buffer: CVPixelBuffer
    init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
}
