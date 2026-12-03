import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var importing = false
    @State private var imported: Mesh?
    @State private var showExport = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    modeLink("Objet – photo (recommandé)", "Le plus détaillé, avec couleurs. Objets de 5 cm à 1 m.",
                             "camera.aperture") { ObjectCaptureScreen() }
                    modeLink("Objet – LiDAR précis", "Rapide, fonctionne sur les objets unis. Précision 0,5 à 4 mm selon la taille.",
                             "cube.transparent") { ObjectLidarScreen() }
                    modeLink("Pièce / gros meuble", "Maillage LiDAR de la pièce entière (précision 2–5 cm).",
                             "house") { LidarScanScreen() }
                } header: {
                    Text("Nouveau scan")
                }

                Section {
                    modeLink("Moulage – LiDAR précis", "Boîte de 10 cm, précision ≈ 0,6 mm.",
                             "mouth") { ObjectLidarScreen(initialHalfSize: 0.05, dental: true) }
                    modeLink("Moulage – photo", "Object Capture avec conseils pour plâtre et résine.",
                             "camera.macro") { ObjectCaptureScreen(dental: true) }
                    modeLink("Dents en bouche (expérimental)", "Caméra avant Face ID, dents serrées. Approximatif, non médical.",
                             "face.smiling") { MouthScanScreen() }
                } header: {
                    Text("Dentaire")
                }

                Section("Fichier existant") {
                    Button {
                        importing = true
                    } label: {
                        Label("Ouvrir un USDZ / OBJ / STL / PLY", systemImage: "folder")
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle("LidarScan3D")
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.usdz, .usd, UTType(filenameExtension: "obj") ?? .data,
                                                UTType(filenameExtension: "stl") ?? .data,
                                                UTType(filenameExtension: "ply") ?? .data]) { result in
                switch result {
                case .success(let url):
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    do {
                        // Copie locale (ModelIO a besoin d'un accès direct)
                        let local = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
                        try? FileManager.default.removeItem(at: local)
                        try FileManager.default.copyItem(at: url, to: local)
                        var m = try MeshLoader.load(url: local)
                        // Fichiers d'impression (en mm) : on repasse en mètres et l'axe Z vertical devient Y
                        if url.pathExtension.lowercased() != "usdz" {
                            let s = m.bounds.max - m.bounds.min
                            if max(s.x, s.y, s.z) > 10 {
                                m.vertices = m.vertices.map { SIMD3($0.x, $0.z, -$0.y) / 1000 }
                            }
                        }
                        imported = m
                        error = nil
                        showExport = true
                    } catch {
                        self.error = error.localizedDescription
                    }
                case .failure(let e):
                    error = e.localizedDescription
                }
            }
            .navigationDestination(isPresented: $showExport) {
                if let imported { ExportScreen(rawMesh: imported, hasLabels: false) }
            }
        }
    }

    private func modeLink<D: View>(_ title: String, _ subtitle: String, _ icon: String,
                                   @ViewBuilder destination: @escaping () -> D) -> some View {
        NavigationLink {
            destination()
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: icon)
            }
        }
    }
}
