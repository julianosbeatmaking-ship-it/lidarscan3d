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
    @Published var shots = 0
    @Published var passCompleted = false
    @Published var passNumber = 1
    @Published var feedback: [String] = []

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ObjectCapture")
    private var imagesDir: URL { root.appendingPathComponent("Images") }
    private var checkpointDir: URL { root.appendingPathComponent("Checkpoint") }
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    func start() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: checkpointDir, withIntermediateDirectories: true)

        let s = ObjectCaptureSession()
        var config = ObjectCaptureSession.Configuration()
        config.checkpointDirectory = checkpointDir
        config.isOverCaptureEnabled = true // photos en plus = plus de détails
        s.start(imagesDirectory: imagesDir, configuration: config)
        session = s
        phase = .capturing
        shots = 0; passNumber = 1; passCompleted = false; feedback = []

        // Suivi de l'état (étapes)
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
        // Suivi en direct : nombre de photos, conseils, fin de tour
        Task {
            while let cur = self.session, cur === s {
                let n = s.numberOfShotsTaken
                if n > self.shots { self.haptic.impactOccurred() } // petite vibration à chaque photo
                self.shots = n
                self.passCompleted = s.userCompletedScanPass
                self.feedback = s.feedback.compactMap(Self.message)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    func newPass(flip: Bool) {
        guard let s = session else { return }
        if flip { s.beginNewScanPassAfterFlip() } else { s.beginNewScanPass() }
        passNumber += 1
    }

    static func message(_ f: ObjectCaptureSession.Feedback) -> String? {
        switch f {
        case .objectTooClose: return "Trop près : recule un peu"
        case .objectTooFar: return "Trop loin : rapproche-toi"
        case .movingTooFast: return "Trop rapide : ralentis"
        case .environmentLowLight: return "Lumière faible : ajoute de l'éclairage"
        case .environmentTooDark: return "Trop sombre : allume la lumière"
        case .outOfFieldOfView: return "L'objet sort du cadre : recentre-le"
        case .objectNotFlippable: return "Objet pas idéal à retourner : fais plutôt un tour plus haut ou plus bas"
        case .overCapturing: return "Assez de photos sur cette zone : continue à tourner"
        case .objectNotDetected: return "Objet non détecté : vise-le avec le point central"
        default: return nil
        }
    }

    private func reconstruct() async {
        phase = .reconstructing(0)
        let out = root.appendingPathComponent("scan.usdz")
        do {
            var config = PhotogrammetrySession.Configuration()
            config.checkpointDirectory = checkpointDir
            config.featureSensitivity = .high   // meilleurs détails sur les surfaces peu texturées
            config.sampleOrdering = .sequential // photos prises en tournant = plus rapide et plus fiable
            config.isObjectMaskingEnabled = true // ignore le fond
            let ps = try PhotogrammetrySession(input: imagesDir, configuration: config)
            try ps.process(requests: [.modelFile(url: out)])
            for try await output in ps.outputs {
                switch output {
                case .requestProgress(_, let fraction):
                    phase = .reconstructing(fraction)
                case .requestError(_, let error):
                    phase = .failed(error.localizedDescription)
                case .processingComplete:
                    if case .failed = phase { break }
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
    var dental = false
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
                    intro
                case .capturing:
                    captureView
                case .reconstructing(let f):
                    VStack(spacing: 12) {
                        ProgressView(value: f)
                        Text("Reconstruction 3D… \(Int(f * 100)) %").font(.headline)
                        Text("\(model.shots) photos utilisées. Garde l'app ouverte et l'écran allumé : cela prend en général 2 à 10 minutes.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding()
                    .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
                    .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
                case .done:
                    VStack(spacing: 16) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 60)).foregroundStyle(.green)
                        Text("Modèle 3D prêt !").font(.headline)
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
        .navigationTitle(dental ? "Moulage dentaire – photo" : "Object Capture")
        .onDisappear {
            if model.phase == .capturing { model.session?.cancel() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showExport) {
            if let mesh { ExportScreen(rawMesh: mesh, hasLabels: false, usdzURL: model.resultURL) }
        }
    }

    private var intro: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "cube.transparent").font(.system(size: 54)).frame(maxWidth: .infinity)
                Text("Avant de commencer").font(.title3.bold())
                Label("Pose l'objet sur une table dégagée, avec de l'espace pour tourner autour.", systemImage: "move.3d")
                Label("Lumière douce et uniforme, sans soleil direct ni reflets.", systemImage: "lightbulb")
                Label("Fond uni et différent de l'objet (ex. objet clair sur nappe sombre).", systemImage: "square.2.layers.3d")
                Label("Évite les objets transparents, très brillants ou totalement unis : un peu de texture aide beaucoup.", systemImage: "exclamationmark.circle")
                Label("Compte 1 à 3 tours, à environ 30–50 cm de l'objet.", systemImage: "arrow.triangle.2.circlepath")
                if dental {
                    Text("Moulage dentaire").font(.headline).padding(.top, 6)
                    Label("Pose le moulage sur un support sombre, surélevé (ex. un pot retourné) pour bien voir tout autour.", systemImage: "cylinder")
                    Label("Le plâtre blanc et lisse manque de repères : saupoudre très légèrement de talc ou dessine quelques points au crayon sur le socle.", systemImage: "pencil.tip")
                    Label("Approche-toi à 20–30 cm et fais un tour supplémentaire bien au-dessus des dents.", systemImage: "arrow.down.circle")
                }
                Button { model.start() } label: {
                    Text("Commencer").frame(maxWidth: .infinity).padding(6)
                }
                .buttonStyle(.borderedProminent).padding(.top, 8)
            }
            .padding()
        }
    }

    // MARK: Écran de capture avec guidage

    private var step: (title: String, text: String) {
        if model.passCompleted {
            return ("Tour \(model.passNumber) terminé ✓",
                    "Pour capturer le dessous, retourne l'objet puis touche « Objet retourné ». Sinon, fais un autre tour plus haut/plus bas, ou termine.")
        }
        switch model.state {
        case .initializing: return ("Préparation…", "Démarrage de la caméra et du LiDAR.")
        case .ready: return ("Étape 1/3 · Viser", "Place le point blanc au centre de l'écran sur l'objet, puis touche « Détecter l'objet ».")
        case .detecting: return ("Étape 2/3 · Cadrer", "Une boîte entoure l'objet. Tire sur ses bords pour qu'elle l'englobe entièrement, puis touche « Lancer la capture ».")
        case .capturing: return ("Étape 3/3 · Tourner autour (tour \(model.passNumber))",
                                 "Tourne lentement autour de l'objet en gardant la même distance. Le cercle se remplit au fur et à mesure ; l'iPhone vibre à chaque photo.")
        case .finishing: return ("Finalisation…", "Enregistrement des photos.")
        default: return ("", "")
        }
    }

    @ViewBuilder private var captureView: some View {
        if let session = model.session {
            ZStack {
                ObjectCaptureView(session: session).ignoresSafeArea()

                VStack(spacing: 8) {
                    // Bandeau d'instructions
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.title).font(.headline)
                        Text(step.text).font(.subheadline)
                        if case .capturing = model.state {
                            Text("📸 \(model.shots) photos").font(.subheadline.bold())
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))

                    // Conseils en direct
                    ForEach(model.feedback, id: \.self) { msg in
                        Label(msg, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.orange.opacity(0.9), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    Spacer()

                    // Boutons
                    VStack(spacing: 10) {
                        if model.passCompleted {
                            Button { model.newPass(flip: true) } label: { wide("Objet retourné – nouveau tour") }
                                .buttonStyle(.borderedProminent)
                            Button { model.newPass(flip: false) } label: { wide("Nouveau tour sans retourner") }
                                .buttonStyle(.bordered)
                            Button { session.finish() } label: { wide("Terminer et créer le modèle 3D") }
                                .buttonStyle(.borderedProminent).tint(.green)
                        } else {
                            switch model.state {
                            case .ready:
                                Button { _ = session.startDetecting() } label: { wide("Détecter l'objet") }
                                    .buttonStyle(.borderedProminent)
                            case .detecting:
                                Button { session.startCapturing() } label: { wide("Lancer la capture") }
                                    .buttonStyle(.borderedProminent)
                                Button { session.resetDetection() } label: { wide("Recommencer la détection") }
                                    .buttonStyle(.bordered)
                            case .capturing:
                                Button { session.finish() } label: { wide("Terminer maintenant") }
                                    .buttonStyle(.bordered)
                                    .disabled(model.shots < 20)
                            default:
                                ProgressView()
                            }
                        }
                    }
                }
                .padding()
            }
            .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        } else {
            ProgressView()
        }
    }

    private func wide(_ s: String) -> some View {
        Text(s).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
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
