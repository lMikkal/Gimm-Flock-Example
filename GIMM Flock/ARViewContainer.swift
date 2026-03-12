//
//  ARViewContainer.swift
//  GIMM Flock
//

import SwiftUI
import ARKit
import RealityKit
import Vision
import Combine

// MARK: - SwiftUI Wrapper

struct ARViewContainer: UIViewRepresentable {
    
    @ObservedObject var detector: VisionBodyFaceDetector
    @ObservedObject var assignmentManager: TagAssignmentManager
    @ObservedObject var webSocketManager: WebSocketManager
    var displayName: String
    /// Bound to the parent so the SwiftUI overlay reacts when the logo is detected.
    @Binding var isOriginLocked: Bool

    /// Called when the user taps a bounding box.
    /// Provides the nearest face center AND nearest body center (either may be nil)
    /// so the parent can assign a name to both simultaneously.
    var onBoxTapped: ((_ faceCenter: CGPoint?, _ bodyCenter: CGPoint?) -> Void)?
    
    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero)
        arView.translatesAutoresizingMaskIntoConstraints = false
        
        context.coordinator.arView = arView
        // Pass a closure so the Coordinator can flip the SwiftUI binding on lock
        context.coordinator.onOriginLocked = { [self] in
            isOriginLocked = true
        }
        
        // Session config
        let config = ARWorldTrackingConfiguration()

        // Load your logo reference image
        if let referenceImages = ARReferenceImage.referenceImages(
            inGroupNamed: "AR Resources", bundle: nil) {
            config.detectionImages = referenceImages
            config.maximumNumberOfTrackedImages = 1
        }

        config.planeDetection = [.horizontal]
        arView.session.run(config)
        
        // Overlay layer
        let overlayLayer = DetectionOverlayLayer()
        overlayLayer.frame = arView.bounds
        overlayLayer.onLayout = { [weak arView, weak overlayLayer] in
            overlayLayer?.frame = arView?.bounds ?? .zero
        }
        arView.layer.addSublayer(overlayLayer)
        context.coordinator.overlayLayer = overlayLayer
        
        // Tap recognizer for box assignment
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTap(_:)))
        arView.addGestureRecognizer(tap)
        
        arView.session.delegate = context.coordinator
        context.coordinator.webSocketManager = webSocketManager
        context.coordinator.displayName = displayName
        context.coordinator.setupCubeSync(webSocketManager: webSocketManager, displayName: displayName)
        return arView
    }
    
    func updateUIView(_ uiView: ARView, context: Context) {
        context.coordinator.onBoxTapped = onBoxTapped
        context.coordinator.updateOverlay(
            faces: detector.faceResults,
            bodies: detector.bodyResults,
            assignments: assignmentManager,
            viewSize: uiView.bounds.size
        )
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(detector: detector, assignmentManager: assignmentManager)
    }
    
    // MARK: - Coordinator
    
    final class Coordinator: NSObject, ARSessionDelegate {
        private let detector: VisionBodyFaceDetector
        private let assignmentManager: TagAssignmentManager
        var overlayLayer: DetectionOverlayLayer?
        var onBoxTapped: ((_ faceCenter: CGPoint?, _ bodyCenter: CGPoint?) -> Void)?
        
        var webSocketManager: WebSocketManager?
        var displayName: String = ""
        /// Called (on main thread) the moment the logo image anchor is first detected.
        var onOriginLocked: (() -> Void)?
        private var cubeEntities: [String: AnchorEntity] = [:]
        /// IDs of cubes placed locally that haven't yet been echoed back by the server.
        /// These are protected from the remote-sync pruning pass.
        private var pendingCubeIds: Set<String> = []
        private var cancellables = Set<AnyCancellable>()
        weak var arView: ARView?
        
        private var logoAnchor: ARImageAnchor?
        private(set) var isOriginLocked: Bool = false
        
        init(detector: VisionBodyFaceDetector, assignmentManager: TagAssignmentManager) {
            self.detector = detector
            self.assignmentManager = assignmentManager
        }
        
        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            let orientation = currentOrientation()
            detector.process(pixelBuffer: frame.capturedImage, orientation: orientation)
            
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.assignmentManager.updateCenters(
                    faces: self.detector.faceResults.map(\.boundingBox),
                    bodies: self.detector.bodyResults.map(\.boundingBox)
                )
            }
        }
        
        func session(_ session: ARSession, didFailWithError error: Error) {
            print("[ARSession] Error: \(error.localizedDescription)")
        }
        
        func sessionWasInterrupted(_ session: ARSession) {
            print("[ARSession] Interrupted")
        }
        
        func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
            for anchor in anchors {
                guard let imageAnchor = anchor as? ARImageAnchor,
                      imageAnchor.referenceImage.name == "flock_logo" else { continue }
                logoAnchor = imageAnchor
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if !self.isOriginLocked {
                        self.isOriginLocked = true
                        self.onOriginLocked?()
                        print("[Origin] ✅ World origin locked to logo anchor.")
                        self.refreshAllCubePositions()
                    }
                }
            }
        }
        
        func updateOverlay(faces: [FaceDetectionResult],
                           bodies: [BodyDetectionResult],
                           assignments: TagAssignmentManager,
                           viewSize: CGSize) {
            overlayLayer?.update(faces: faces,
                                 bodies: bodies,
                                 assignments: assignments,
                                 viewSize: viewSize)
        }
        
        // MARK: - Cube Sync
        
        func setupCubeSync(webSocketManager: WebSocketManager, displayName: String) {
            self.webSocketManager = webSocketManager
            self.displayName = displayName
            webSocketManager.$cubes
                .receive(on: DispatchQueue.main)
                .sink { [weak self] cubes in self?.updateCubes(from: cubes) }
                .store(in: &cancellables)
        }
        
        private func addCubeEntity(for cube: Cube) {
            guard let arView = arView else { return }
            guard cubeEntities[cube.id] == nil else { return }
            guard isOriginLocked else {
                print("[Cube] Origin not yet locked — deferring cube \(cube.id)")
                return
            }

            let worldPosition = logoToWorldSpace(cube.position.simd)
            let anchorEntity = AnchorEntity(world: worldPosition)

            let color: UIColor = cube.ownerTag == displayName ? .blue : .green
            let material = SimpleMaterial(color: color, isMetallic: false)
            let cubeEntity = ModelEntity(mesh: .generateBox(size: 0.1), materials: [material])

            anchorEntity.addChild(cubeEntity)
            arView.scene.addAnchor(anchorEntity)
            cubeEntities[cube.id] = anchorEntity
        }
        private func updateCubes(from cubes: [Cube]) {
            for cube in cubes {
                // Once the server echoes a cube back, it's no longer pending
                pendingCubeIds.remove(cube.id)
                if cubeEntities[cube.id] == nil {
                    addCubeEntity(for: cube)
                }
            }
            let remoteIds = Set(cubes.map { $0.id })
            for (id, entity) in cubeEntities {
                // Never prune a cube we placed locally but haven't heard back about yet
                guard !pendingCubeIds.contains(id) else { continue }
                if !remoteIds.contains(id) {
                    entity.removeFromParent()
                    cubeEntities.removeValue(forKey: id)
                }
            }
        }
        
        // MARK: - Tap Handling
        
        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view as? ARView else { return }
            let tapPoint = recognizer.location(in: view)
            let viewSize = view.bounds.size
            guard viewSize.width > 0, viewSize.height > 0 else { return }
            
            let normTap = CGPoint(
                x: tapPoint.x / viewSize.width,
                y: 1.0 - (tapPoint.y / viewSize.height)
            )
            
            let faceBoxes = detector.faceResults.map(\.boundingBox)
            let bodyBoxes = detector.bodyResults.map(\.boundingBox)
            
            let tappedFace = faceBoxes.first { $0.contains(normTap) }
            let tappedBody = bodyBoxes.first { $0.contains(normTap) }
            
            if tappedFace != nil || tappedBody != nil {
                // Tap was on a person — do name tag assignment
                let nearestFace = faceBoxes.min { hypot($0.mid.x - normTap.x, $0.mid.y - normTap.y) < hypot($1.mid.x - normTap.x, $1.mid.y - normTap.y) }
                let nearestBody = bodyBoxes.min { hypot($0.mid.x - normTap.x, $0.mid.y - normTap.y) < hypot($1.mid.x - normTap.x, $1.mid.y - normTap.y) }
                let pairDistance: CGFloat = 0.50
                let faceCenter = nearestFace.map { hypot($0.mid.x - normTap.x, $0.mid.y - normTap.y) < pairDistance ? $0.mid : nil } ?? nil
                let bodyCenter = nearestBody.map { hypot($0.mid.x - normTap.x, $0.mid.y - normTap.y) < pairDistance ? $0.mid : nil } ?? nil
                onBoxTapped?(faceCenter, bodyCenter)
                
            } else {
                // Tap was on empty space — place a cube
                guard isOriginLocked else {
                    print("[Cube] ⚠️ Scan the Flock logo first to lock the world origin.")
                    return
                }

                let raycastResults = view.raycast(from: tapPoint, allowing: .existingPlaneGeometry, alignment: .horizontal)
                guard let firstResult = raycastResults.first else {
                    print("No horizontal plane detected for cube placement")
                    return
                }

                let worldPosition = firstResult.worldTransform.position
                let logoRelativePosition = worldToLogoSpace(worldPosition)
                let cubeId = UUID().uuidString
                let cube = Cube(id: cubeId, ownerTag: displayName,
                                simdPosition: logoRelativePosition,
                                simdRotation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))

                // Place locally at world position for instant feedback (no round-trip conversion)
                let anchorEntity = AnchorEntity(world: worldPosition)
                let color: UIColor = .blue
                let material = SimpleMaterial(color: color, isMetallic: false)
                let cubeEntity = ModelEntity(mesh: .generateBox(size: 0.1), materials: [material])
                anchorEntity.addChild(cubeEntity)
                view.scene.addAnchor(anchorEntity)
                cubeEntities[cube.id] = anchorEntity

                // Mark as pending so the remote-sync pass won't prune it
                // before the server echo arrives and adds it to wsm.cubes
                pendingCubeIds.insert(cube.id)
                webSocketManager?.sendCubeLocation(cube)
            }
        }
        
        // MARK: - World Origin Helpers

        private func worldToLogoSpace(_ worldPos: SIMD3<Float>) -> SIMD3<Float> {
            guard let logoTransform = logoAnchor?.transform else { return worldPos }
            let logoInverse = simd_inverse(logoTransform)
            let worldPos4 = SIMD4<Float>(worldPos.x, worldPos.y, worldPos.z, 1)
            return (logoInverse * worldPos4).xyz
        }

        private func logoToWorldSpace(_ logoPos: SIMD3<Float>) -> SIMD3<Float> {
            guard let logoTransform = logoAnchor?.transform else { return logoPos }
            let logoPos4 = SIMD4<Float>(logoPos.x, logoPos.y, logoPos.z, 1)
            return (logoTransform * logoPos4).xyz
        }

        private func refreshAllCubePositions() {
            guard isOriginLocked, let wsm = webSocketManager else { return }
            for cube in wsm.cubes {
                if let existing = cubeEntities[cube.id] {
                    let newWorld = logoToWorldSpace(cube.position.simd)
                    existing.move(to: Transform(translation: newWorld),
                                  relativeTo: nil,
                                  duration: 0.15)
                } else {
                    addCubeEntity(for: cube)
                }
            }
        }
        
        // MARK: - Orientation
        
        private func currentOrientation() -> CGImagePropertyOrientation {
            let uiOrientation: UIInterfaceOrientation = {
                if Thread.isMainThread {
                    return UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }
                        .first?.interfaceOrientation ?? .portrait
                } else {
                    switch UIDevice.current.orientation {
                    case .portrait:           return .portrait
                    case .portraitUpsideDown: return .portraitUpsideDown
                    case .landscapeLeft:      return .landscapeRight
                    case .landscapeRight:     return .landscapeLeft
                    default:                  return .portrait
                    }
                }
            }()
            switch uiOrientation {
            case .portrait:           return .right
            case .portraitUpsideDown: return .left
            case .landscapeLeft:      return .down
            case .landscapeRight:     return .up
            default:                  return .right
            }
        }
    }
    
    // MARK: - CALayer Overlay
    
    final class DetectionOverlayLayer: CALayer {
        
        private var boxLayers: [CALayer] = []
        var onLayout: (() -> Void)?
        
        override func layoutSublayers() {
            super.layoutSublayers()
            onLayout?()
        }
        
        func update(faces: [FaceDetectionResult],
                    bodies: [BodyDetectionResult],
                    assignments: TagAssignmentManager,
                    viewSize: CGSize) {
            boxLayers.forEach { $0.removeFromSuperlayer() }
            boxLayers.removeAll()
            
            guard viewSize.width > 0, viewSize.height > 0 else { return }
            
            for face in faces {
                let rect = flippedDenormalized(face.boundingBox, in: viewSize)
                let label = assignments.labelForFace(face.boundingBox) ?? "Face"
                drawBox(rect: rect, color: label == "Face" ? .cyan : .green, label: label)
            }
            
            for body in bodies {
                let rect = flippedDenormalized(body.boundingBox, in: viewSize)
                let label = assignments.labelForBody(body.boundingBox) ?? "Body"
                drawBox(rect: rect, color: label == "Body" ? .yellow : .green, label: label)
            }
        }
        
        // MARK: - Helpers
        
        /// Vision bottom-left → CALayer top-left, denormalized to pixel rect
        private func flippedDenormalized(_ normalized: CGRect, in size: CGSize) -> CGRect {
            CGRect(
                x:      normalized.minX * size.width,
                y:      (1.0 - normalized.maxY) * size.height,
                width:  normalized.width  * size.width,
                height: normalized.height * size.height
            )
        }
        
        private func drawBox(rect: CGRect, color: UIColor, label: String) {
            // Box outline
            let box = CAShapeLayer()
            box.zPosition = (color == .cyan) ? 2 : 1  // faces on top of bodies
            box.frame = bounds
            box.path = UIBezierPath(roundedRect: rect, cornerRadius: 6).cgPath
            box.fillColor = color.withAlphaComponent(0.08).cgColor
            box.strokeColor = color.cgColor
            box.lineWidth = 2.5
            box.actions = ["path": NSNull(), "position": NSNull()]
            addSublayer(box)
            boxLayers.append(box)
            
            // Label badge — widen dynamically for longer names
            let labelWidth = max(46, CGFloat(label.count) * 8 + 12)
            let text = CATextLayer()
            text.zPosition = box.zPosition + 0.5
            text.string = label
            text.fontSize = 11
            text.foregroundColor = color.cgColor
            text.backgroundColor = UIColor.black.withAlphaComponent(0.55).cgColor
            text.cornerRadius = 3
            text.masksToBounds = true
            text.contentsScale = UIScreen.main.scale
            text.frame = CGRect(x: rect.minX + 4,
                                y: rect.minY - 20,
                                width: labelWidth,
                                height: 17)
            addSublayer(text)
            boxLayers.append(text)
        }
    }
    
    // MARK: - CGRect helper
        
    } // ← closing brace of ARViewContainer

    extension CGRect {
        var mid: CGPoint { CGPoint(x: midX, y: midY) }
    }

extension simd_float4x4 {
    var position: SIMD3<Float> {
        SIMD3(columns.3.x, columns.3.y, columns.3.z)
    }
    var rotationMatrix: float3x3 {
        float3x3(columns.0.xyz, columns.1.xyz, columns.2.xyz)
    }
}

extension SIMD4 {
    var xyz: SIMD3<Scalar> {
        SIMD3(x, y, z)
    }
}
