/**
 * The WGSL of the WebGPU core (docs/pdf-viewer.md § Stage 4: the WebGPU core): the strip shader that draws a
 * draw list's instances (raster/protocol.ts `DrawList`), and the pass that builds an image's mip levels.
 *
 * Ported from Vello 0.4.0 (vello_gpu_shaders, git 570f0c4): shaders/render.wesl 53-486,
 * shaders/helpers/alpha.wesl 9-49, Apache-2.0 OR MIT, Copyright 2024 and 2026 the Vello Authors,
 * THIRD_PARTY_NOTICES § 8.
 * Changed: WGSL in a string; no rect strips or external textures; a mask paint; explicit LOD; data textures
 * always 4096 wide. The mip shader is not Vello's.
 */

/** Group 0: alphas and the target's size; group 1: the run's image and sampler; group 2: the paint texels. */
export const STRIP_WGSL = /* wgsl */ `
const PAINT_SOLID: u32 = 0u;
const PAINT_IMAGE: u32 = 6u;
const PAINT_MASK: u32 = 7u;
const PAINT_TEXEL_MASK: u32 = 0x00ffffffu;
const STRIP_HEIGHT: u32 = 4u;
// Both data textures are 4096 texels wide (raster/protocol.ts DATA_TEXTURE_WIDTH).
const DATA_WIDTH_BITS: u32 = 12u;

struct Config {
    width: u32,
    height: u32,
    _pad0: u32,
    _pad1: u32,
}

struct StripInstance {
    @location(0) xy: u32,
    @location(1) widths: u32,
    @location(2) col_idx: u32,
    @location(3) payload: u32,
    @location(4) paint: u32,
}

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) tex_coord: vec2<f32>,
    @location(1) sample_xy: vec2<f32>,
    @interpolate(flat) @location(2) paint: u32,
    @interpolate(flat) @location(3) dense_end: u32,
    @interpolate(flat) @location(4) payload: u32,
    @interpolate(flat) @location(5) lod: f32,
}

@group(0) @binding(0) var alphas_texture: texture_2d<u32>;
@group(0) @binding(1) var<uniform> config: Config;
@group(1) @binding(0) var image_texture: texture_2d<f32>;
@group(1) @binding(1) var image_sampler: sampler;
@group(2) @binding(0) var paints_texture: texture_2d<u32>;

fn load_paint_texel(index: u32) -> vec4<u32> {
    let mask = (1u << DATA_WIDTH_BITS) - 1u;
    return textureLoad(paints_texture, vec2<u32>(index & mask, index >> DATA_WIDTH_BITS), 0);
}

fn sample_strip_alpha(tex_coord: vec2<f32>) -> f32 {
    let x = u32(floor(tex_coord.x));
    let y = u32(floor(tex_coord.y));
    let texel = x >> 2u;
    let mask = (1u << DATA_WIDTH_BITS) - 1u;
    let rgba = textureLoad(alphas_texture, vec2<u32>(texel & mask, texel >> DATA_WIDTH_BITS), 0);
    var word = rgba.x;
    switch x & 3u {
        case 1u { word = rgba.y; }
        case 2u { word = rgba.z; }
        case 3u { word = rgba.w; }
        default {}
    }
    return f32((word >> (y * 8u)) & 0xffu) * (1.0 / 255.0);
}

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32, instance: StripInstance) -> VertexOutput {
    var out: VertexOutput;
    let corner = vec2<f32>(f32(vertex_index & 1u), f32(vertex_index >> 1u));
    let width = instance.widths & 0xffffu;
    let dense_width = instance.widths >> 16u;
    let size = vec2<f32>(f32(width), f32(STRIP_HEIGHT));
    let pixel = vec2<f32>(f32(instance.xy & 0xffffu), f32(instance.xy >> 16u)) + corner * size;
    let target_size = vec2<f32>(f32(config.width), f32(config.height));
    out.position = vec4<f32>(pixel.x * 2.0 / target_size.x - 1.0, 1.0 - pixel.y * 2.0 / target_size.y, 0.0, 1.0);
    out.tex_coord = vec2<f32>(f32(instance.col_idx), 0.0) + corner * size;
    // A fill gap has column 0 and dense width 0, so 0 here: full coverage.
    out.dense_end = instance.col_idx + dense_width;
    out.paint = instance.paint;
    out.payload = instance.payload;
    out.sample_xy = vec2<f32>(0.0);
    out.lod = 0.0;
    let paint_type = (instance.paint >> 26u) & 0x7u;
    if paint_type == PAINT_IMAGE || paint_type == PAINT_MASK {
        let index = instance.paint & PAINT_TEXEL_MASK;
        let t0 = load_paint_texel(index);
        let t1 = load_paint_texel(index + 1u);
        let m = mat2x2<f32>(
            vec2<f32>(bitcast<f32>(t0.x), bitcast<f32>(t0.y)),
            vec2<f32>(bitcast<f32>(t0.z), bitcast<f32>(t0.w)),
        );
        let strip = vec2<f32>(f32(instance.payload & 0xffffu), f32(instance.payload >> 16u)) + corner * size;
        out.sample_xy = m * strip + vec2<f32>(bitcast<f32>(t1.x), bitcast<f32>(t1.y));
        // The image's opacity (low byte), or the mask's premultiplied fill colour.
        out.payload = t1.z;
        out.lod = bitcast<f32>(t1.w);
    }
    return out;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    var alpha = 1.0;
    if in.dense_end != 0u {
        alpha = sample_strip_alpha(in.tex_coord);
    }
    var color = vec4<f32>(0.0);
    switch (in.paint >> 26u) & 0x7u {
        case PAINT_SOLID { color = unpack4x8unorm(in.payload); }
        case PAINT_IMAGE {
            let opacity = f32(in.payload & 0xffu) * (1.0 / 255.0);
            color = opacity * textureSampleLevel(image_texture, image_sampler, in.sample_xy, in.lod);
        }
        case PAINT_MASK {
            color = unpack4x8unorm(in.payload) * textureSampleLevel(image_texture, image_sampler, in.sample_xy, in.lod).a;
        }
        default {}
    }
    return alpha * color;
}
`

/** One level from the one above it: a full-target triangle, linear at each destination texel centre. */
export const MIP_WGSL = /* wgsl */ `
@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var linear_sampler: sampler;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
}

// One triangle over the whole target; uv (0, 0) is the top left texel corner.
@vertex
fn vs_main(@builtin(vertex_index) i: u32) -> VertexOutput {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
    var out: VertexOutput;
    out.position = vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
    out.uv = vec2<f32>(p.x, 1.0 - p.y);
    return out;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    return textureSampleLevel(source, linear_sampler, in.uv, 0.0);
}
`
