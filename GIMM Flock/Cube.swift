//
//  Cube.swift
//  FlockApp
//
//  Created by Boon Burns on 3/4/26.
//


//
//  Cube.swift
//  Flock
//
//  Created by GIMM 310 Canonical on 2/26/26.
//

import Foundation
import simd

/// Represents a cube placed in the AR world.
struct Cube: Identifiable, Codable {
    let id: String
    let ownerTag: String
    let position: Position
    let rotation: Rotation
    let createdAt: Date
    
    struct Position: Codable {
        let x: Float
        let y: Float
        let z: Float
        
        var simd: SIMD3<Float> { SIMD3(x, y, z) }
    }
    
    struct Rotation: Codable {
        let x: Float
        let y: Float
        let z: Float
        let w: Float?
        
        var simdQuat: simd_quatf? {
            guard let w = w else { return nil }
            return simd_quatf(ix: x, iy: y, iz: z, r: w)
        }
    }
    
    init(id: String = UUID().uuidString, ownerTag: String, position: Position, rotation: Rotation, createdAt: Date = Date()) {
        self.id = id
        self.ownerTag = ownerTag
        self.position = position
        self.rotation = rotation
        self.createdAt = createdAt
    }
    
    init(id: String, ownerTag: String, simdPosition: SIMD3<Float>, simdRotation: simd_quatf, createdAt: Date = Date()) {
        self.id = id
        self.ownerTag = ownerTag
        self.position = Position(x: simdPosition.x, y: simdPosition.y, z: simdPosition.z)
        self.rotation = Rotation(x: simdRotation.imag.x, y: simdRotation.imag.y, z: simdRotation.imag.z, w: simdRotation.real)
        self.createdAt = createdAt
    }
}
