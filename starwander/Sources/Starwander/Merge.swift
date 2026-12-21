import SceneKit
import simd

/// Triangles of one material, in a design's local space.
struct MeshPart {
    let material: SCNMaterial
    var pos: [V3] = []
    var nor: [V3] = []
    var idx: [UInt32] = []
}

private func readVec3(_ src: SCNGeometrySource) -> [V3] {
    var out = [V3](repeating: .zero, count: src.vectorCount)
    src.data.withUnsafeBytes { raw in
        for i in 0..<src.vectorCount {
            let o = src.dataOffset + i * src.dataStride
            if src.bytesPerComponent == 4 {
                out[i] = V3(raw.load(fromByteOffset: o, as: Float.self),
                            raw.load(fromByteOffset: o + 4, as: Float.self),
                            raw.load(fromByteOffset: o + 8, as: Float.self))
            } else {
                out[i] = V3(Float(raw.load(fromByteOffset: o, as: Double.self)),
                            Float(raw.load(fromByteOffset: o + 8, as: Double.self)),
                            Float(raw.load(fromByteOffset: o + 16, as: Double.self)))
            }
        }
    }
    return out
}

private func readIndices(_ el: SCNGeometryElement) -> [UInt32] {
    var raw: [UInt32] = []
    let n: Int
    switch el.primitiveType {
    case .triangles: n = el.primitiveCount * 3
    case .triangleStrip: n = el.primitiveCount + 2
    default: return []
    }
    el.data.withUnsafeBytes { b in
        for i in 0..<n {
            switch el.bytesPerIndex {
            case 1: raw.append(UInt32(b.load(fromByteOffset: i, as: UInt8.self)))
            case 2: raw.append(UInt32(b.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)))
            default: raw.append(b.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
            }
        }
    }
    if el.primitiveType == .triangles { return raw }
    var tri: [UInt32] = []
    for i in 0..<(raw.count - 2) {
        let a = raw[i], b = raw[i + 1], c = raw[i + 2]
        if a == b || b == c || a == c { continue }
        if i % 2 == 0 { tri += [a, b, c] } else { tri += [b, a, c] }
    }
    return tri
}

/// Pulls all triangles out of a node tree, grouped by material.
func extractParts(_ root: SCNNode) -> [MeshPart] {
    var parts: [ObjectIdentifier: MeshPart] = [:]
    var order: [ObjectIdentifier] = []
    func walk(_ n: SCNNode, _ parent: simd_float4x4) {
        let m = parent * n.simdTransform
        if let g = n.geometry, let vs = g.sources(for: .vertex).first, let ns = g.sources(for: .normal).first {
            let p = readVec3(vs), nr = readVec3(ns)
            // SceneKit keeps primitive shapes as unit meshes: stretch them to their real size
            var dmin = V3(repeating: .greatestFiniteMagnitude), dmax = V3(repeating: -.greatestFiniteMagnitude)
            for v in p { dmin = simd_min(dmin, v); dmax = simd_max(dmax, v) }
            let bb = g.boundingBox
            let bmin = V3(Float(bb.min.x), Float(bb.min.y), Float(bb.min.z)), bmax = V3(Float(bb.max.x), Float(bb.max.y), Float(bb.max.z))
            var sc = V3(1, 1, 1)
            for k in 0..<3 where dmax[k] - dmin[k] > 1e-5 { sc[k] = (bmax[k] - bmin[k]) / (dmax[k] - dmin[k]) }
            let off = (bmin + bmax) * 0.5 - (dmin + dmax) * 0.5 * sc
            var S = matrix_identity_float4x4
            S.columns.0.x = sc.x; S.columns.1.y = sc.y; S.columns.2.z = sc.z
            S.columns.3 = SIMD4<Float>(off, 1)
            let m = m * S
            let nm = simd_transpose(simd_inverse(simd_float3x3(m.columns.0.xyz, m.columns.1.xyz, m.columns.2.xyz)))
            for (ei, el) in g.elements.enumerated() {
                guard !g.materials.isEmpty else { continue }
                let mat = g.materials[ei % g.materials.count]
                let key = ObjectIdentifier(mat)
                if parts[key] == nil { parts[key] = MeshPart(material: mat); order.append(key) }
                let ids = readIndices(el)
                var part = parts[key]!
                var remap: [UInt32: UInt32] = [:]
                for i in ids {
                    if let r = remap[i] { part.idx.append(r); continue }
                    let r = UInt32(part.pos.count)
                    remap[i] = r
                    let v = m * SIMD4<Float>(p[Int(i)], 1)
                    part.pos.append(V3(v.x, v.y, v.z))
                    part.nor.append(simd_normalize(nm * nr[Int(i)]))
                    part.idx.append(r)
                }
                parts[key] = part
            }
        }
        for c in n.childNodes { walk(c, m) }
    }
    walk(root, matrix_identity_float4x4)
    return order.map { parts[$0]! }
}

/// Collects many transformed copies of designs into one geometry.
final class MeshBatch {
    private var parts: [ObjectIdentifier: MeshPart] = [:]
    private var order: [ObjectIdentifier] = []

    func add(_ src: [MeshPart], transform m: simd_float4x4) {
        let nm = simd_float3x3(m.columns.0.xyz, m.columns.1.xyz, m.columns.2.xyz)
        for s in src {
            let key = ObjectIdentifier(s.material)
            if parts[key] == nil { parts[key] = MeshPart(material: s.material); order.append(key) }
            var d = parts[key]!
            let base = UInt32(d.pos.count)
            for v in s.pos { let w = m * SIMD4<Float>(v, 1); d.pos.append(V3(w.x, w.y, w.z)) }
            for n in s.nor { d.nor.append(simd_normalize(nm * n)) }
            for i in s.idx { d.idx.append(base + i) }
            parts[key] = d
        }
    }

    var isEmpty: Bool { order.isEmpty }

    func geometry() -> SCNGeometry? {
        if order.isEmpty { return nil }
        var pos: [Float] = [], nor: [Float] = []
        var elements: [SCNGeometryElement] = []
        var mats: [SCNMaterial] = []
        for k in order {
            let p = parts[k]!
            let base = UInt32(pos.count / 3)
            for v in p.pos { pos += [v.x, v.y, v.z] }
            for n in p.nor { nor += [n.x, n.y, n.z] }
            let idx = p.idx.map { $0 + base }
            elements.append(idx.withUnsafeBufferPointer { SCNGeometryElement(data: Data(buffer: $0), primitiveType: .triangles, primitiveCount: idx.count / 3, bytesPerIndex: 4) })
            mats.append(p.material)
        }
        let count = pos.count / 3
        let vs = pos.withUnsafeBufferPointer { SCNGeometrySource(data: Data(buffer: $0), semantic: .vertex, vectorCount: count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12) }
        let ns = nor.withUnsafeBufferPointer { SCNGeometrySource(data: Data(buffer: $0), semantic: .normal, vectorCount: count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12) }
        let g = SCNGeometry(sources: [vs, ns], elements: elements)
        g.materials = mats
        return g
    }
}
