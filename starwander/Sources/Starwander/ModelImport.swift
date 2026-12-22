// ModelImport.swift — use your own Blender models as buildings
//
// HOW TO ADD YOUR OWN MODELS (for players)
// ----------------------------------------
// 1. Make a building in Blender.
// 2. Export it with File > Export as one of:
//      - Universal Scene Description (.usdz or .usdc, also .usd / .usda)   <- best, keeps materials and textures
//      - Wavefront OBJ (.obj, with its .mtl file and textures next to it)
//    SceneKit files (.scn) work too.
// 3. Units: metres (Blender's default; 1 Blender unit = 1 m). A 3-storey house is about 10 m tall.
// 4. Up axis: +Y up. Blender is Z-up, but its USD and OBJ exporters convert to Y-up by default — leave that on.
// 5. The origin can be anywhere: the game stands the model on the ground and centres it for you.
// 6. Put the file in:   ~/Library/Application Support/Starwander/sections/
//    (In Finder: Go > Go to Folder..., paste that path. The game creates the folder on first start.)
// 7. Restart the game (or reload the library) and your model can appear in the city.
//
// If a model is huge (over 2000 m) or tiny (under 0.5 m) it was probably exported in the wrong units;
// the game then scales it to a 40 m tall building instead of using it as is.
// Files the game cannot read are skipped; ModelLibrary.shared.errors says why.

import Foundation
import SceneKit
import ModelIO
import SceneKit.ModelIO

/// One building design loaded from the player's sections folder.
struct ImportedModel {
    let name: String           // file name without extension
    let node: SCNNode          // stands on y = 0, centred in x/z, already scaled to metres
    let size: V3               // bounding box size in metres after scaling
    let footprint: SIMD2<Float> // half sizes in x and z
    let height: Float          // same as size.y
}

final class ModelLibrary {
    static let shared = ModelLibrary()

    /// File extensions the library tries to load.
    static let extensions: Set<String> = ["usdz", "usd", "usda", "usdc", "obj", "scn"]

    private(set) var models: [ImportedModel] = []
    /// One short message per file that was skipped.
    private(set) var errors: [String] = []

    /// The folder players drop their models into (created if missing).
    var folder: URL {
        let f = SaveDir.root.appendingPathComponent("sections")
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    private init() { reload() }

    /// Loads (again) every supported file in the folder, sorted by file name.
    func reload() {
        models = []
        errors = []
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles])) ?? []
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where ModelLibrary.extensions.contains(url.pathExtension.lowercased()) {
            do {
                models.append(try load(url))
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    /// A copy of model `i`, scaled down uniformly (never up) so its footprint fits in `half`
    /// (half sizes x, z) and it is at most `maxHeight` tall. It stands on y = 0, centred on the origin.
    /// Note: clone() shares geometry and materials with the library copy, so changing a material
    /// (for example its "cutY") changes it for every instance of that model.
    func instance(_ i: Int, fitting half: SIMD2<Float>, maxHeight: Float) -> SCNNode? {
        guard models.indices.contains(i) else { return nil }
        let m = models[i]
        var k: Float = 1
        if m.footprint.x > 0 { k = min(k, half.x / m.footprint.x) }
        if m.footprint.y > 0 { k = min(k, half.y / m.footprint.y) }
        if m.height > 0 { k = min(k, maxHeight / m.height) }
        k = max(k, 0.0001)
        let wrap = SCNNode()
        wrap.name = "import:\(m.name)"
        wrap.addChildNode(m.node.clone())
        wrap.scale = SCNVector3(CGFloat(k), CGFloat(k), CGFloat(k))
        return wrap
    }

    // MARK: - loading

    private struct LoadError: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private func load(_ url: URL) throws -> ImportedModel {
        let name = url.deletingPathExtension().lastPathComponent

        // 1. read the file: SceneKit first, Model I/O as a fallback
        let opts: [SCNSceneSource.LoadingOption: Any] = [.convertToYUp: true, .flattenScene: false]
        var scene: SCNScene? = try? SCNScene(url: url, options: opts)
        if scene == nil, MDLAsset.canImportFileExtension(url.pathExtension.lowercased()) {
            let asset = MDLAsset(url: url)
            asset.loadTextures()
            if asset.count > 0 { scene = SCNScene(mdlAsset: asset) }
        }
        guard let sc = scene else { throw LoadError("could not be read") }

        // 2. move all top-level children into one content node; drop cameras and lights,
        //    which Blender often exports along with the model and which would light up the whole city
        let content = SCNNode()
        for c in sc.rootNode.childNodes {
            c.removeFromParentNode()
            content.addChildNode(c)
        }
        content.enumerateHierarchy { n, _ in
            n.camera = nil
            n.light = nil
        }

        // 3. bounding box of all geometry, in content's coordinates
        guard let (lo, hi) = bounds(of: content) else { throw LoadError("has no geometry") }
        let raw = hi - lo
        let largest = max(raw.x, raw.y, raw.z)
        guard largest > 0, largest.isFinite else { throw LoadError("has an empty bounding box") }

        // 4. units: Blender exports metres by default, so normally we keep the size as is.
        //    A model over 2000 m or under 0.5 m in its largest dimension was almost certainly exported
        //    in other units (centimetres, millimetres, a scene scale...), so we scale it to a 40 m tall
        //    building instead (or 40 m largest side if it is completely flat).
        var s: Float = 1
        if largest > 2000 || largest < 0.5 {
            s = raw.y > 0.0001 ? 40 / raw.y : 40 / largest
        }

        // 5. stand it on y = 0 and centre it in x and z: content is offset, root carries the scale
        content.position = SCNVector3(CGFloat(-(lo.x + hi.x) / 2), CGFloat(-lo.y), CGFloat(-(lo.z + hi.z) / 2))
        let root = SCNNode()
        root.name = name
        root.addChildNode(content)
        root.scale = SCNVector3(CGFloat(s), CGFloat(s), CGFloat(s))

        // 6. materials: keep the model's own colours and textures, but render them like the
        //    game's own buildings (physically based, fog, construction cut) and cast shadows
        var seen = Set<ObjectIdentifier>()
        root.enumerateHierarchy { n, _ in
            n.castsShadow = true
            guard let g = n.geometry else { return }
            for m in g.materials where seen.insert(ObjectIdentifier(m)).inserted {
                prepare(m)
            }
        }

        let size = raw * s
        return ImportedModel(name: name, node: root, size: size,
                             footprint: SIMD2<Float>(size.x / 2, size.z / 2), height: size.y)
    }

    /// Makes an imported material behave like the game's FuturaMats.
    private func prepare(_ m: SCNMaterial) {
        if m.lightingModel != .physicallyBased { m.lightingModel = .physicallyBased }
        var mods = m.shaderModifiers ?? [:]
        mods[.fragment] = FUT_MOD
        m.shaderModifiers = mods
        // defaults: no fog until the game sets it, no construction cut (1e6 = no cut)
        setV4(m, "fogColor", V4(0, 0, 0, 1))
        setV4(m, "fogParams", V4(100, 200, 0, 0))
        m.setValue(NSNumber(value: 1e6), forKey: "cutY")
    }

    /// Min/max corners of every geometry below `top`, expressed in `top`'s coordinates.
    private func bounds(of top: SCNNode) -> (V3, V3)? {
        var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
        var any = false
        top.enumerateHierarchy { n, _ in
            guard let g = n.geometry else { return }
            let (a, b) = g.boundingBox
            for i in 0..<8 {
                let corner = SCNVector3(i & 1 == 0 ? a.x : b.x, i & 2 == 0 ? a.y : b.y, i & 4 == 0 ? a.z : b.z)
                let p = n.convertPosition(corner, to: top)
                let v = V3(Float(p.x), Float(p.y), Float(p.z))
                lo = simd_min(lo, v); hi = simd_max(hi, v)
                any = true
            }
        }
        return any ? (lo, hi) : nil
    }
}
