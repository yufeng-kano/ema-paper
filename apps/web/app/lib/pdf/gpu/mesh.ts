/**
 * The mesh shader (docs/pdf-viewer.md § The WebGPU renderer, *Paints and layers*): pdf.js's triangles of a mesh or
 * function-based shading, drawn into the shading's layer.
 *
 * Ported from pdf.js 6.5.438 (build/pdf.mjs 7275-7321, `MESH_WGSL`), Apache-2.0, Copyright 2024 Mozilla Foundation,
 * THIRD_PARTY_NOTICES § 1.
 * Changed: the vertices arrive in layer px with the colour as unorm8x4, so the only uniform is group 0's frame size;
 * opaque output.
 */

/** Group 0 binding 1: the frame's size, as the strip shader's config. Vertex locations 0 (x, y) and 1 (rgba8). */
export const MESH_WGSL = /* wgsl */ `
struct Config {
    width: u32,
    height: u32,
    _pad0: u32,
    _pad1: u32,
}

@group(0) @binding(1) var<uniform> config: Config;

struct MeshVertex {
    @location(0) position: vec2<f32>,
    @location(1) color: vec4<f32>,
}

struct MeshOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec3<f32>,
}

@vertex
fn vs_mesh(in: MeshVertex) -> MeshOutput {
    var out: MeshOutput;
    let size = vec2<f32>(f32(config.width), f32(config.height));
    out.position = vec4<f32>(in.position.x * 2.0 / size.x - 1.0, 1.0 - in.position.y * 2.0 / size.y, 0.0, 1.0);
    out.color = in.color.rgb;
    return out;
}

@fragment
fn fs_mesh(in: MeshOutput) -> @location(0) vec4<f32> {
    return vec4<f32>(in.color, 1.0);
}
`
