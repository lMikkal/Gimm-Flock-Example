//
//  ContentView.swift
//  GIMM Flock
//

import SwiftUI
import Combine

struct ContentView: View {
    var body: some View {
        NavigationStack {
            MultiplayerRootView()
        }
    }
}

// MARK: - Multiplayer Flow
struct MultiplayerRootView: View {
    @StateObject private var webSocketManager = WebSocketManager()
    @State private var isLoggedIn = false
    @State private var displayName: String = ""

    var body: some View {
        Group {
            if isLoggedIn {
                CameraChatView(
                    displayName: displayName,
                    webSocketManager: webSocketManager,
                    onLogout: {
                        webSocketManager.disconnect()
                        isLoggedIn = false
                    }
                )
            } else {
                NameEntryView { name in
                    displayName = name
                    webSocketManager.connect(tag: name)
                    isLoggedIn = true
                }
            }
        }
        .animation(.default, value: isLoggedIn)
        .navigationTitle("Multiplayer")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Name Entry
struct NameEntryView: View {
    var onContinue: (String) -> Void
    @State private var nameInput: String = ""

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 64))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 12) {
                TextField("Enter your name", text: $nameInput)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }

            Button {
                let name = nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                let sanitized = name.replacingOccurrences(of: "[^a-zA-Z0-9_]", with: "", options: .regularExpression)
                guard sanitized.count >= 2 else { return }
                onContinue(sanitized)
            } label: {
                HStack {
                    Spacer()
                    Text("Continue")
                        .fontWeight(.semibold)
                    Spacer()
                }
                .padding()
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.white)
            }
            .padding(.top, 8)

            Text("Enter a display name to use in chat.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 4)

            Spacer()
        }
        .padding()
    }
}

// MARK: - Data Models
struct Message: Identifiable, Equatable, Codable {
    var id: String = UUID().uuidString
    let author: String
    let text: String
    var timestamp: Date = Date()
}

// MARK: - AR Camera View
struct ARCameraView: View {
    @Binding var cameraPosition: CameraChatView.CameraPosition
    var onlineUsers: [String]
    var currentUser: String
    @ObservedObject var webSocketManager: WebSocketManager  // ✅ ADDED
    var displayName: String                                  // ✅ ADDED

    @StateObject private var detector = VisionBodyFaceDetector()
    @StateObject private var assignmentManager = TagAssignmentManager()

    @State private var pendingFaceCenter: CGPoint?
    @State private var pendingBodyCenter: CGPoint?
    @State private var showingPicker = false
    @State private var isOriginLocked = false   // ← driven by logo detection

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ARViewContainer(
                detector: detector,
                assignmentManager: assignmentManager,
                webSocketManager: webSocketManager,
                displayName: displayName,
                isOriginLocked: $isOriginLocked,  // ← new binding
                onBoxTapped: { faceCenter, bodyCenter in
                    pendingFaceCenter = faceCenter
                    pendingBodyCenter = bodyCenter
                    showingPicker     = true
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 16))

            // Scan overlay — visible on launch, fades away after logo is detected
            QRScannerOverlay(isOriginLocked: $isOriginLocked)

            VStack(alignment: .trailing, spacing: 4) {
                if !detector.faceResults.isEmpty {
                    Label("\(detector.faceResults.count) face(s)", systemImage: "face.smiling")
                        .font(.caption2)
                        .padding(6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                if !detector.bodyResults.isEmpty {
                    Label("\(detector.bodyResults.count) body(s)", systemImage: "figure.stand")
                        .font(.caption2)
                        .padding(6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity)
        .frame(height: UIScreen.main.bounds.height * 0.5)
        .padding([.horizontal, .top])
        .sheet(isPresented: $showingPicker) {
            UserPickerSheet(
                onlineUsers: onlineUsers,
                currentUser: currentUser,
                assignmentManager: assignmentManager,
                faceCenter: pendingFaceCenter,
                bodyCenter: pendingBodyCenter
            )
            .presentationDetents([.medium, .fraction(0.35)])
        }
    }
}

// MARK: - User Picker Sheet
struct UserPickerSheet: View {
    let onlineUsers: [String]
    let currentUser: String
    @ObservedObject var assignmentManager: TagAssignmentManager
    let faceCenter: CGPoint?
    let bodyCenter: CGPoint?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                let allUsers = ([currentUser] + onlineUsers)
                    .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                if allUsers.isEmpty {
                    ContentUnavailableView(
                        "No one online",
                        systemImage: "person.slash",
                        description: Text("Nobody else is connected right now.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(allUsers, id: \.self) { user in
                                Button {
                                    assignmentManager.assign(tag: user, faceCenter: faceCenter, bodyCenter: bodyCenter)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Image(systemName: "person.circle.fill")
                                            .foregroundStyle(user == currentUser ? .orange : Color.accentColor)
                                        Text(user)
                                            .foregroundStyle(.primary)
                                        if user == currentUser {
                                            Text("You")
                                                .font(.caption2)
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(.orange, in: Capsule())
                                        }
                                        Spacer()
                                        if assignmentManager.assignments[user] != nil {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.green)
                                        }
                                    }
                                }
                            }
                        } header: {
                            let parts = [faceCenter != nil ? "face" : nil,
                                         bodyCenter != nil ? "body" : nil]
                                .compactMap { $0 }.joined(separator: " + ")
                            Text("Assign \(parts.isEmpty ? "box" : parts) to...")
                        }

                        if !assignmentManager.assignments.isEmpty {
                            Section("Current Assignments") {
                                ForEach(Array(assignmentManager.assignments.values), id: \.tag) { assignment in
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(assignment.tag)
                                                .fontWeight(.medium)
                                            HStack(spacing: 6) {
                                                if assignment.faceCenter != nil {
                                                    Label("Face", systemImage: "face.smiling")
                                                        .font(.caption2)
                                                        .foregroundStyle(.cyan)
                                                }
                                                if assignment.bodyCenter != nil {
                                                    Label("Body", systemImage: "figure.stand")
                                                        .font(.caption2)
                                                        .foregroundStyle(.yellow)
                                                }
                                            }
                                        }
                                        Spacer()
                                        Button("Clear") {
                                            assignmentManager.unassign(tag: assignment.tag)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Tag a Person")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Extracted UI Components
struct MessageRowView: View {
    let message: Message
    let showAuthor: Bool
    let isCurrentUser: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showAuthor {
                Text(message.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            }

            Text(message.text)
                .padding(10)
                .background {
                    if isCurrentUser {
                        RoundedRectangle(cornerRadius: 10).fill(Color.blue.opacity(0.15))
                    } else if message.author == "Server" {
                        RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.15))
                    } else {
                        RoundedRectangle(cornerRadius: 10).fill(.thinMaterial)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
        }
    }
}

struct ChatInputBar: View {
    @Binding var draft: String
    let isConnected: Bool
    let onSend: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .padding(10)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .disabled(!isConnected)

            Button(action: onSend) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(10)
                    .background {
                        if isConnected {
                            Circle().fill(Color.accentColor)
                        } else {
                            Circle().fill(Color.gray)
                        }
                    }
            }
            .disabled(!isConnected)
        }
        .padding()
    }
}

// MARK: - Core Chat Interface
struct CameraChatView: View {
    enum CameraPosition { case front, back }

    var displayName: String
    @ObservedObject var webSocketManager: WebSocketManager
    var onLogout: () -> Void

    @State private var draft: String = ""
    @State private var cameraPosition: CameraPosition = .back

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { webSocketManager.connectionError != nil },
            set: { if !$0 { webSocketManager.connectionError = nil } }
        )
    }

    var body: some View {
        VStack(spacing: 0) {

            ARCameraView(
                cameraPosition: $cameraPosition,
                onlineUsers: webSocketManager.onlineUsers,
                currentUser: displayName,
                webSocketManager: webSocketManager,  // ✅ ADDED
                displayName: displayName             // ✅ ADDED
            )

            Divider()

            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(webSocketManager.messages.enumerated()), id: \.element.id) { index, message in
                                let showAuthor = (index == 0) || (webSocketManager.messages[index - 1].author != message.author)
                                MessageRowView(
                                    message: message,
                                    showAuthor: showAuthor,
                                    isCurrentUser: message.author == displayName
                                )
                                .padding(.top, index == 0 ? 12 : 0)
                                .id(message.id)
                            }
                        }
                    }
                    .onChange(of: webSocketManager.messages) { _, new in
                        guard let lastID = new.last?.id else { return }
                        withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
                    }
                }

                HStack {
                    Image(systemName: "person")
                    Text(displayName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !webSocketManager.isConnected {
                        Text("Reconnecting...")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)

                ChatInputBar(draft: $draft, isConnected: webSocketManager.isConnected) {
                    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    webSocketManager.sendMessage(trimmed)
                    draft = ""
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(webSocketManager.isConnected ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                        .shadow(color: webSocketManager.isConnected ? Color.green.opacity(0.5) : .clear, radius: 3)
                    Text(webSocketManager.isConnected ? "Connected" : "Connecting...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 16) {
                    Button {
                        webSocketManager.getActiveTags()
                    } label: {
                        Image(systemName: "person.3.sequence.fill")
                    }
                    Button("Logout") { onLogout() }
                }
            }
        }
        .alert("Connection Error", isPresented: alertBinding) {
            Button("OK") { webSocketManager.connectionError = nil }
        } message: {
            Text(webSocketManager.connectionError ?? "Unknown error")
        }
    }
}

#Preview {
    ContentView()
}
