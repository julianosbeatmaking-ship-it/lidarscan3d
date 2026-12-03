import Foundation
import ModelIO
import simd

/// Lit un fichier 3D (USDZ, OBJ, STL, PLY…) via ModelIO et le convertit en `Mesh`.
enum MeshLoader {
    enum LoadError: LocalizedError {
        case empty
        var errorDescription: String? { "Aucun maillage trouvé dans le fichier." }
    }

    static func load(url: URL) throws -> Mesh {
        let asset = MDLAsset(url: url)
        var mesh = Mesh()

        for case let m as MDLMesh in asset.childObjects(of: MDLMesh.self) {
            guard let pos = m.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3)
            else { continue }
            let world = MDLTransform.globalTransform(with: m, atTime: 0)
            let base = UInt32(mesh.vertices.count)

            for i in 0..<m.vertexCount {
                let p = pos.dataStart.advanced(by: i * pos.stride).assumingMemoryBound(to: Float.self)
                let w = world * SIMD4<Float>(p[0], p[1], p[2], 1)
                mesh.vertices.append(SIMD3(w.x, w.y, w.z))
            }

            for case let sub as MDLSubmesh in (m.submeshes as? [MDLSubmesh]) ?? [] {
                guard sub.geometryType == .triangles else { continue }
                let ib = sub.indexBuffer(asIndexType: .uInt32)
                let map = ib.map()
                let idx = map.bytes.assumingMemoryBound(to: UInt32.self)
                var t = 0
                while t + 2 < sub.indexCount {
                    mesh.faces.append(SIMD3(base + idx[t], base + idx[t + 1], base + idx[t + 2]))
                    t += 3
                }
            }
        }
        if mesh.isEmpty { throw LoadError.empty }
        return mesh
    }
}
