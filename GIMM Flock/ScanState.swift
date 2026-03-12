//
//  ScanState.swift
//  GIMM Flock
//
//  Created by Jojo Noyes on 3/11/26.
//


//
//  QRScannerOverlay.swift
//  GIMM Flock
//
//  Shows a compact "scan to start" camera window on first launch.
//  Once the Flock logo AR image anchor is detected (origin locked),
//  the overlay dismisses and the full-size AR view takes over.
//

import SwiftUI
import ARKit
import RealityKit

// MARK: - Scan State

enum ScanState {
    case scanning   // compact square camera, waiting for logo
    case locked     // logo found — transition to full AR
}

// MARK: - Scanner Overlay View

/// Drop this into CameraChatView above the ARCameraView.
/// It renders a small scanning window; on lock it fades away revealing the full AR.
struct QRScannerOverlay: View {
    /// Bind this to the coordinator's isOriginLocked (passed up via a @State/@Binding chain)
    @Binding var isOriginLocked: Bool

    @State private var scanState: ScanState = .scanning
    @State private var pulseScale: CGFloat = 1.0
    @State private var showSuccess: Bool = false

    var body: some View {
        Group {
            if scanState == .scanning {
                scanningView
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
        .animation(.easeInOut(duration: 0.5), value: scanState)
        .onChange(of: isOriginLocked) { _, locked in
            guard locked else { return }
            // Brief success flash, then dismiss
            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                showSuccess = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                withAnimation(.easeInOut(duration: 0.45)) {
                    scanState = .locked
                }
            }
        }
    }

    // MARK: - Compact scanning window

    private var scanningView: some View {
        ZStack {
            // Dimmed backdrop over the full-size AR view below
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 24) {
                Spacer()

                // Title
                VStack(spacing: 6) {
                    Text("Scan Flock Logo")
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                    Text("Point your camera at the Flock logo\nto lock the shared AR world origin.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 32)

                // The compact camera "window" — just a styled frame over the live AR below
                ZStack {
                    // Live camera passthrough is the ARView behind this overlay;
                    // we just cut a visual hole with a clear RoundedRectangle.
                    RoundedRectangle(cornerRadius: 20)
                        .fill(.clear)
                        .frame(width: 220, height: 220)

                    // Corner bracket guides
                    ScannerBrackets(color: showSuccess ? .green : .white,
                                    cornerLength: 28,
                                    lineWidth: 3.5)
                        .frame(width: 220, height: 220)
                        .scaleEffect(pulseScale)
                        .animation(
                            showSuccess ? .none :
                            Animation.easeInOut(duration: 1.2).repeatForever(autoreverses: true),
                            value: pulseScale
                        )

                    if showSuccess {
                        // Checkmark flash on lock
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 64, weight: .bold))
                            .foregroundStyle(.green)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .onAppear {
                    pulseScale = 0.94
                }

                // Status pill
                HStack(spacing: 8) {
                    if showSuccess {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(.green)
                        Text("Origin locked!")
                            .foregroundStyle(.green)
                            .fontWeight(.semibold)
                    } else {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.85)
                        Text("Searching for logo…")
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .font(.subheadline)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())

                Spacer()
                Spacer()
            }
        }
    }
}

// MARK: - Corner Bracket Shape

private struct ScannerBrackets: View {
    var color: Color
    var cornerLength: CGFloat
    var lineWidth: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let cl = cornerLength
            let lw = lineWidth
            let r: CGFloat = 8  // corner radius of bracket

            ZStack {
                // Top-left
                BracketCorner(rotation: .degrees(0))
                    .stroke(color, style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    .frame(width: cl, height: cl)
                    .position(x: cl / 2, y: cl / 2)

                // Top-right
                BracketCorner(rotation: .degrees(90))
                    .stroke(color, style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    .frame(width: cl, height: cl)
                    .position(x: w - cl / 2, y: cl / 2)

                // Bottom-left
                BracketCorner(rotation: .degrees(270))
                    .stroke(color, style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    .frame(width: cl, height: cl)
                    .position(x: cl / 2, y: h - cl / 2)

                // Bottom-right
                BracketCorner(rotation: .degrees(180))
                    .stroke(color, style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    .frame(width: cl, height: cl)
                    .position(x: w - cl / 2, y: h - cl / 2)
            }
        }
    }
}

private struct BracketCorner: Shape {
    var rotation: Angle

    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Draws an L-shape at the top-left corner; rotated for the other three
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path.applying(
            CGAffineTransform(translationX: -rect.midX, y: -rect.midY)
                .concatenating(CGAffineTransform(rotationAngle: rotation.radians))
                .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY))
        )
    }
}