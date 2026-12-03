import Foundation
import simd
import Compression

enum ExportFormat: String, CaseIterable, Identifiable {
    case stl = "STL", obj = "OBJ", threeMF = "3MF", ply = "PLY"
    var id: String { rawValue }
    var fileExtension: String { rawValue.lowercased() }
}

enum MeshExporter {

    /// Écrit le maillage (déjà en mm) dans un fichier temporaire et renvoie son URL.
    static func export(_ mesh: Mesh, format: ExportFormat, name: String) throws -> URL {
        let data: Data
        switch format {
        case .stl: data = stl(mesh)
        case .obj: data = obj(mesh)
        case .ply: data = ply(mesh)
        case .threeMF: data = threeMF(mesh)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name).\(format.fileExtension)")
        try? FileManager.default.removeItem(at: url)
        try data.write(to: url)
        return url
    }

    // MARK: STL binaire
    static func stl(_ m: Mesh) -> Data {
        var d = Data(count: 80) // en-tête
        d.reserveCapacity(84 + m.faces.count * 50)
        d.le(UInt32(m.faces.count))
        for f in m.faces {
            let a = m.vertices[Int(f.x)], b = m.vertices[Int(f.y)], c = m.vertices[Int(f.z)]
            var n = simd_cross(b - a, c - a)
            if simd_length(n) > 0 { n = simd_normalize(n) }
            for v in [n, a, b, c] { d.le(v.x); d.le(v.y); d.le(v.z) }
            d.le(UInt16(0))
        }
        return d
    }

    // MARK: OBJ
    static func obj(_ m: Mesh) -> Data {
        var s = "# LidarScan3D - unités : millimètres\n"
        s.reserveCapacity(m.vertices.count * 30 + m.faces.count * 25)
        for v in m.vertices { s += "v \(fmt(v.x)) \(fmt(v.y)) \(fmt(v.z))\n" }
        for f in m.faces { s += "f \(f.x + 1) \(f.y + 1) \(f.z + 1)\n" }
        return Data(s.utf8)
    }

    // MARK: PLY binaire
    static func ply(_ m: Mesh) -> Data {
        let header = """
        ply
        format binary_little_endian 1.0
        comment LidarScan3D (mm)
        element vertex \(m.vertices.count)
        property float x
        property float y
        property float z
        element face \(m.faces.count)
        property list uchar int vertex_indices
        end_header

        """
        var d = Data(header.utf8)
        for v in m.vertices { d.le(v.x); d.le(v.y); d.le(v.z) }
        for f in m.faces { d.append(3); d.le(f.x); d.le(f.y); d.le(f.z) }
        return d
    }

    // MARK: 3MF (archive zip contenant du XML)
    static func threeMF(_ m: Mesh) -> Data {
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>
        </Types>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
        </Relationships>
        """
        var model = """
        <?xml version="1.0" encoding="UTF-8"?>
        <model unit="millimeter" xml:lang="fr-FR" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
        <resources><object id="1" type="model"><mesh><vertices>

        """
        model.reserveCapacity(m.vertices.count * 50 + m.faces.count * 40)
        for v in m.vertices { model += "<vertex x=\"\(fmt(v.x))\" y=\"\(fmt(v.y))\" z=\"\(fmt(v.z))\"/>\n" }
        model += "</vertices><triangles>\n"
        for f in m.faces { model += "<triangle v1=\"\(f.x)\" v2=\"\(f.y)\" v3=\"\(f.z)\"/>\n" }
        model += "</triangles></mesh></object></resources>\n<build><item objectid=\"1\"/></build>\n</model>\n"

        var zip = ZipWriter()
        zip.add(name: "[Content_Types].xml", data: Data(contentTypes.utf8))
        zip.add(name: "_rels/.rels", data: Data(rels.utf8))
        zip.add(name: "3D/3dmodel.model", data: Data(model.utf8))
        return zip.finish()
    }

    private static func fmt(_ x: Float) -> String { String(format: "%.3f", x) }
}

// MARK: - Petits utilitaires binaires

extension Data {
    mutating func le<T: FixedWidthInteger>(_ v: T) {
        var x = v.littleEndian
        Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) }
    }
    mutating func le(_ f: Float) { le(f.bitPattern) }
}

/// Écrivain ZIP minimal (sans compression), suffisant pour le format 3MF.
struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count: UInt16 = 0

    mutating func add(name: String, data: Data) {
        let nameData = Data(name.utf8)
        let crc = CRC32.checksum(data)
        let offset = UInt32(body.count)
        // Compression « deflate » (3MF jusqu'à 5× plus léger) si elle fait gagner de la place
        let packed = Self.deflate(data)
        let stored = packed ?? data
        let method: UInt16 = packed == nil ? 0 : 8
        // En-tête local
        body.le(UInt32(0x04034b50)); body.le(UInt16(20)); body.le(UInt16(0)); body.le(method)
        body.le(UInt16(0)); body.le(UInt16(33)) // heure / date (1980-01-01)
        body.le(crc); body.le(UInt32(stored.count)); body.le(UInt32(data.count))
        body.le(UInt16(nameData.count)); body.le(UInt16(0))
        body.append(nameData); body.append(stored)
        // Répertoire central
        central.le(UInt32(0x02014b50)); central.le(UInt16(20)); central.le(UInt16(20))
        central.le(UInt16(0)); central.le(method); central.le(UInt16(0)); central.le(UInt16(33))
        central.le(crc); central.le(UInt32(stored.count)); central.le(UInt32(data.count))
        central.le(UInt16(nameData.count)); central.le(UInt16(0)); central.le(UInt16(0))
        central.le(UInt16(0)); central.le(UInt16(0)); central.le(UInt32(0)); central.le(offset)
        central.append(nameData)
        count += 1
    }

    /// Deflate brut (format attendu dans un zip) via le framework Compression d'Apple.
    static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count
        var dst = Data(count: capacity)
        let n = dst.withUnsafeMutableBytes { d -> Int in
            data.withUnsafeBytes { s -> Int in
                guard let dp = d.bindMemory(to: UInt8.self).baseAddress,
                      let sp = s.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dp, capacity, sp, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0, n < data.count else { return nil }
        return dst.prefix(n)
    }

    func finish() -> Data {
        var out = body
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.le(UInt32(0x06054b50)); out.le(UInt16(0)); out.le(UInt16(0))
        out.le(count); out.le(count)
        out.le(UInt32(central.count)); out.le(cdOffset); out.le(UInt16(0))
        return out
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }
    static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
}
