import SwiftUI
import ARKit
import RealityKit
import simd

// MARK: - Volume TSDF
/// Fusionne des centaines de cartes de profondeur LiDAR dans une petite boîte autour de l'objet.
/// La résolution s'adapte à la taille de la boîte : ~1 mm pour un objet de 10 cm, ~3 mm pour 50 cm.
/// C'est beaucoup plus fin que le maillage « pièce » d'ARKit (~2–5 cm).
final class TSDFVolume {
    let n: Int
    let voxel: Float
    let origin: SIMD3<Float>
    let trunc: Float
    private var tsdf: [Float]
    private var weight: [UInt8]
    private(set) var frames = 0

    struct DepthFrame {
        let width: Int, height: Int
        let depth: [Float]
        let confidence: [UInt8]
        let fx: Float, fy: Float, cx: Float, cy: Float
        let camToWorld: simd_float4x4
    }

    init(center: SIMD3<Float>, halfSize: Float, resolution: Int = 160) {
        n = resolution
        voxel = 2 * halfSize / Float(resolution)
        origin = center - SIMD3<Float>(repeating: halfSize)
        trunc = max(4 * voxel, 0.006)
        let count = resolution * resolution * resolution
        tsdf = [Float](repeating: 1, count: count)
        weight = [UInt8](repeating: 0, count: count)
    }

    func integrate(_ f: DepthFrame, minConfidence: UInt8 = 1, maxDepth: Float = 1.2) {
        let n = self.n, voxel = self.voxel, origin = self.origin, trunc = self.trunc
        let lo = origin - SIMD3<Float>(repeating: trunc)
        let hi = origin + SIMD3<Float>(repeating: Float(n) * voxel + trunc)
        let c3 = f.camToWorld.columns.3
        let camPos = SIMD3<Float>(c3.x, c3.y, c3.z)
        let steps = Int((2 * trunc / voxel).rounded(.up))

        tsdf.withUnsafeMutableBufferPointer { T in
            weight.withUnsafeMutableBufferPointer { W in
                for v in 0..<f.height {
                    for u in 0..<f.width {
                        let i = v * f.width + u
                        let d = f.depth[i]
                        if !d.isFinite || d < 0.08 || d > maxDepth || f.confidence[i] < minConfidence { continue }
                        // Pixel → espace caméra ARKit (x droite, y haut, z vers l'utilisateur) → monde
                        let pc = SIMD4<Float>((Float(u) - f.cx) / f.fx * d,
                                              -(Float(v) - f.cy) / f.fy * d,
                                              -d, 1)
                        let pw = f.camToWorld * pc
                        let p = SIMD3<Float>(pw.x, pw.y, pw.z)
                        if any(p .< lo) || any(p .> hi) { continue } // hors de la boîte : ignoré
                        let dir = simd_normalize(p - camPos)

                        for k in 0...steps {
                            let s = -trunc + Float(k) * voxel     // s > 0 : devant la surface
                            let q = p - dir * s
                            let g = (q - origin) / voxel
                            let x = Int((g.x + 0.5).rounded(.down))
                            let y = Int((g.y + 0.5).rounded(.down))
                            let z = Int((g.z + 0.5).rounded(.down))
                            if x < 0 || y < 0 || z < 0 || x >= n || y >= n || z >= n { continue }
                            let idx = x + n * (y + n * z)
                            let val = min(1, max(-1, s / trunc))
                            let w = Float(W[idx])
                            T[idx] = (T[idx] * w + val) / (w + 1)
                            if W[idx] < 100 { W[idx] += 1 }
                        }
                    }
                }
            }
        }
        frames += 1
    }

    /// Extraction de la surface (« surface nets ») → maillage en mètres.
    func extractMesh() -> Mesh {
        let n = self.n
        var cell = [Int32](repeating: -1, count: n * n * n)
        var mesh = Mesh()
        let corners: [SIMD3<Float>] = [
            SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0),
            SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(0, 1, 1), SIMD3(1, 1, 1)
        ]
        let cornerOffset = corners.map { Int($0.x) + n * (Int($0.y) + n * Int($0.z)) }
        let edges: [(Int, Int)] = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3),
                                   (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)]

        tsdf.withUnsafeBufferPointer { T in
            weight.withUnsafeBufferPointer { W in
                // 1) Un sommet par cellule traversée par la surface
                var vals = [Float](repeating: 0, count: 8)
                for z in 0..<(n - 1) {
                    for y in 0..<(n - 1) {
                        for x in 0..<(n - 1) {
                            let base = x + n * (y + n * z)
                            var ok = true
                            var neg = 0
                            for c in 0..<8 {
                                let i = base + cornerOffset[c]
                                if W[i] == 0 { ok = false; break }
                                vals[c] = T[i]
                                if T[i] < 0 { neg += 1 }
                            }
                            if !ok || neg == 0 || neg == 8 { continue }
                            var acc = SIMD3<Float>.zero
                            var cnt: Float = 0
                            for (e0, e1) in edges {
                                let v0 = vals[e0], v1 = vals[e1]
                                if (v0 < 0) != (v1 < 0) {
                                    let t = v0 / (v0 - v1)
                                    acc += corners[e0] + (corners[e1] - corners[e0]) * t
                                    cnt += 1
                                }
                            }
                            let local = SIMD3<Float>(Float(x), Float(y), Float(z)) + acc / cnt
                            cell[base] = Int32(mesh.vertices.count)
                            mesh.vertices.append(origin + local * voxel)
                        }
                    }
                }
                // 2) Deux triangles pour chaque arête de la grille qui traverse la surface
                for z in 0..<n {
                    for y in 0..<n {
                        for x in 0..<n {
                            let i0 = x + n * (y + n * z)
                            if W[i0] == 0 { continue }
                            let p = SIMD3<Int>(x, y, z)
                            for axis in 0..<3 {
                                var q = p
                                q[axis] += 1
                                if q[axis] >= n { continue }
                                let i1 = q.x + n * (q.y + n * q.z)
                                if W[i1] == 0 { continue }
                                let s0 = T[i0] < 0, s1 = T[i1] < 0
                                if s0 == s1 { continue }
                                let ua = (axis + 1) % 3, va = (axis + 2) % 3
                                if p[ua] == 0 || p[va] == 0 { continue }
                                func at(_ du: Int, _ dv: Int) -> Int32 {
                                    var r = p
                                    r[ua] -= du
                                    r[va] -= dv
                                    return cell[r.x + n * (r.y + n * r.z)]
                                }
                                let a = at(0, 0), b = at(1, 0), c = at(1, 1), d = at(0, 1)
                                if a < 0 || b < 0 || c < 0 || d < 0 { continue }
                                let A = UInt32(a), B = UInt32(b), C = UInt32(c), D = UInt32(d)
                                if s0 {
                                    mesh.faces.append(SIMD3(A, B, C)); mesh.faces.append(SIMD3(A, C, D))
                                } else {
                                    mesh.faces.append(SIMD3(A, C, B)); mesh.faces.append(SIMD3(A, D, C))
                                }
                            }
                        }
                    }
                }
            }
        }
        return mesh
    }
}

// MARK: - Scanner d'objet LiDAR

final class ObjectLidarScanner: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase { case aiming, placed, scanning, processing }

    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    @Published var phase: Phase = .aiming
    @Published var halfSize: Float = 0.12
    @Published var frames = 0
    @Published var hint: String?

    private var tapPoint: SIMD3<Float>?
    private var awayDir = SIMD3<Float>.zero
    private var tappedOnObject = false
    private var tableY: Float?
    private var center: SIMD3<Float>?
    private var boxAnchor: AnchorEntity?
    private var volume: TSDFVolume?
    private let queue = DispatchQueue(label: "tsdf", qos: .userInitiated)
    private var busy = false
    private var lastTime: TimeInterval = 0

    static var isSupported: Bool {
        ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth)
    }

    func startSession() {
        let c = ARWorldTrackingConfiguration()
        c.frameSemantics = [.smoothedSceneDepth]
        c.planeDetection = [.horizontal]
        arView.session.delegate = self
        arView.session.run(c, options: [.resetTracking, .removeExistingAnchors])
        reset()
    }

    func pause() { arView.session.pause() }

    func reset() {
        boxAnchor?.removeFromParent()
        boxAnchor = nil
        tapPoint = nil; center = nil; volume = nil
        frames = 0; hint = nil
        phase = .aiming
    }

    /// L'utilisateur touche l'objet : on place la boîte de scan autour.
    func place(at point: CGPoint) {
        guard phase == .aiming || phase == .placed,
              let hit = arView.raycast(from: point, allowing: .estimatedPlane, alignment: .any).first,
              let frame = arView.session.currentFrame else { return }
        let h = hit.worldTransform.columns.3
        let p = SIMD3<Float>(h.x, h.y, h.z)

        // Table / sol : plan horizontal le plus haut situé juste sous le point touché
        var table: Float?
        for case let plane as ARPlaneAnchor in frame.anchors where plane.alignment == .horizontal {
            let y = plane.transform.columns.3.y
            if y <= p.y + 0.01, p.y - y < 0.6, y > (table ?? -.infinity) { table = y }
        }
        tableY = table
        tappedOnObject = table.map { p.y - $0 > 0.01 } ?? true

        // Direction horizontale « vers l'arrière de l'objet » (on a touché sa face avant)
        let cam = frame.camera.transform.columns.3
        var dir = p - SIMD3<Float>(cam.x, cam.y, cam.z)
        dir.y = 0
        awayDir = simd_length(dir) > 0 ? simd_normalize(dir) : .zero

        tapPoint = p
        phase = .placed
        updateBox()
    }

    func setHalfSize(_ s: Float) {
        halfSize = s
        updateBox()
    }

    private func updateBox() {
        guard var c = tapPoint else { return }
        if tappedOnObject { c += awayDir * halfSize * 0.5 }
        if let t = tableY { c.y = t + halfSize - 0.01 } // boîte posée sur la table, 1 cm en dessous
        center = c

        boxAnchor?.removeFromParent()
        let anchor = AnchorEntity(world: c)
        var fill = UnlitMaterial(color: .systemTeal)
        fill.blending = .transparent(opacity: 0.12)
        anchor.addChild(ModelEntity(mesh: .generateBox(size: halfSize * 2), materials: [fill]))
        // Arêtes de la boîte, bien visibles
        let edge = UnlitMaterial(color: .systemTeal)
        let L = halfSize * 2, t: Float = 0.002
        for a in [-halfSize, halfSize] {
            for b in [-halfSize, halfSize] {
                let ex = ModelEntity(mesh: .generateBox(size: SIMD3(L, t, t)), materials: [edge]); ex.position = SIMD3(0, a, b)
                let ey = ModelEntity(mesh: .generateBox(size: SIMD3(t, L, t)), materials: [edge]); ey.position = SIMD3(a, 0, b)
                let ez = ModelEntity(mesh: .generateBox(size: SIMD3(t, t, L)), materials: [edge]); ez.position = SIMD3(a, b, 0)
                anchor.addChild(ex); anchor.addChild(ey); anchor.addChild(ez)
            }
        }
        arView.scene.addAnchor(anchor)
        boxAnchor = anchor
    }

    func startScan() {
        guard let c = center else { return }
        volume = TSDFVolume(center: c, halfSize: halfSize)
        frames = 0
        phase = .scanning
    }

    func finish(_ done: @escaping (Mesh) -> Void) {
        phase = .processing
        arView.session.pause()
        let table = tableY
        queue.async { [weak self] in // file d'attente série : les vues en cours sont d'abord fusionnées
            guard let vol = self?.volume else { return }
            var m = vol.extractMesh()
            if let t = table { m = m.cutBelow(y: t + 0.003) } // retire la table
            DispatchQueue.main.async {
                self?.busy = false
                done(m)
            }
        }
    }

    // Chaque image de la caméra
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard phase == .scanning, let c = center, let vol = volume else { return }

        let cam = frame.camera.transform.columns.3
        let dist = simd_distance(SIMD3<Float>(cam.x, cam.y, cam.z), c)
        var newHint: String?
        if case .limited = frame.camera.trackingState { newHint = "Bouge plus lentement" }
        else if dist < 0.2 { newHint = "Trop près : recule un peu" }
        else if dist > 0.8 { newHint = "Trop loin : rapproche-toi (30–50 cm)" }
        if newHint != hint { hint = newHint }

        guard case .normal = frame.camera.trackingState, !busy,
              frame.timestamp - lastTime > 0.08,
              let depth = frame.smoothedSceneDepth ?? frame.sceneDepth,
              let conf = depth.confidenceMap else { return }
        lastTime = frame.timestamp

        let df = Self.depthFrame(frame: frame, depth: depth.depthMap, confidence: conf)
        busy = true
        queue.async { [weak self] in
            vol.integrate(df)
            let count = vol.frames
            DispatchQueue.main.async {
                self?.frames = count
                self?.busy = false
            }
        }
    }

    private static func depthFrame(frame: ARFrame, depth: CVPixelBuffer, confidence: CVPixelBuffer) -> TSDFVolume.DepthFrame {
        CVPixelBufferLockBaseAddress(depth, .readOnly)
        CVPixelBufferLockBaseAddress(confidence, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(depth, .readOnly)
            CVPixelBufferUnlockBaseAddress(confidence, .readOnly)
        }
        let w = CVPixelBufferGetWidth(depth), h = CVPixelBufferGetHeight(depth)
        var d = [Float](repeating: 0, count: w * h)
        var c = [UInt8](repeating: 0, count: w * h)
        if let db = CVPixelBufferGetBaseAddress(depth), let cb = CVPixelBufferGetBaseAddress(confidence) {
            let dRow = CVPixelBufferGetBytesPerRow(depth), cRow = CVPixelBufferGetBytesPerRow(confidence)
            for y in 0..<h {
                let dr = db.advanced(by: y * dRow).assumingMemoryBound(to: Float32.self)
                let cr = cb.advanced(by: y * cRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<w {
                    d[y * w + x] = dr[x]
                    c[y * w + x] = cr[x]
                }
            }
        }
        // Les paramètres de la caméra sont donnés pour l'image couleur : on les ramène à la carte de profondeur
        let K = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let sx = Float(w) / Float(res.width), sy = Float(h) / Float(res.height)
        return .init(width: w, height: h, depth: d, confidence: c,
                     fx: K[0][0] * sx, fy: K[1][1] * sy, cx: K[2][0] * sx, cy: K[2][1] * sy,
                     camToWorld: frame.camera.transform)
    }
}

// MARK: - Vue AR avec « toucher pour placer »

struct TapARView: UIViewRepresentable {
    let arView: ARView
    let onTap: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }
    func makeUIView(context: Context) -> ARView {
        arView.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator,
                                                           action: #selector(Coordinator.tapped(_:))))
        return arView
    }
    func updateUIView(_ uiView: ARView, context: Context) { context.coordinator.onTap = onTap }

    final class Coordinator: NSObject {
        var onTap: (CGPoint) -> Void
        init(onTap: @escaping (CGPoint) -> Void) { self.onTap = onTap }
        @objc func tapped(_ g: UITapGestureRecognizer) { onTap(g.location(in: g.view)) }
    }
}

// MARK: - Écran

struct ObjectLidarScreen: View {
    var initialHalfSize: Float = 0.12
    var dental = false
    @StateObject private var scanner = ObjectLidarScanner()
    @State private var configured = false
    @State private var result: Mesh?
    @State private var showExport = false

    var body: some View {
        ZStack {
            if ObjectLidarScanner.isSupported {
                TapARView(arView: scanner.arView) { scanner.place(at: $0) }.ignoresSafeArea()
            } else {
                ContentUnavailableView("LiDAR indisponible", systemImage: "exclamationmark.triangle",
                                       description: Text("Cet appareil n'a pas de capteur LiDAR."))
            }

            VStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(instructions).font(.subheadline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))

                if let h = scanner.hint, scanner.phase == .scanning {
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
        .navigationTitle(dental ? "Moulage dentaire – LiDAR" : "Objet – LiDAR précis")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !configured { scanner.halfSize = initialHalfSize; configured = true }
            if ObjectLidarScanner.isSupported { scanner.startSession() }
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
        case .aiming: return "Étape 1/3 · Choisir l'objet"
        case .placed: return "Étape 2/3 · Ajuster la boîte"
        case .scanning: return "Étape 3/3 · Tourner autour"
        case .processing: return "Création du modèle 3D…"
        }
    }

    private var instructions: String {
        switch scanner.phase {
        case .aiming:
            return dental
                ? "Pose le moulage sur une table sombre et unie. S'il est blanc et brillant, une légère couche de talc aide beaucoup. Place-toi à 25 cm et touche le moulage."
                : "Pose l'objet sur une table, éloigne-toi de 40 cm et touche l'objet à l'écran."
        case .placed: return "L'objet doit être entièrement dans la boîte bleue, sans trop de marge (plus la boîte est petite, plus le scan est précis). Touche ailleurs pour la déplacer."
        case .scanning: return "Tourne lentement tout autour, à 30–50 cm, puis repasse par au-dessus. Plus il y a de vues, plus c'est propre."
        case .processing: return "Quelques secondes…"
        }
    }

    @ViewBuilder private var controls: some View {
        switch scanner.phase {
        case .aiming:
            Label("Touche l'objet", systemImage: "hand.tap").font(.headline)
        case .placed:
            VStack(spacing: 10) {
                HStack {
                    Text("Boîte : \(Int(scanner.halfSize * 200)) cm")
                    Spacer()
                    Text("précision ≈ \(String(format: "%.1f", scanner.halfSize * 2 / 160 * 1000)) mm")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                Slider(value: Binding(get: { scanner.halfSize }, set: { scanner.setHalfSize($0) }),
                       in: 0.04...0.35)
                Button { scanner.startScan() } label: {
                    Text("Démarrer le scan").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }
        case .scanning:
            VStack(spacing: 10) {
                Text("📸 \(scanner.frames) vues fusionnées").font(.headline)
                ProgressView(value: min(Double(scanner.frames) / 250, 1))
                Button {
                    scanner.finish { mesh in
                        result = mesh
                        showExport = true
                    }
                } label: {
                    Text("Terminer").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).tint(.green)
                .disabled(scanner.frames < 15)
            }
        case .processing:
            ProgressView()
        }
    }
}
