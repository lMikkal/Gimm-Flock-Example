//
//  TagAssignmentManager.swift
//  GIMM Flock
//
//  Manages the list of TrackedPersons in the scene.
//  Keyed internally by UUID for stability; exposes name-based lookups for the UI.
//
//  TRACKING STRATEGY:
//  - Each person owns a face slot and/or body slot (exclusive — no sharing)
//  - If a person's box is NOT found in the current frame, their missedFrames counter
//    increments. After `maxMissedFrames` consecutive misses, their centers are
//    FROZEN (set to nil) so the ghost center can't drift onto someone else's box.
//  - The assignment (name + UUID) is KEPT — they just show as untracked until
//    their box reappears close to where it was last seen.
//  - When they re-enter the FOV, the first box within maxSnapDistance re-locks them.
//

import Foundation
import CoreGraphics
import Combine

enum DetectionKind { case face, body }

final class TagAssignmentManager: ObservableObject {

    /// The authoritative list of all tracked people, keyed by their stable UUID.
    @Published private(set) var people: [UUID: TrackedPerson] = [:]

    var peopleList: [TrackedPerson] {
        people.values.sorted { ($0.displayName ?? "") < ($1.displayName ?? "") }
    }

    // How close a box must be to be considered a match (normalized 0-1 Vision space)
    private let maxSnapDistance: CGFloat = 0.30

    // How many consecutive frames without a matching box before we freeze the center.
    // At ~30fps this is about 1 second of grace before the ghost is cleared.
    private let maxMissedFrames = 30

    // Per-person missed-frame counters, keyed by UUID
    private var faceMissedFrames: [UUID: Int] = [:]
    private var bodyMissedFrames: [UUID: Int] = [:]

    // MARK: - Assignment

    func assign(tag: String, faceCenter: CGPoint?, bodyCenter: CGPoint?) {
        if let existing = people.first(where: { $0.value.displayName == tag }) {
            people[existing.key]?.faceCenter = faceCenter
            people[existing.key]?.bodyCenter = bodyCenter
            // Reset miss counters on fresh assignment
            faceMissedFrames[existing.key] = 0
            bodyMissedFrames[existing.key] = 0
        } else {
            let person = TrackedPerson(displayName: tag,
                                       faceCenter: faceCenter,
                                       bodyCenter: bodyCenter)
            people[person.id] = person
            faceMissedFrames[person.id] = 0
            bodyMissedFrames[person.id] = 0
        }
    }

    func unassign(tag: String) {
        if let key = people.first(where: { $0.value.displayName == tag })?.key {
            people.removeValue(forKey: key)
            faceMissedFrames.removeValue(forKey: key)
            bodyMissedFrames.removeValue(forKey: key)
        }
    }

    // Compatibility shim for ContentView's "Current Assignments" section
    var assignments: [String: PersonAssignment] {
        Dictionary(uniqueKeysWithValues: people.values.compactMap { person -> (String, PersonAssignment)? in
            guard let name = person.displayName else { return nil }
            return (name, PersonAssignment(tag: name,
                                           faceCenter: person.faceCenter,
                                           bodyCenter: person.bodyCenter))
        })
    }

    // MARK: - Per-frame tracking

    func updateCenters(faces: [CGRect], bodies: [CGRect]) {
        guard !people.isEmpty else { return }

        // ---- FACE TRACKING ----
        // Build claim table: which person wants which face box
        var faceClaims: [Int: [(id: UUID, dist: CGFloat)]] = [:]
        for (id, person) in people {
            guard let fc = person.faceCenter else { continue }
            for (i, box) in faces.enumerated() {
                let d = hypot(box.center.x - fc.x, box.center.y - fc.y)
                if d < maxSnapDistance {
                    faceClaims[i, default: []].append((id, d))
                }
            }
        }

        // Award each box to its closest claimer (exclusive)
        var wonFaceBox = Set<UUID>()   // people who matched a box this frame
        var usedFaceBox = Set<Int>()
        for (boxIdx, id, _) in faceClaims.flatMap({ idx, c in c.map { (idx, $0.id, $0.dist) } })
                                         .sorted(by: { $0.2 < $1.2 }) {
            guard !usedFaceBox.contains(boxIdx) else { continue }
            guard people[id]?.faceCenter != nil else { continue }
            people[id]?.faceCenter = faces[boxIdx].center
            faceMissedFrames[id] = 0
            wonFaceBox.insert(id)
            usedFaceBox.insert(boxIdx)
        }

        // Increment miss counter for anyone who didn't match a face box
        for id in people.keys where people[id]?.faceCenter != nil && !wonFaceBox.contains(id) {
            let missed = (faceMissedFrames[id] ?? 0) + 1
            faceMissedFrames[id] = missed
            if missed >= maxMissedFrames {
                // Person has left the FOV — freeze their face center so it
                // can't ghost-snap onto a different person's box
                people[id]?.faceCenter = nil
                faceMissedFrames[id] = 0
            }
        }

        // ---- BODY TRACKING ----
        var bodyClaims: [Int: [(id: UUID, dist: CGFloat)]] = [:]
        for (id, person) in people {
            guard let bc = person.bodyCenter else { continue }
            for (i, box) in bodies.enumerated() {
                let d = hypot(box.center.x - bc.x, box.center.y - bc.y)
                if d < maxSnapDistance {
                    bodyClaims[i, default: []].append((id, d))
                }
            }
        }

        var wonBodyBox = Set<UUID>()
        var usedBodyBox = Set<Int>()
        for (boxIdx, id, _) in bodyClaims.flatMap({ idx, c in c.map { (idx, $0.id, $0.dist) } })
                                         .sorted(by: { $0.2 < $1.2 }) {
            guard !usedBodyBox.contains(boxIdx) else { continue }
            guard people[id]?.bodyCenter != nil else { continue }
            people[id]?.bodyCenter = bodies[boxIdx].center
            bodyMissedFrames[id] = 0
            wonBodyBox.insert(id)
            usedBodyBox.insert(boxIdx)
        }

        for id in people.keys where people[id]?.bodyCenter != nil && !wonBodyBox.contains(id) {
            let missed = (bodyMissedFrames[id] ?? 0) + 1
            bodyMissedFrames[id] = missed
            if missed >= maxMissedFrames {
                people[id]?.bodyCenter = nil
                bodyMissedFrames[id] = 0
            }
        }
    }

    // MARK: - Label lookup

    func labelForFace(_ rect: CGRect) -> String? {
        exclusiveLabel(for: rect.center, among: people.values.compactMap {
            guard let fc = $0.faceCenter, let name = $0.displayName else { return nil }
            return (name, fc)
        })
    }

    func labelForBody(_ rect: CGRect) -> String? {
        exclusiveLabel(for: rect.center, among: people.values.compactMap {
            guard let bc = $0.bodyCenter, let name = $0.displayName else { return nil }
            return (name, bc)
        })
    }

    // MARK: - Future: LiDAR

    func updateLiDAR(id: UUID, depthMeters: Float) {
        people[id]?.lidarDepthMeters = depthMeters
        people[id]?.lidarTimestamp = Date()
    }

    // MARK: - Future: UWB

    func updateUWB(id: UUID, distanceMeters: Float, azimuth: Float?) {
        people[id]?.uwbDistanceMeters = distanceMeters
        people[id]?.uwbAzimuth = azimuth
        computeMatchConfidence(for: id)
    }

    func linkUWBPeer(id: UUID, tokenID: String) {
        people[id]?.uwbPeerTokenID = tokenID
    }

    // MARK: - Private

    private func computeMatchConfidence(for id: UUID) {
        guard let person = people[id], person.canCrossCheck else { return }
        let delta = abs(person.lidarDepthMeters! - person.uwbDistanceMeters!)
        people[id]?.uwbVisualMatchConfidence = max(0, 1.0 - delta)
    }

    private func exclusiveLabel(for point: CGPoint,
                                among candidates: [(String, CGPoint)]) -> String? {
        guard !candidates.isEmpty else { return nil }
        let sorted = candidates
            .map { (tag: $0.0, dist: hypot($0.1.x - point.x, $0.1.y - point.y)) }
            .sorted { $0.dist < $1.dist }
        guard sorted[0].dist < maxSnapDistance else { return nil }
        // Require a clear winner — if two candidates are nearly equidistant, show default
        if sorted.count > 1 && (sorted[1].dist - sorted[0].dist) < 0.08 { return nil }
        return sorted[0].tag
    }
}

// Compatibility shim — keeps ContentView compiling without changes
struct PersonAssignment: Identifiable {
    let tag: String
    var id: String { tag }
    var faceCenter: CGPoint?
    var bodyCenter: CGPoint?
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
