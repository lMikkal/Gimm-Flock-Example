//
//  TrackedPerson.swift
//  GIMM Flock
//
//  The canonical data model for a single tracked person in the scene.
//  Designed to be extended with LiDAR depth and UWB proximity without
//  breaking any existing Vision/assignment code.
//

import Foundation
import CoreGraphics

// MARK: - Tracked Person

struct TrackedPerson: Identifiable, Codable {
    // MARK: Core identity
    /// Stable UUID — the authoritative key. Never changes for the lifetime of this assignment.
    let id: UUID

    /// The display name assigned by the user (from the online user list).
    /// Optional because a person can be visually detected before being named.
    var displayName: String?

    // MARK: Vision tracking (normalized 0-1 Vision coords, origin bottom-left)
    var faceCenter: CGPoint?
    var bodyCenter: CGPoint?

    // MARK: LiDAR (to be populated by ARFrame.sceneDepth)
    /// Estimated distance in meters from the camera to this person.
    /// Derived from LiDAR depth map sampled at the body/face center pixel.
    var lidarDepthMeters: Float?

    /// When the depth reading was last updated. Lets us expire stale readings.
    var lidarTimestamp: Date?

    // MARK: UWB (to be populated by NearbyInteraction framework)
    /// The NearbyInteraction discovery token identifier string.
    /// Stored as String because NIDiscoveryToken itself isn't Codable.
    var uwbPeerTokenID: String?

    /// Raw UWB distance reading in meters.
    var uwbDistanceMeters: Float?

    /// Azimuth angle from UWB in radians (horizontal direction to peer).
    var uwbAzimuth: Float?

    /// 0.0-1.0 confidence that this visual detection and the UWB peer are
    /// the same physical person, based on distance cross-check.
    var uwbVisualMatchConfidence: Float?

    // MARK: - Init

    init(id: UUID = UUID(), displayName: String? = nil,
         faceCenter: CGPoint? = nil, bodyCenter: CGPoint? = nil) {
        self.id = id
        self.displayName = displayName
        self.faceCenter = faceCenter
        self.bodyCenter = bodyCenter
    }

    // MARK: - Computed helpers

    /// True if this person has been given a display name.
    var isNamed: Bool { displayName != nil }

    /// True if we have both a LiDAR reading and a UWB reading to cross-check.
    var canCrossCheck: Bool {
        lidarDepthMeters != nil && uwbDistanceMeters != nil
    }

    /// Simple distance delta cross-check. Returns true if LiDAR and UWB
    /// agree within `threshold` meters — strong signal they're the same person.
    func lidarUWBMatch(threshold: Float = 0.5) -> Bool {
        guard let lidar = lidarDepthMeters, let uwb = uwbDistanceMeters else { return false }
        return abs(lidar - uwb) < threshold
    }
}

// MARK: - CGPoint Codable support
// CGPoint isn't Codable by default; we add it here so TrackedPerson can serialize cleanly.

extension CGPoint: Codable {
    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        let x = try container.decode(CGFloat.self)
        let y = try container.decode(CGFloat.self)
        self.init(x: x, y: y)
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(x)
        try container.encode(y)
    }
}
