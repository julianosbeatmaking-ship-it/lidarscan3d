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
                    NavigationLink {
                        ObjectCaptureScreen()
                    } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text("Object Capture – haute qualité").font(.headline)
                                Text("Petits et moyens objets (5 cm – 1 m), détails fins")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "cube.transparent") }
                    }
                    NavigationLink {
                        LidarScanScreen()
                    } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text("Scan LiDAR – rapide").font(.headline)
                                Text("Gros objets, meubles, pièces (précision ~1–2 cm)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "dot.radiowaves.left.and.right") }
                    }
                } header: {
                    Text("Nouveau scan")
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
                        // STL/OBJ/PLY externes : souvent en mm → on repasse en mètres
                        if url.pathExtension.lowercased() != "usdz" {
                            let s = m.bounds.max - m.bounds.min
                            if max(s.x, s.y, s.z) > 10 { m.vertices = m.vertices.map { $0 / 1000 } }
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
}
