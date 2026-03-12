//
//  WebSocketManager.swift
//  GIMM Flock
//
//  Created by Jerry Denning on 2/25/26.
//

import Foundation
import Combine

/// A robust, SwiftUI-ready manager for handling WebSocket connections.
class WebSocketManager: ObservableObject {
    
    // MARK: - Properties
    private var webSocketTask: URLSessionWebSocketTask?
    private let session = URLSession(configuration: .default)
    private let serverURL = "wss://appleserver-itzi.onrender.com"
    
    // Timer to keep the connection alive (The Heartbeat)
    private var pingTimer: AnyCancellable?
    
    // Store our own tag to display our messages locally
    private var currentTag: String = "Me"
    
    // Published properties to bind directly to your UI
    @Published var isConnected: Bool = false
    @Published var messages: [Message] = []
    @Published var connectionError: String? = nil
    /// Tracks currently connected users, updated from tag_list responses
    @Published var onlineUsers: [String] = []
    
    // Cubes are persisted to UserDefaults so they survive app restarts.
    @Published private(set) var cubes: [Cube] = []

    private let cubesKey = "flock.persisted_cubes"

    // MARK: - Persistence

    func loadCubesFromDisk() {
        guard let data = UserDefaults.standard.data(forKey: cubesKey),
              let saved = try? JSONDecoder().decode([Cube].self, from: data) else { return }
        cubes = saved
        print("[Cubes] Loaded \(saved.count) cube(s) from disk.")
    }

    private func saveCubesToDisk() {
        guard let data = try? JSONEncoder().encode(cubes) else { return }
        UserDefaults.standard.set(data, forKey: cubesKey)
    }

    // Merge an incoming cube (from server) without clobbering a newer local copy.
    private func mergeCube(_ incoming: Cube) {
        if let index = cubes.firstIndex(where: { $0.id == incoming.id }) {
            if incoming.createdAt >= cubes[index].createdAt {
                cubes[index] = incoming
            }
        } else {
            cubes.append(incoming)
        }
    }

    // MARK: - Initialization & Connection
    
    // FIXED: Added the 'tag' parameter expected by ContentView
    func connect(tag: String) {
        self.currentTag = tag
        guard let url = URL(string: serverURL) else {
            print("Invalid URL format.")
            DispatchQueue.main.async {
                self.connectionError = "Invalid URL format."
            }
            return
        }
        
        webSocketTask = session.webSocketTask(with: url)
        webSocketTask?.resume()
        
        DispatchQueue.main.async {
            self.isConnected = true
            self.connectionError = nil
        }
        
        print("Connecting to \(serverURL) with tag: \(tag)...")
        
        // FIXED: URLSession buffers messages perfectly. Send registration instantly upon clicking Continue!
        registerTag()
        
        loadCubesFromDisk()
        receiveMessage()
        startPingTimer()
    }
    
    func disconnect() {
        stopPingTimer()
        webSocketTask?.cancel(with: .goingAway, reason: "User initiated disconnect".data(using: .utf8))
        
        DispatchQueue.main.async {
            self.isConnected = false
        }
        print("Disconnected from server.")
    }
    
    // MARK: - Sending & Receiving
    
    /// Sends raw JSON text strings to the WebSocket
    private func sendRawMessage(_ text: String) {
        let message = URLSessionWebSocketTask.Message.string(text)
        
        webSocketTask?.send(message) { [weak self] error in
            if let error = error {
                print("Failed to send raw message: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self?.connectionError = "Failed to send: \(error.localizedDescription)"
                }
            }
        }
    }
    
    // FIXED: Extracted a clean, JSON-safe registration method
    private func registerTag() {
        let payload: [String: Any] = [
            "type": "register_tag",
            "tag": self.currentTag
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let jsonString = String(data: data, encoding: .utf8) {
            sendRawMessage(jsonString)
            print("Sent register_tag command for: \(self.currentTag)")
        }
    }
    
    func sendMessage(_ text: String) {
        let payload: [String: Any] = [
            "type": "send_message",
            "text": text
        ]
        
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let jsonString = String(data: data, encoding: .utf8) {
            
            sendRawMessage(jsonString)
            
            // Server broadcasts to *other* clients, so we append our own message locally
            DispatchQueue.main.async {
                let ownMessage = Message(author: self.currentTag, text: text)
                self.messages.append(ownMessage)
            }
        }
    }
    
    // FIXED: Mapped to the correct server command
    func getActiveTags() {
        let command = "{\"type\":\"get_active_tags\"}"
        sendRawMessage(command)
        print("Requested active tags from server.")
    }
    
    /// Ask the server to replay all saved cube locations.
    func getCubes() {
        let command = "{\"type\":\"get_cubes\"}"
        sendRawMessage(command)
        print("[Cubes] Requested saved cubes from server.")
    }

    /// Fetch previous messages from the server
    func getMessages() {
        let command = "{\"type\":\"get_messages\", \"limit\": 50}"
        sendRawMessage(command)
        print("Requested message history.")
    }
    
    private func receiveMessage() {
        webSocketTask?.receive { [weak self] result in
            guard let self = self else { return }
            
            switch result {
            case .failure(let error):
                print("WebSocket encountered an error: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.stopPingTimer()
                    self.connectionError = error.localizedDescription
                }
                
            case .success(let socketMessage):
                switch socketMessage {
                case .string(let text):
                    
                    // FIXED: Upgraded to JSONSerialization to prevent strict Decodable crashes
                    DispatchQueue.main.async {
                        guard let data = text.data(using: .utf8),
                              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let type = dict["type"] as? String else {
                            print("Could not parse JSON dict from server: \(text)")
                            return
                        }
                        
                        switch type {
                        case "pong":
                            // Silently drop heartbeat pongs
                            break
                            
                        case "connected":
                            print("Server confirmed connection handshake!")
                            
                        case "register_response":
                            let success = dict["success"] as? Bool ?? false
                            if success {
                                print("Registration successful. Fetching history...")
                                if let confirmedTag = dict["tag"] as? String {
                                    self.currentTag = confirmedTag
                                }
                                self.getMessages()
                                self.getActiveTags()  // populate onlineUsers immediately on login
                                self.getCubes()       // ask server for any saved cubes
                            } else {
                                self.connectionError = dict["message"] as? String ?? "Registration failed."
                            }
                            
                        case "new_message":
                            if let msgText = dict["text"] as? String,
                               let author = dict["from"] as? String {
                                let newMsg = Message(author: author, text: msgText)
                                self.messages.append(newMsg)
                            }
                            
                        case "message_history":
                            if let history = dict["messages"] as? [[String: Any]] {
                                let oldMessages: [Message] = history.compactMap { msgDict in
                                    guard let msgText = msgDict["text"] as? String,
                                          let author = msgDict["from"] as? String else { return nil }
                                    return Message(author: author, text: msgText)
                                }
                                self.messages = oldMessages
                            }
                            
                        case "tag_list":
                            if let tags = dict["tags"] as? [String] {
                                self.onlineUsers = tags
                                let listString = tags.joined(separator: ", ")
                                let systemMsg = Message(author: "Server", text: "Active users: \(listString)")
                                self.messages.append(systemMsg)
                            }
                            
                        case "cube_list":
                            // Server bulk-replays all persisted cubes on join
                            if let list = dict["cubes"] as? [[String: Any]] {
                                for cubeDict in list { self.handleCubeUpdate(cubeDict) }
                            }

                        case "cube_location_update":
                            self.handleCubeUpdate(dict)
                            
                        case "error":
                            self.connectionError = dict["message"] as? String ?? "Server error"
                            
                        case "message_response":
                            break
                            
                        default:
                            print("Unhandled server message type: \(type)")
                        }
                    }
                    
                case .data(let data):
                    print("Received binary data of size: \(data.count) bytes")
                    
                @unknown default:
                    print("Received an unknown message type.")
                }
                
                // Keep listening
                self.receiveMessage()
            }
        }
    }
    
    // MARK: - Maintenance (The Heartbeat)
    
    private func startPingTimer() {
        stopPingTimer()
        pingTimer = Timer.publish(every: 30, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.sendPing()
            }
    }
    
    private func stopPingTimer() {
        pingTimer?.cancel()
        pingTimer = nil
    }
    
    func sendPing() {
        webSocketTask?.sendPing { [weak self] error in
            if let error = error {
                print("Ping failed: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self?.isConnected = false
                    self?.stopPingTimer()
                }
            }
        }
        
        let customPing = "{\"type\":\"ping\"}"
        sendRawMessage(customPing)
    }
    
    private func handleCubeUpdate(_ dict: [String: Any]) {
        guard let cubeId = dict["cubeId"] as? String,
              let posDict = dict["position"] as? [String: Any],
              let rotDict = dict["rotation"] as? [String: Any],
              let ownerTag = dict["from"] as? String ?? dict["ownerTag"] as? String else {
            return
        }

        guard let x = posDict["x"] as? NSNumber,
              let y = posDict["y"] as? NSNumber,
              let z = posDict["z"] as? NSNumber else { return }

        let rx = (rotDict["x"] as? NSNumber)?.floatValue ?? 0
        let ry = (rotDict["y"] as? NSNumber)?.floatValue ?? 0
        let rz = (rotDict["z"] as? NSNumber)?.floatValue ?? 0
        let rw = (rotDict["w"] as? NSNumber)?.floatValue

        let position = Cube.Position(x: x.floatValue, y: y.floatValue, z: z.floatValue)
        let rotation = Cube.Rotation(x: rx, y: ry, z: rz, w: rw)

        let createdAt: Date
        if let timestamp = dict["createdAt"] as? TimeInterval {
            createdAt = Date(timeIntervalSince1970: timestamp)
        } else {
            createdAt = Date()
        }

        let cube = Cube(
            id: cubeId,
            ownerTag: ownerTag,
            position: position,
            rotation: rotation,
            createdAt: createdAt
        )

        self.mergeCube(cube)
        self.saveCubesToDisk()
    }
    
    func sendCubeLocation(_ cube: Cube) {
        let payload: [String: Any] = [
            "type": "cube_location",
            "cubeId": cube.id,
            "position": ["x": cube.position.x, "y": cube.position.y, "z": cube.position.z],
            "rotation": ["x": cube.rotation.x, "y": cube.rotation.y, "z": cube.rotation.z, "w": cube.rotation.w as Any],
            "ownerTag": cube.ownerTag,
            "createdAt": cube.createdAt.timeIntervalSince1970
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let jsonString = String(data: data, encoding: .utf8) {
            sendRawMessage(jsonString)
        }
    }
}
