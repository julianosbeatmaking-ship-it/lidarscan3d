import SwiftUI
import SceneKit

/// Écran de traitement + export (STL / OBJ / 3MF / PLY, et USDZ d'origine si dispo).
struct ExportScreen: View {
    let rawMesh: Mesh
    var hasLabels: Bool
    var usdzURL: URL? = nil

    @State private var removeStructures = true
    @State private var keepLargest = true
    @State private var zUp = true
    @State private var smooth = false
    @State private var detail: Detail = .max
    @State private var cutSlider: Double = 0   // valeur pendant le glissement
    @State private var cutBottom: Double = 0   // valeur appliquée (mm)
    @State private var generation = 0

    enum Detail: String, CaseIterable, Identifiable {
        case max = "Max", fine = "0,5 mm", light = "1 mm", ultra = "3 mm"
        var id: String { rawValue }
        var tolerance: Float {
            switch self {
            case .max: return 0.0001
            case .fine: return 0.0005
            case .light: return 0.001
            case .ultra: return 0.003
            }
        }
    }
    @State private var format: ExportFormat = .stl
    @State private var fileName = "scan"

    @State private var processed: Mesh?
    @State private var scene = SCNScene()
    @State private var exportURL: URL?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
                    .frame(height: 280)
                    .listRowInsets(EdgeInsets())
                if let m = processed {
                    let b = m.bounds, s = (b.max - b.min) * 1000
                    LabeledContent("Triangles", value: "\(m.faces.count)")
                    LabeledContent("Taille (mm)", value: String(format: "%.0f × %.0f × %.0f", s.x, s.z, s.y))
                }
            }

            Section("Nettoyage") {
                if hasLabels {
                    Toggle("Retirer sol, murs, tables…", isOn: $removeStructures)
                }
                VStack(alignment: .leading) {
                    Text("Couper le bas : \(Int(cutSlider)) mm")
                    Slider(value: $cutSlider, in: 0...50, step: 1, onEditingChanged: { editing in
                        if !editing { cutBottom = cutSlider }
                    })
                }
                Toggle("Garder seulement l'objet principal", isOn: $keepLargest)
                Toggle("Lisser les surfaces (réduit le bruit)", isOn: $smooth)
                Toggle("Axe Z vers le haut (impression 3D)", isOn: $zUp)
            }

            Section {
                Picker("Précision", selection: $detail) {
                    ForEach(Detail.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Précision / poids du fichier")
            } footer: {
                Text("« Max » garde tous les détails. 0,5 / 1 / 3 mm fusionnent les points plus proches que cette distance : fichier beaucoup plus léger, détails plus fins perdus.")
            }

            Section("Export") {
                TextField("Nom du fichier", text: $fileName)
                Picker("Format", selection: $format) {
                    ForEach(ExportFormat.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                Button(busy ? "Création…" : "Créer le fichier \(format.rawValue)") { makeFile() }
                    .disabled(busy || processed == nil)

                if let url = exportURL {
                    ShareLink(item: url) {
                        Label("Enregistrer / partager \(url.lastPathComponent)", systemImage: "square.and.arrow.up")
                    }
                }
                if let usdzURL {
                    ShareLink(item: usdzURL) {
                        Label("Partager l'USDZ texturé d'origine", systemImage: "cube")
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }

            Section {
                Text(processed?.isEmpty == true
                     ? "Le maillage est vide : réessaie en tournant plus lentement et en gardant l'objet dans la boîte."
                     : "Les fichiers sont en millimètres. Pour une retouche plus poussée (simplification, mise à l'échelle), ouvre le fichier dans LidarScan3D Studio sur ton PC.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Traiter & exporter")
        .task(id: "\(removeStructures)\(keepLargest)\(smooth)\(detail.rawValue)\(cutBottom)") { await reprocess() }
        .onChange(of: format) { exportURL = nil }
        .onChange(of: zUp) { exportURL = nil }
    }

    private func reprocess() async {
        generation += 1
        let myGeneration = generation
        busy = true
        exportURL = nil
        let raw = rawMesh, rs = removeStructures && hasLabels, kl = keepLargest
        let sm = smooth, tol = detail.tolerance, cut = Float(cutBottom) / 1000
        let m = await Task.detached(priority: .userInitiated) { () -> Mesh in
            var m = raw.welded(tolerance: tol)
            if rs { m = m.removingLabels(StructureLabels.all) }
            if cut > 0 { m = m.cutBelow(y: m.bounds.min.y + cut) }
            if kl { m = m.largestComponent() }
            if sm { m = m.smoothed() }
            return m
        }.value
        guard myGeneration == generation else { return } // un réglage plus récent a déjà relancé le calcul
        processed = m
        scene = Self.makeScene(m)
        busy = false
    }

    private func makeFile() {
        guard let m = processed else { return }
        busy = true; error = nil
        let fmt = format, up = zUp
        let name = fileName.isEmpty ? "scan" : fileName
        Task.detached(priority: .userInitiated) {
            do {
                let url = try MeshExporter.export(m.forExport(zUp: up), format: fmt, name: name)
                await MainActor.run { exportURL = url; busy = false }
            } catch {
                await MainActor.run { self.error = error.localizedDescription; busy = false }
            }
        }
    }

    static func makeScene(_ m: Mesh) -> SCNScene {
        let scene = SCNScene()
        guard !m.isEmpty else { return scene }
        let normals = m.vertexNormals()
        let vs = SCNGeometrySource(vertices: m.vertices.map { SCNVector3($0.x, $0.y, $0.z) })
        let ns = SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) })
        let el = SCNGeometryElement(indices: m.faces.flatMap { [$0.x, $0.y, $0.z] }, primitiveType: .triangles)
        let geo = SCNGeometry(sources: [vs, ns], elements: [el])
        let mat = SCNMaterial()
        mat.diffuse.contents = UIColor.systemGray2
        mat.isDoubleSided = true
        geo.materials = [mat]
        let node = SCNNode(geometry: geo)
        let b = m.bounds
        let c = (b.min + b.max) / 2
        node.position = SCNVector3(-c.x, -c.y, -c.z)
        scene.rootNode.addChildNode(node)
        return scene
    }
}
