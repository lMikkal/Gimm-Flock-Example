//
//  VisionBodyFaceDetector.swift
//  GIMM Flock
//
//  Created by Trey Bledsoe on 2/26/26.
//
//
//  VisionBodyFaceDetector.swift
//  GIMM Flock
//
//  Runs Vision face rectangle + body pose detection on live ARFrame pixel buffers.
//  Results are published as normalized VNObservation rects/points for the AR overlay to consume.
//

import Foundation
import Vision
import CoreImage
import Combine

// MARK: - Detection Result Models

struct FaceDetectionResult: Identifiable {
    let id = UUID()
    /// Normalized bounding box in Vision coordinates (origin bottom-left, 0-1 range)
    let boundingBox: CGRect
}

struct BodyDetectionResult: Identifiable {
    let id = UUID()
    /// Normalized bounding box derived from the convex hull of recognized body joints
    let boundingBox: CGRect
    /// All recognized joint points, keyed by joint name, in normalized Vision coords
    let joints: [VNHumanBodyPoseObservation.JointName: CGPoint]
}

// MARK: - Detector

final class VisionBodyFaceDetector: ObservableObject {

    // Published so the AR overlay layer can react immediately
    @Published var faceResults: [FaceDetectionResult] = []
    @Published var bodyResults: [BodyDetectionResult] = []

    // Throttle: skip frames while a request is in flight to avoid backpressure
    private var isProcessing = false

    // Reuse request objects – Vision caches internal state this way
    private lazy var faceRequest: VNDetectFaceRectanglesRequest = {
        let r = VNDetectFaceRectanglesRequest()
        r.revision = VNDetectFaceRectanglesRequestRevision3
        return r
    }()

    private lazy var bodyPoseRequest = VNDetectHumanBodyPoseRequest()

    // MARK: - Public API

    /// Call this from the ARSession delegate (`session(_:didUpdate:)`) with each new ARFrame.
    /// Safe to call from any thread – dispatches heavy work to a background queue.
    func process(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .right) {
        guard !isProcessing else { return }
        isProcessing = true

        // Run Vision on a background queue so we never block the AR render thread
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let self else { return }
            self.runRequests(on: pixelBuffer, orientation: orientation)
        }
    }

    // MARK: - Private

    private func runRequests(on pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer,
                                            orientation: orientation,
                                            options: [:])
        do {
            try handler.perform([faceRequest, bodyPoseRequest])
        } catch {
            print("[Vision] Request handler error: \(error.localizedDescription)")
        }

        let newFaces  = parseFaces()
        let newBodies = parseBodies()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.faceResults  = newFaces
            self.bodyResults  = newBodies
            self.isProcessing = false
        }
    }

    private func parseFaces() -> [FaceDetectionResult] {
        guard let observations = faceRequest.results else { return [] }
        return observations.map { obs in
            let box = obs.boundingBox
            let sidePad:     CGFloat = box.width * 0.10
            let totalHeight: CGFloat = box.height * 2.0

            // Clamp so the box never exceeds the [0,1] Vision coordinate space
            let minX = max(0, box.minX - sidePad)
            let minY = box.minY  // keep chin anchored
            let width  = min(1 - minX, box.width + sidePad * 2)
            let height = min(1 - minY, totalHeight)  // ← KEY FIX: clamp against remaining space

            let expanded = CGRect(x: minX, y: minY, width: width, height: height)
            return FaceDetectionResult(boundingBox: expanded)
        }
    }

    private func parseBodies() -> [BodyDetectionResult] {
        guard let observations = bodyPoseRequest.results else { return [] }

        return observations.compactMap { obs -> BodyDetectionResult? in
            // Collect all recognized points (confidence > 0.1 to ignore noise)
            guard let allPoints = try? obs.recognizedPoints(.all) else { return nil }

            let validPoints = allPoints.filter { $0.value.confidence > 0.1 }
                                       .mapValues(\.location)

            guard !validPoints.isEmpty else { return nil }

            // Build an approximate bounding box from the convex hull of joint points
            let xs = validPoints.values.map(\.x)
            let ys = validPoints.values.map(\.y)
            let minX = xs.min()!, maxX = xs.max()!
            let minY = ys.min()!, maxY = ys.max()!

            // Add a small padding so the box doesn't clip the body edges
            let pad: CGFloat = 0.04
            let box = CGRect(x: max(0, minX - pad),
                             y: max(0, minY - pad),
                             width: min(1, (maxX - minX) + pad * 2),
                             height: min(1, (maxY - minY) + pad * 2))

            return BodyDetectionResult(boundingBox: box, joints: validPoints)
        }
    }
}
