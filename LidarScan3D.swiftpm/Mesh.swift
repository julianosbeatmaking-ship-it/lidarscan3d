import Foundation
import simd

/// Maillage triangulaire simple, en mètres, axe Y vers le haut (convention ARKit).
struct Mesh {
    var vertices: [SIMD3<Float>] = []
    var faces: [SIMD3<UInt32>] = []
    /// Classification ARKit par face (sol, mur, table…), si disponible.
    var faceLabels: [UInt8]? = nil

    var isEmpty: Bool { faces.isEmpty }

    var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
        guard var lo = vertices.first else { return (.zero, .zero) }
        var hi = lo
        for v in vertices { lo = simd_min(lo, v); hi = simd_max(hi, v) }
        return (lo, hi)
    }

    /// Supprime les sommets inutilisés et renumérote.
    func compacted(keepingFaces keep: [Int]) -> Mesh {
        var remap = [Int32](repeating: -1, count: vertices.count)
        var out = Mesh()
        out.faces.reserveCapacity(keep.count)
        var labels: [UInt8] = []
        for fi in keep {
            let f = faces[fi]
            var nf = SIMD3<UInt32>()
            for k in 0..<3 {
                let old = Int(f[k])
                if remap[old] < 0 {
                    remap[old] = Int32(out.vertices.count)
                    out.vertices.append(vertices[old])
                }
                nf[k] = UInt32(remap[old])
            }
            out.faces.append(nf)
            if let fl = faceLabels { labels.append(fl[fi]) }
        }
        if faceLabels != nil { out.faceLabels = labels }
        return out
    }

    /// Fusionne les sommets proches (les morceaux de maillage ARKit se chevauchent).
    func welded(tolerance: Float = 0.001) -> Mesh {
        struct Key: Hashable { let x, y, z: Int32 }
        var map: [Key: UInt32] = [:]
        var newIndex = [UInt32](repeating: 0, count: vertices.count)
        var out = Mesh()
        for (i, v) in vertices.enumerated() {
            let q = v / tolerance
            let k = Key(x: Int32(q.x.rounded()), y: Int32(q.y.rounded()), z: Int32(q.z.rounded()))
            if let e = map[k] {
                newIndex[i] = e
            } else {
                let n = UInt32(out.vertices.count)
                map[k] = n
                out.vertices.append(v)
                newIndex[i] = n
            }
        }
        var labels: [UInt8] = []
        for (fi, f) in faces.enumerated() {
            let a = newIndex[Int(f.x)], b = newIndex[Int(f.y)], c = newIndex[Int(f.z)]
            if a == b || b == c || a == c { continue } // triangle dégénéré
            out.faces.append(SIMD3(a, b, c))
            if let fl = faceLabels { labels.append(fl[fi]) }
        }
        if faceLabels != nil { out.faceLabels = labels }
        return out
    }

    /// Retire les faces classées comme structure (sol, murs, plafond, tables…).
    func removingLabels(_ remove: Set<UInt8>) -> Mesh {
        guard let fl = faceLabels else { return self }
        let keep = faces.indices.filter { !remove.contains(fl[$0]) }
        return compacted(keepingFaces: keep)
    }

    /// Garde uniquement le plus gros morceau connecté (supprime les fragments flottants).
    func largestComponent() -> Mesh {
        guard !faces.isEmpty else { return self }
        var parent = Array(0..<vertices.count)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }
        for f in faces {
            union(Int(f.x), Int(f.y)); union(Int(f.x), Int(f.z))
        }
        var count: [Int: Int] = [:]
        for f in faces { count[find(Int(f.x)), default: 0] += 1 }
        guard let best = count.max(by: { $0.value < $1.value })?.key else { return self }
        let keep = faces.indices.filter { find(Int(faces[$0].x)) == best }
        return compacted(keepingFaces: keep)
    }

    /// Convertit pour l'impression 3D : millimètres, axe Z vers le haut,
    /// objet centré et posé sur le plateau (z = 0).
    func forExport(zUp: Bool, scale: Float = 1000) -> Mesh {
        var out = self
        out.vertices = vertices.map { v in
            let s = v * scale
            return zUp ? SIMD3(s.x, -s.z, s.y) : s
        }
        let b = out.bounds
        let center = (b.min + b.max) / 2
        let offset: SIMD3<Float> = zUp
            ? SIMD3(-center.x, -center.y, -b.min.z)
            : SIMD3(-center.x, -b.min.y, -center.z)
        out.vertices = out.vertices.map { $0 + offset }
        return out
    }

    /// Normales par sommet (pour l'aperçu).
    func vertexNormals() -> [SIMD3<Float>] {
        var n = [SIMD3<Float>](repeating: .zero, count: vertices.count)
        for f in faces {
            let a = vertices[Int(f.x)], b = vertices[Int(f.y)], c = vertices[Int(f.z)]
            let fn = simd_cross(b - a, c - a)
            n[Int(f.x)] += fn; n[Int(f.y)] += fn; n[Int(f.z)] += fn
        }
        return n.map { simd_length($0) > 0 ? simd_normalize($0) : SIMD3(0, 1, 0) }
    }
}
