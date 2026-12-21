import SceneKit
import simd

/// Distance fog that fades into the sky colour. fogParams = (start, end, strength, 0).
let FOG_MOD = """
#pragma arguments
float4 fogColor;
float4 fogParams;
#pragma body
float fd = length(_surface.position);
float ff = clamp((fd - fogParams.x) / max(fogParams.y - fogParams.x, 1.0), 0.0, 1.0);
ff = ff * ff * (3.0 - 2.0 * ff) * fogParams.z;
_output.color.rgb = mix(_output.color.rgb, fogColor.rgb * _output.color.a, ff);
"""

/// Smooth terrain: hidden inside the box where real blocks are drawn, then fog.
let TERRAIN_MOD = """
#pragma arguments
float4 fogColor;
float4 fogParams;
float4 cutMin;
float4 cutMax;
#pragma body
float3 wpos = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
if (all(wpos >= cutMin.xyz) && all(wpos <= cutMax.xyz)) { discard_fragment(); }
float fd = length(_surface.position);
float ff = clamp((fd - fogParams.x) / max(fogParams.y - fogParams.x, 1.0), 0.0, 1.0);
ff = ff * ff * (3.0 - 2.0 * ff) * fogParams.z;
_output.color.rgb = mix(_output.color.rgb, fogColor.rgb * _output.color.a, ff);
"""

/// Water: sky reflection at grazing angles, then fog.
let WATER_MOD = """
#pragma arguments
float4 fogColor;
float4 fogParams;
float4 skyTint;
#pragma body
float fr = pow(1.0 - clamp(dot(_surface.normal, _surface.view), 0.0, 1.0), 4.0);
_output.color.rgb = mix(_output.color.rgb, skyTint.rgb * _output.color.a, clamp(fr * skyTint.a, 0.0, 1.0));
float fd = length(_surface.position);
float ff = clamp((fd - fogParams.x) / max(fogParams.y - fogParams.x, 1.0), 0.0, 1.0);
ff = ff * ff * (3.0 - 2.0 * ff) * fogParams.z;
_output.color.rgb = mix(_output.color.rgb, fogColor.rgb * _output.color.a, ff);
"""

/// The sky dome around the camera: blue sky, sunset glow, sun halo. Fades out in space and at night.
let SKY_MOD = """
#pragma arguments
float4 sunDir;
float4 upDir;
float4 skyCol;
float4 horizonCol;
float4 params;
texturecube<float> starsTex;
#pragma body
constexpr sampler cubeS(filter::linear, mip_filter::none);
float3 d = normalize((scn_frame.inverseViewTransform * float4(normalize(_surface.position), 0.0)).xyz);
float3 up = upDir.xyz;
float3 s = sunDir.xyz;
float h = dot(d, up);
float su = dot(s, up);
float day = smoothstep(-0.22, 0.2, su);
float3 col = mix(horizonCol.rgb, skyCol.rgb, smoothstep(-0.02, 0.45, h));
float sd = max(dot(d, s), 0.0);
float sunset = clamp(1.0 - abs(su) * 3.0, 0.0, 1.0);
col = mix(col, float3(1.0, 0.48, 0.22), sunset * pow(1.0 - clamp(abs(h), 0.0, 1.0), 5.0) * (0.35 + 0.65 * pow(sd, 3.0)));
col += float3(1.0, 0.85, 0.6) * (pow(sd, 10.0) * 0.45 + pow(sd, 90.0) * 1.2) * day;
col *= mix(0.18, 1.0, day);
float a = clamp(params.x * mix(0.25, 1.0, day), 0.0, 1.0);
float3 stars = starsTex.sample(cubeS, d).rgb;
_output.color = float4(mix(stars, col, a), 1.0);
"""

/// Thin glowing atmosphere rim seen from space (additive).
let ATMO_MOD = """
#pragma arguments
float4 atmoCol;
float4 sunW;
#pragma body
float3 n = _surface.normal;
float rim = 1.0 - clamp(dot(n, _surface.view), 0.0, 1.0);
float3 nw = normalize((scn_frame.inverseViewTransform * float4(n, 0.0)).xyz);
float lit = clamp(dot(nw, sunW.xyz) * 0.9 + 0.35, 0.0, 1.0);
float a = (pow(rim, 2.6) * 1.3 + pow(rim, 8.0) * 0.6) * lit * atmoCol.a;
_output.color = float4(atmoCol.rgb * a, 1.0);
"""

func setV4(_ m: SCNMaterial, _ key: String, _ v: V4) {
    m.setValue(NSValue(scnVector4: SCNVector4(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z), CGFloat(v.w))), forKey: key)
}

/// A physically based material that takes part in planet fog.
func pbr(_ c: V3, rough: Float = 0.7, metal: Float = 0, emit: V3? = nil, emitI: Float = 1) -> SCNMaterial {
    let m = SCNMaterial()
    m.lightingModel = .physicallyBased
    m.diffuse.contents = NSColor(srgbRed: CGFloat(clamp01(c.x)), green: CGFloat(clamp01(c.y)), blue: CGFloat(clamp01(c.z)), alpha: 1)
    m.roughness.contents = NSNumber(value: rough)
    m.metalness.contents = NSNumber(value: metal)
    if let e = emit {
        m.emission.contents = NSColor(srgbRed: CGFloat(clamp01(e.x)), green: CGFloat(clamp01(e.y)), blue: CGFloat(clamp01(e.z)), alpha: 1)
        m.emission.intensity = CGFloat(emitI)
    }
    m.shaderModifiers = [.fragment: FOG_MOD]
    setV4(m, "fogColor", V4(0, 0, 0, 1))
    setV4(m, "fogParams", V4(100, 200, 0, 0))
    return m
}

func nsColor(_ c: V3, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(clamp01(c.x)), green: CGFloat(clamp01(c.y)), blue: CGFloat(clamp01(c.z)), alpha: a)
}

func setCategory(_ n: SCNNode, _ mask: Int) {
    n.categoryBitMask = mask
    for c in n.childNodes { setCategory(c, mask) }
}

func allMaterials(_ n: SCNNode, into out: inout [SCNMaterial]) {
    if let g = n.geometry { out += g.materials }
    for c in n.childNodes { allMaterials(c, into: &out) }
}

func lookQuat(forward f: V3, up u: V3) -> simd_quatf {
    let back = -simd_normalize(f)
    var r = simd_cross(u, back)
    if simd_length(r) < 1e-4 { r = simd_cross(V3(0, 0, 1), back) }
    r = simd_normalize(r)
    let up2 = simd_cross(back, r)
    return simd_quatf(simd_float3x3(columns: (r, up2, back)))
}

func upQuat(_ d: V3) -> simd_quatf {
    if simd_dot(d, V3(0, 1, 0)) < -0.9999 { return simd_quatf(angle: .pi, axis: V3(1, 0, 0)) }
    return simd_quatf(from: V3(0, 1, 0), to: d)
}
