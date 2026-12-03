import SwiftUI
import RealityKit

/// Scan « haute qualité » : Object Capture d'Apple (photogrammétrie guidée par le LiDAR).
/// Idéal pour les petits / moyens objets (≈ 5 cm à 1 m). Calcul fait sur l'iPhone.
@MainActor
final class CaptureModel: ObservableObject {
    enum Phase: Equatable { case idle, capturing, reconstructing(Double), done, failed(String) }

    @Published var session: ObjectCaptureSession?
    @Published var state: ObjectCaptureSession.CaptureState = .initializing
    @Published var phase: Phase = .idle
    @Published var resultURL: URL?

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ObjectCapture")
    private var imagesDir: URL { root.appendingPathComponent("Images") }
    private var checkpointDir: URL { root.appendingPathComponent("Checkpoint") }

    func start() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: checkpointDir, withIntermediateDirectories: true)

        let s = ObjectCaptureSession()
        var config = ObjectCaptureSession.Configuration()
        config.checkpointDirectory = checkpointDir
        s.start(imagesDirectory: imagesDir, configuration: config)
        session = s
        phase = .capturing

        Task {
            for await newState in s.stateUpdates {
                self.state = newState
                if case .completed = newState {
                    self.session = nil // libère la caméra avant le calcul
                    await self.reconstruct()
                } else if case .failed(let err) = newState {
                    self.phase = .failed(err.localizedDescription)
                    self.session = nil
                }
            }
        }
    }

    private func reconstruct() async {
        phase = .reconstructing(0)
        let out = root.appendingPathComponent("scan.usdz")
        do {
            var config = PhotogrammetrySession.Configuration()
            config.checkpointDirectory = checkpointDir
            let ps = try PhotogrammetrySession(input: imagesDir, configuration: config)
            try ps.process(requests: [.modelFile(url: out)])
            for try await output in ps.outputs {
                switch output {
                case .requestProgress(_, let fraction):
                    phase = .reconstructing(fraction)
                case .requestError(_, let error):
                    phase = .failed(error.localizedDescription)
                case .processingComplete:
                    resultURL = out
                    phase = .done
                default:
                    break
                }
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

struct ObjectCaptureScreen: View {
    @StateObject private var model = CaptureModel()
    @State private var mesh: Mesh?
    @State private var showExport = false
    @State private var loadError: String?

    var body: some View {
        Group {
            if !ObjectCaptureSession.isSupported {
                ContentUnavailableView("Object Capture indisponible",
                    systemImage: "exclamationmark.triangle",
                    description: Text("Nécessite iOS 17+ et un iPhone avec LiDAR. Utilise le mode Scan LiDAR."))
            } else {
                switch model.phase {
                case .idle:
                    VStack(spacing: 16) {
                        Image(systemName: "cube.transparent").font(.system(size: 60))
                        Text("Pose l'objet sur une surface dégagée, bien éclairée, sans reflets. Tu feras le tour de l'objet en 1 à 3 passages.")
                            .multilineTextAlignment(.center).padding(.horizontal)
                        Button("Commencer") { model.start() }.buttonStyle(.borderedProminent)
                    }
                case .capturing:
                    captureView
                case .reconstructing(let f):
                    VStack(spacing: 12) {
                        ProgressView(value: f)
                        Text("Reconstruction 3D… \(Int(f * 100)) %")
                        Text("Garde l'app ouverte. Cela peut prendre quelques minutes.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.padding()
                case .done:
                    VStack(spacing: 16) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 60)).foregroundStyle(.green)
                        Button("Traiter et exporter") { openResult() }.buttonStyle(.borderedProminent)
                        if let err = loadError { Text(err).foregroundStyle(.red) }
                    }
                case .failed(let msg):
                    VStack(spacing: 16) {
                        Text("Échec : \(msg)").foregroundStyle(.red).padding()
                        Button("Réessayer") { model.start() }
                    }
                }
            }
        }
        .navigationTitle("Object Capture")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showExport) {
            if let mesh { ExportScreen(rawMesh: mesh, hasLabels: false, usdzURL: model.resultURL) }
        }
    }

    @ViewBuilder private var captureView: some View {
        if let session = model.session {
            ZStack(alignment: .bottom) {
                ObjectCaptureView(session: session).ignoresSafeArea()
                VStack(spacing: 10) {
                    if session.userCompletedScanPass {
                        HStack {
                            Button("Nouveau passage") { session.beginNewScanPass() }
                                .buttonStyle(.bordered)
                            Button("Terminer") { session.finish() }
                                .buttonStyle(.borderedProminent)
                        }
                    } else {
                        switch model.state {
                        case .ready:
                            Button("Détecter l'objet") { _ = session.startDetecting() }
                                .buttonStyle(.borderedProminent)
                        case .detecting:
                            Text("Ajuste la boîte autour de l'objet").font(.footnote)
                            Button("Lancer la capture") { session.startCapturing() }
                                .buttonStyle(.borderedProminent)
                        case .capturing:
                            Text("\(session.numberOfShotsTaken) photos · tourne lentement")
                                .font(.footnote).padding(6)
                                .background(.ultraThinMaterial, in: Capsule())
                            Button("Terminer maintenant") { session.finish() }
                                .buttonStyle(.bordered)
                        default:
                            ProgressView()
                        }
                    }
                }
                .padding(.bottom, 30)
            }
        } else {
            ProgressView()
        }
    }

    private func openResult() {
        guard let url = model.resultURL else { return }
        do {
            mesh = try MeshLoader.load(url: url)
            showExport = true
        } catch {
            loadError = "Lecture du modèle impossible : \(error.localizedDescription)"
        }
    }
}
