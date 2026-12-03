import SwiftUI
import ARKit
import RealityKit

/// Scan « rapide » : maillage LiDAR temps réel d'ARKit (précision ~1–2 cm).
/// Idéal pour les objets moyens / gros (meubles, pièces, statues…).
final class LidarScanner: ObservableObject {
    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    @Published var pieces = 0
    @Published var isRunning = false
    private var timer: Timer?

    static var isSupported: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
    }

    func start() {
        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .meshWithClassification
        config.planeDetection = [.horizontal]
        arView.debugOptions.insert(.showSceneUnderstanding) // maillage filaire en direct
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        isRunning = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.pieces = self.arView.session.currentFrame?.anchors.filter { $0 is ARMeshAnchor }.count ?? 0
        }
    }

    /// Arrête le scan et renvoie le maillage complet (coordonnées monde, mètres).
    func stop() -> Mesh {
        timer?.invalidate()
        let anchors = arView.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        arView.session.pause()
        isRunning = false

        var mesh = Mesh()
        var labels: [UInt8] = []
        for anchor in anchors {
            let g = anchor.geometry
            let base = UInt32(mesh.vertices.count)
            let t = anchor.transform

            // Sommets
            let vb = g.vertices
            let vptr = vb.buffer.contents()
            for i in 0..<vb.count {
                let p = vptr.advanced(by: vb.offset + vb.stride * i).assumingMemoryBound(to: Float.self)
                let w = t * SIMD4<Float>(p[0], p[1], p[2], 1)
                mesh.vertices.append(SIMD3(w.x, w.y, w.z))
            }

            // Faces
            let fb = g.faces
            let fptr = fb.buffer.contents()
            let bpi = fb.bytesPerIndex
            for i in 0..<fb.count {
                var tri = SIMD3<UInt32>()
                for k in 0..<3 {
                    let p = fptr.advanced(by: (i * 3 + k) * bpi)
                    let idx: UInt32 = bpi == 4
                        ? p.assumingMemoryBound(to: UInt32.self).pointee
                        : UInt32(p.assumingMemoryBound(to: UInt16.self).pointee)
                    tri[k] = base + idx
                }
                mesh.faces.append(tri)
            }

            // Classification par face (sol, mur, table…)
            if let cls = g.classification {
                let cptr = cls.buffer.contents()
                for i in 0..<fb.count {
                    labels.append(cptr.advanced(by: cls.offset + cls.stride * i)
                        .assumingMemoryBound(to: UInt8.self).pointee)
                }
            } else {
                labels.append(contentsOf: repeatElement(0, count: fb.count))
            }
        }
        mesh.faceLabels = labels
        return mesh
    }
}

/// Classes ARKit considérées comme « décor » à retirer.
enum StructureLabels {
    static let all: Set<UInt8> = [
        UInt8(ARMeshClassification.floor.rawValue),
        UInt8(ARMeshClassification.wall.rawValue),
        UInt8(ARMeshClassification.ceiling.rawValue),
        UInt8(ARMeshClassification.table.rawValue),
        UInt8(ARMeshClassification.window.rawValue),
        UInt8(ARMeshClassification.door.rawValue)
    ]
}

struct ARViewContainer: UIViewRepresentable {
    let arView: ARView
    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct LidarScanScreen: View {
    @StateObject private var scanner = LidarScanner()
    @State private var result: Mesh?
    @State private var showExport = false

    var body: some View {
        ZStack(alignment: .bottom) {
            if LidarScanner.isSupported {
                ARViewContainer(arView: scanner.arView).ignoresSafeArea()
            } else {
                ContentUnavailableView("LiDAR indisponible",
                    systemImage: "exclamationmark.triangle",
                    description: Text("Cet appareil ne supporte pas la reconstruction LiDAR."))
            }

            VStack(spacing: 12) {
                if scanner.isRunning {
                    Text("Tourne lentement autour de l'objet · \(scanner.pieces) zones")
                        .font(.footnote).padding(8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Button {
                    if scanner.isRunning {
                        result = scanner.stop()
                        showExport = true
                    } else {
                        scanner.start()
                    }
                } label: {
                    Label(scanner.isRunning ? "Terminer le scan" : "Démarrer le scan",
                          systemImage: scanner.isRunning ? "stop.fill" : "record.circle")
                        .frame(maxWidth: .infinity).padding()
                }
                .buttonStyle(.borderedProminent)
                .tint(scanner.isRunning ? .red : .blue)
                .disabled(!LidarScanner.isSupported)
            }
            .padding()
        }
        .navigationTitle("Scan LiDAR")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showExport) {
            if let result { ExportScreen(rawMesh: result, hasLabels: true) }
        }
        .onDisappear { if scanner.isRunning { _ = scanner.stop() } }
    }
}
