import SwiftUI
import ARKit
import RealityKit
import AVFoundation
import simd

/// Scan des dents en bouche avec la caméra avant (TrueDepth / Face ID).
/// Astuce : les dents serrées sont solidaires du crâne. ARKit suit la tête ; on fusionne donc
/// toutes les vues dans le repère du visage, ce qui permet de bouger la tête pendant le scan.
/// ⚠️ Expérimental, précision ~1 mm au mieux : pas un usage médical.
final class MouthScanner: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase { case ready, scanning, processing }

    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    @Published var phase: Phase = .ready
    @Published var frames = 0
    @Published var hint: String?
    @Published var faceVisible = false

    private var currentFace: ARFaceAnchor?
    private var volume: TSDFVolume?
    private let queue = DispatchQueue(label: "tsdf.mouth", qos: .userInitiated)
    private var busy = false
    private var lastTime: TimeInterval = 0

    static var isSupported: Bool { ARFaceTrackingConfiguration.isSupported }

    func startSession() {
        let c = ARFaceTrackingConfiguration()
        arView.session.delegate = self
        arView.session.run(c, options: [.resetTracking, .removeExistingAnchors])
        phase = .ready
        frames = 0
        volume = nil
    }

    func pause() { arView.session.pause() }

    func startScan() {
        guard let face = currentFace else { hint = "Visage non détecté"; return }
        // Bouche estimée à partir du maillage du visage : entre le bout du nez et le menton
        let v = face.geometry.vertices
        guard let nose = v.max(by: { $0.z < $1.z }), let chin = v.min(by: { $0.y < $1.y }) else { return }
        let mouth = SIMD3<Float>(0, nose.y + 0.4 * (chin.y - nose.y), nose.z - 0.03)
        volume = TSDFVolume(center: mouth, halfSize: 0.045, resolution: 160) // boîte 9 cm, ~0,6 mm
        frames = 0
        phase = .scanning
    }

    func finish(_ done: @escaping (Mesh) -> Void) {
        phase = .processing
        arView.session.pause()
        queue.async { [weak self] in
            guard let vol = self?.volume else { return }
            let m = vol.extractMesh()
            DispatchQueue.main.async {
                self?.busy = false
                done(m)
            }
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let face = frame.anchors.compactMap { $0 as? ARFaceAnchor }.first
        currentFace = face
        let visible = face?.isTracked ?? false
        if visible != faceVisible { faceVisible = visible }

        var newHint: String?
        if let face, visible {
            let f = face.transform.columns.3, c = frame.camera.transform.columns.3
            let dist = simd_distance(SIMD3<Float>(f.x, f.y, f.z), SIMD3<Float>(c.x, c.y, c.z))
            if dist < 0.2 { newHint = "Trop près : éloigne un peu l'iPhone" }
            else if dist > 0.4 { newHint = "Rapproche l'iPhone (20–30 cm)" }
        } else {
            newHint = "Visage non détecté"
        }
        if newHint != hint { hint = newHint }

        guard phase == .scanning, let vol = volume, let face, visible, !busy,
              frame.timestamp - lastTime > 0.06,
              let depthData = frame.capturedDepthData else { return }
        lastTime = frame.timestamp

        guard let df = Self.depthFrame(depthData, frame: frame, face: face) else { return }
        busy = true
        queue.async { [weak self] in
            vol.integrate(df, minConfidence: 0, maxDepth: 0.6)
            let count = vol.frames
            DispatchQueue.main.async {
                self?.frames = count
                self?.busy = false
            }
        }
    }

    private static func depthFrame(_ raw: AVDepthData, frame: ARFrame, face: ARFaceAnchor) -> TSDFVolume.DepthFrame? {
        let data = raw.depthDataType == kCVPixelFormatType_DepthFloat32
            ? raw : raw.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let map = data.depthDataMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let row = CVPixelBufferGetBytesPerRow(map)
        var d = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let r = base.advanced(by: y * row).assumingMemoryBound(to: Float32.self)
            for x in 0..<w { d[y * w + x] = r[x] }
        }

        // Paramètres optiques de la caméra, ramenés à la taille de la carte de profondeur
        let fx, fy, cx, cy: Float
        if let cal = data.cameraCalibrationData {
            let K = cal.intrinsicMatrix, ref = cal.intrinsicMatrixReferenceDimensions
            let sx = Float(w) / Float(ref.width), sy = Float(h) / Float(ref.height)
            fx = K[0][0] * sx; fy = K[1][1] * sy; cx = K[2][0] * sx; cy = K[2][1] * sy
        } else {
            let K = frame.camera.intrinsics, res = frame.camera.imageResolution
            let sx = Float(w) / Float(res.width), sy = Float(h) / Float(res.height)
            fx = K[0][0] * sx; fy = K[1][1] * sy; cx = K[2][0] * sx; cy = K[2][1] * sy
        }

        // Tout est exprimé dans le repère du visage : la tête peut bouger pendant le scan
        let camToFace = simd_inverse(face.transform) * frame.camera.transform
        return .init(width: w, height: h, depth: d,
                     confidence: [UInt8](repeating: 2, count: w * h),
                     fx: fx, fy: fy, cx: cx, cy: cy, camToWorld: camToFace)
    }
}

struct MouthScanScreen: View {
    @StateObject private var scanner = MouthScanner()
    @State private var result: Mesh?
    @State private var showExport = false

    var body: some View {
        ZStack {
            if MouthScanner.isSupported {
                ARViewContainer(arView: scanner.arView).ignoresSafeArea()
            } else {
                ContentUnavailableView("Caméra Face ID indisponible", systemImage: "faceid",
                                       description: Text("Cet appareil n'a pas de caméra TrueDepth."))
            }

            VStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(instructions).font(.subheadline)
                    if scanner.phase == .ready {
                        Text("Expérimental : résultat approximatif, pas d'usage médical.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))

                if let h = scanner.hint, scanner.phase != .processing {
                    Label(h, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.orange.opacity(0.9), in: Capsule())
                        .foregroundStyle(.white)
                }
                Spacer()
                controls
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
            .padding()
        }
        .navigationTitle("Dents en bouche")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if MouthScanner.isSupported { scanner.startSession() }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            scanner.pause()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .navigationDestination(isPresented: $showExport) {
            if let result { ExportScreen(rawMesh: result, hasLabels: false) }
        }
    }

    private var title: String {
        switch scanner.phase {
        case .ready: return "Préparation"
        case .scanning: return "Scan en cours"
        case .processing: return "Création du modèle 3D…"
        }
    }

    private var instructions: String {
        switch scanner.phase {
        case .ready:
            return "Bonne lumière de face. Tiens l'iPhone à 25 cm, face à toi. Serre les dents (mâchoires fermées) et souris largement en écartant bien les lèvres, puis touche « Démarrer »."
        case .scanning:
            return "Garde les dents serrées et le sourire. Tourne lentement la tête : un peu à gauche, à droite, vers le haut et vers le bas."
        case .processing:
            return "Quelques secondes…"
        }
    }

    @ViewBuilder private var controls: some View {
        switch scanner.phase {
        case .ready:
            Button { scanner.startScan() } label: {
                Text("Démarrer").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!scanner.faceVisible)
        case .scanning:
            VStack(spacing: 10) {
                Text("📸 \(scanner.frames) vues fusionnées").font(.headline)
                ProgressView(value: min(Double(scanner.frames) / 150, 1))
                Button {
                    scanner.finish { mesh in
                        result = mesh
                        showExport = true
                    }
                } label: {
                    Text("Terminer").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).tint(.green)
                .disabled(scanner.frames < 30)
            }
        case .processing:
            ProgressView()
        }
    }
}
