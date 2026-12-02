/**
 * The WGSL of the WebGPU core (docs/pdf-viewer.md § Stage 4: the WebGPU core, § The WebGPU renderer, *Paints and
 * layers*): the strip shader that draws a draw list's instances (raster/protocol.ts `DrawList`), with its gradients,
 * soft masks, transfer tables, blend modes and knockout, and the pass that builds an image's mip levels.
 *
 * Ported from Vello 0.4.0 (vello_gpu_shaders, git 570f0c4): shaders/render.wesl 53-486,
 * shaders/helpers/alpha.wesl 9-49, shaders/helpers/gradient.wesl 56, 149-152, 274-303,
 * shaders/helpers/blend.wesl 23-38, 43-70, 137-272 and shaders/blend.wesl 117-130, Apache-2.0 OR MIT,
 * Copyright 2024 and 2026 the Vello Authors, THIRD_PARTY_NOTICES § 8.
 * Changed: WGSL in a string; no rect strips or external textures; a mask paint; explicit LOD; data textures
 * always 4096 wide; gradients evaluated from pdf.js's own stops, with no lookup table; soft masks, transfer tables,
 * gray and the knockout shape read from a comp pair in the paints texture; a blend reads a backdrop copy, not a
 * parent layer of an atlas. The mip shader is not Vello's.
 */

/**
 * Group 0: alphas and the frame's size; group 1: the Draw's image or layer and its sampler; group 2: the paint
 * texels; group 3: the Draw's soft mask layer and its backdrop.
 */
export const STRIP_WGSL = /* wgsl */ `
const PAINT_SOLID: u32 = 0u;
const PAINT_LINEAR: u32 = 2u;
const PAINT_RADIAL: u32 = 3u;
const PAINT_IMAGE: u32 = 6u;
const PAINT_MASK: u32 = 7u;
const PAINT_TEXEL_MASK: u32 = 0x00ffffffu;
const STRIP_HEIGHT: u32 = 4u;
// Both data textures are 4096 texels wide (raster/protocol.ts DATA_TEXTURE_WIDTH).
const DATA_WIDTH_BITS: u32 = 12u;

// Vello gradient.wesl 149-152.
const RADIAL_KIND_WELL_BEHAVED: u32 = 0u;
const RADIAL_KIND_STRIP: u32 = 1u;
const RADIAL_KIND_FOCAL_ON_CIRCLE: u32 = 2u;
const RADIAL_KIND_FOCAL: u32 = 3u;

// pdf.js's BLEND_MODES order (scene/scene.ts), which is Vello's MIX order (helpers/blend.wesl 23-38).
const MIX_MULTIPLY: u32 = 1u;
const MIX_SCREEN: u32 = 2u;
const MIX_OVERLAY: u32 = 3u;
const MIX_DARKEN: u32 = 4u;
const MIX_LIGHTEN: u32 = 5u;
const MIX_COLOR_DODGE: u32 = 6u;
const MIX_COLOR_BURN: u32 = 7u;
const MIX_HARD_LIGHT: u32 = 8u;
const MIX_SOFT_LIGHT: u32 = 9u;
const MIX_DIFFERENCE: u32 = 10u;
const MIX_EXCLUSION: u32 = 11u;
const MIX_HUE: u32 = 12u;
const MIX_SATURATION: u32 = 13u;
const MIX_COLOR: u32 = 14u;
const MIX_LUMINOSITY: u32 = 15u;

// raster/protocol.ts Comp.
const COMP_ALPHA_MASK: u32 = 1u;
const COMP_LUMINOSITY_MASK: u32 = 2u;
const COMP_GRAY_MASK: u32 = 4u;
const COMP_GRAY_PAINT: u32 = 8u;
// Rec. 709, as pdf.js's gray group (build/pdf.mjs 11850-11857).
const LUMA_709: vec3<f32> = vec3<f32>(0.2126, 0.7152, 0.0722);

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
    // 0, or 1 + the first texel of the instance's comp pair.
    @location(5) comp: u32,
}

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) tex_coord: vec2<f32>,
    @location(1) sample_xy: vec2<f32>,
    @interpolate(flat) @location(2) paint: u32,
    @interpolate(flat) @location(3) dense_end: u32,
    @interpolate(flat) @location(4) payload: u32,
    @interpolate(flat) @location(5) lod: f32,
    @interpolate(flat) @location(6) comp: u32,
}

@group(0) @binding(0) var alphas_texture: texture_2d<u32>;
@group(0) @binding(1) var<uniform> config: Config;
@group(1) @binding(0) var image_texture: texture_2d<f32>;
@group(1) @binding(1) var image_sampler: sampler;
@group(2) @binding(0) var paints_texture: texture_2d<u32>;
// The Draw's soft mask layer, and its backdrop: a copy of its frame under it, or a knockout group's backdrop.
@group(3) @binding(0) var mask_texture: texture_2d<f32>;
@group(3) @binding(1) var backdrop_texture: texture_2d<f32>;

fn load_paint_texel(index: u32) -> vec4<u32> {
    let mask = (1u << DATA_WIDTH_BITS) - 1u;
    return textureLoad(paints_texture, vec2<u32>(index & mask, index >> DATA_WIDTH_BITS), 0);
}

// Word \`index\` of a run of words starting at a texel: a gradient's stops or a transfer table.
fn load_table_word(first_texel: u32, index: u32) -> u32 {
    let flat = first_texel * 4u + index;
    let texel = load_paint_texel(flat >> 2u);
    var word = texel.x;
    switch flat & 3u {
        case 1u { word = texel.y; }
        case 2u { word = texel.z; }
        case 3u { word = texel.w; }
        default {}
    }
    return word;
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
    out.comp = instance.comp;
    out.sample_xy = vec2<f32>(0.0);
    out.lod = 0.0;
    let paint_type = (instance.paint >> 26u) & 0x7u;
    let index = instance.paint & PAINT_TEXEL_MASK;
    if paint_type == PAINT_IMAGE || paint_type == PAINT_MASK {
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
    } else if paint_type == PAINT_LINEAR || paint_type == PAINT_RADIAL {
        // Frame px to gradient space (Vello encode.rs 110-160); interpolated, it is the value at each pixel centre.
        let t0 = load_paint_texel(index);
        let t1 = load_paint_texel(index + 1u);
        let m = mat2x2<f32>(
            vec2<f32>(bitcast<f32>(t0.x), bitcast<f32>(t0.y)),
            vec2<f32>(bitcast<f32>(t0.z), bitcast<f32>(t0.w)),
        );
        out.sample_xy = m * pixel + vec2<f32>(bitcast<f32>(t1.x), bitcast<f32>(t1.y));
    }
    return out;
}

// Vello gradient.wesl 274-303: the radial t and whether it is defined, from texel 2.
fn radial_t(p: vec2<f32>, texel2: vec4<u32>) -> vec2<f32> {
    let param = bitcast<f32>(texel2.y);
    var t: f32;
    var is_valid = true;
    switch texel2.x & 0x3u {
        case RADIAL_KIND_WELL_BEHAVED { t = sqrt(p.x * p.x + p.y * p.y) - p.x * param; }
        case RADIAL_KIND_STRIP {
            let p1 = param - p.y * p.y;
            is_valid = p1 >= 0.0;
            t = p.x + sqrt(p1);
        }
        case RADIAL_KIND_FOCAL_ON_CIRCLE {
            t = p.x + p.y * p.y / p.x;
            is_valid = (t >= 0.0) & (p.x != 0.0);
        }
        case RADIAL_KIND_FOCAL, default {
            let discriminant = p.x * p.x - p.y * p.y;
            let root = sqrt(discriminant);
            t = select(root, -root, (texel2.x & 0x4u) != 0u) - p.x * param;
            is_valid = (discriminant >= 0.0) & (t >= 0.0);
        }
    }
    t = bitcast<f32>(texel2.z) * t + bitcast<f32>(texel2.w);
    return vec2<f32>(t, select(0.0, 1.0, is_valid));
}

// The paint and its shape, the paint's own alpha before its opacity. A knockout element's shape is its
// drawn alpha over its constant alpha (pdf.js #createKnockoutMaskCanvas, build/pdf.mjs 10521-10563).
struct Paint {
    color: vec4<f32>,
    shape: f32,
}

// The premultiplied paint at a fragment, before coverage.
fn paint(in: VertexOutput) -> Paint {
    var p: Paint;
    p.color = vec4<f32>(0.0);
    p.shape = 0.0;
    switch (in.paint >> 26u) & 0x7u {
        case PAINT_SOLID {
            p.color = unpack4x8unorm(in.payload);
            p.shape = select(0.0, 1.0, p.color.a > 0.0);
        }
        case PAINT_LINEAR, PAINT_RADIAL {
            // Texel 1: opacity (z low byte), stops' first texel (w); texel 2: radial; texel 3: stop count (x).
            let index = in.paint & PAINT_TEXEL_MASK;
            let t1 = load_paint_texel(index + 1u);
            let entries = load_paint_texel(index + 3u).x;
            var t = in.sample_xy.x + 0.00001;
            var valid = true;
            if ((in.paint >> 26u) & 0x7u) == PAINT_RADIAL {
                let r = radial_t(in.sample_xy, load_paint_texel(index + 2u));
                t = r.x;
                valid = r.y != 0.0;
            }
            let opacity = f32(t1.z & 0xffu) * (1.0 / 255.0);
            // pdf.js's stops as Canvas 2D evaluates them: the last stop at or before t (a later stop wins a tie),
            // then straight interpolation to the next, premultiplied; before the first stop, the first.
            var lo = 0u;
            var hi = entries - 1u;
            while lo < hi {
                let mid = (lo + hi + 1u) >> 1u;
                if bitcast<f32>(load_table_word(t1.w, 2u * mid)) <= t { lo = mid; } else { hi = mid - 1u; }
            }
            let ta = bitcast<f32>(load_table_word(t1.w, 2u * lo));
            let ca = unpack4x8unorm(load_table_word(t1.w, 2u * lo + 1u));
            var straight = ca;
            if lo + 1u < entries {
                let tb = bitcast<f32>(load_table_word(t1.w, 2u * lo + 2u));
                let cb = unpack4x8unorm(load_table_word(t1.w, 2u * lo + 3u));
                straight = mix(ca, cb, clamp((t - ta) / max(tb - ta, 1e-30), 0.0, 1.0));
            }
            let c = vec4<f32>(straight.rgb * straight.a, straight.a);
            p.color = select(vec4<f32>(0.0), opacity * c, valid);
            p.shape = select(0.0, straight.a, valid);
        }
        case PAINT_IMAGE {
            let opacity = f32(in.payload & 0xffu) * (1.0 / 255.0);
            let texel = textureSampleLevel(image_texture, image_sampler, in.sample_xy, in.lod);
            p.color = opacity * texel;
            p.shape = texel.a;
        }
        case PAINT_MASK {
            let a = textureSampleLevel(image_texture, image_sampler, in.sample_xy, in.lod).a;
            p.color = unpack4x8unorm(in.payload) * a;
            p.shape = a;
        }
        default {}
    }
    return p;
}

// A transfer table (word i: the maps of value i, R in the low byte) on the unpremultiplied colour.
fn transfer(color: vec4<f32>, table: u32) -> vec4<f32> {
    if color.a <= 0.0 {
        return color;
    }
    let c = vec3<u32>(round(clamp(color.rgb / color.a, vec3<f32>(0.0), vec3<f32>(1.0)) * 255.0));
    let r = load_table_word(table, c.r) & 0xffu;
    let g = (load_table_word(table, c.g) >> 8u) & 0xffu;
    let b = (load_table_word(table, c.b) >> 16u) & 0xffu;
    return vec4<f32>(vec3<f32>(f32(r), f32(g), f32(b)) * (1.0 / 255.0) * color.a, color.a);
}

// The soft mask's value at a pixel: comp texel 0 = [kind | oob << 8 | mode << 16, BC rgba8, origin x, origin y],
// texel 1 = [scale, transfer table + 1, mask table + 1, 0].
fn mask_value(position: vec2<f32>, t0: vec4<u32>, t1: vec4<u32>) -> f32 {
    let kind = t0.x & 0xffu;
    if (kind & (COMP_ALPHA_MASK | COMP_LUMINOSITY_MASK)) == 0u {
        return 1.0;
    }
    let origin = vec2<f32>(bitcast<f32>(t0.z), bitcast<f32>(t0.w));
    let q = floor((position - origin) * bitcast<f32>(t1.x));
    let size = vec2<f32>(textureDimensions(mask_texture));
    if any(q < vec2<f32>(0.0)) || any(q >= size) {
        // Outside the mask's layer: the worker's value for its backdrop, already through the table.
        return f32((t0.x >> 8u) & 0xffu) * (1.0 / 255.0);
    }
    var m = textureLoad(mask_texture, vec2<i32>(q), 0);
    if (kind & COMP_GRAY_MASK) != 0u {
        m = vec4<f32>(vec3<f32>(dot(m.rgb, LUMA_709)), m.a);
    }
    var v: u32;
    if (kind & COMP_LUMINOSITY_MASK) != 0u {
        // pdf.js build/pdf.mjs 10474-10480: the 8-bit composite over BC, then (0.3 r + 0.59 g + 0.11 b + 0.5) | 0.
        let c8 = round(255.0 * (m.rgb + (1.0 - m.a) * unpack4x8unorm(t0.y).rgb));
        v = u32(floor(0.3 * c8.r + 0.59 * c8.g + 0.11 * c8.b + 0.5));
    } else {
        v = u32(round(255.0 * m.a));
    }
    if t1.z != 0u {
        // A soft mask's one map is the scene's R map (scene/scene.ts transfer); A is the identity.
        v = load_table_word(t1.z - 1u, v) & 0xffu;
    }
    return f32(v) * (1.0 / 255.0);
}

struct Source {
    color: vec4<f32>,
    // The strip's coverage times the soft mask.
    coverage: f32,
    // The coverage times the paint's own alpha: a knockout element's shape.
    shape: f32,
    mode: u32,
}

fn source(in: VertexOutput) -> Source {
    var s: Source;
    s.coverage = 1.0;
    if in.dense_end != 0u {
        s.coverage = sample_strip_alpha(in.tex_coord);
    }
    let p = paint(in);
    s.color = p.color;
    s.mode = 0u;
    if in.comp != 0u {
        let t0 = load_paint_texel(in.comp - 1u);
        let t1 = load_paint_texel(in.comp);
        // pdf.js endGroup: a gray group is made gray first (build/pdf.mjs 11744), then mapped (11764).
        if (t0.x & COMP_GRAY_PAINT) != 0u {
            s.color = vec4<f32>(vec3<f32>(dot(s.color.rgb, LUMA_709)), s.color.a);
        }
        if t1.y != 0u {
            s.color = transfer(s.color, t1.y - 1u);
        }
        s.coverage *= mask_value(in.position.xy, t0, t1);
        s.mode = (t0.x >> 16u) & 0xffu;
    }
    s.shape = s.coverage * p.shape;
    return s;
}

// Vello helpers/blend.wesl 137-272 (blend_mix and its helpers), unchanged.
fn screen(cb: vec3<f32>, cs: vec3<f32>) -> vec3<f32> {
    return cb + cs - (cb * cs);
}

fn color_dodge(cb: f32, cs: f32) -> f32 {
    if cb == 0.0 {
        return 0.0;
    } else if cs == 1.0 {
        return 1.0;
    } else {
        return min(1.0, cb / (1.0 - cs));
    }
}

fn color_burn(cb: f32, cs: f32) -> f32 {
    if cb == 1.0 {
        return 1.0;
    } else if cs == 0.0 {
        return 0.0;
    } else {
        return 1.0 - min(1.0, (1.0 - cb) / cs);
    }
}

fn hard_light(cb: vec3<f32>, cs: vec3<f32>) -> vec3<f32> {
    return select(screen(cb, 2.0 * cs - 1.0), cb * 2.0 * cs, cs <= vec3(0.5));
}

fn soft_light(cb: vec3<f32>, cs: vec3<f32>) -> vec3<f32> {
    let d = select(sqrt(cb), ((16.0 * cb - 12.0) * cb + 4.0) * cb, cb <= vec3(0.25));
    return select(
        cb + (2.0 * cs - 1.0) * (d - cb),
        cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb),
        cs <= vec3(0.5),
    );
}

fn sat(c: vec3<f32>) -> f32 {
    return max(c.x, max(c.y, c.z)) - min(c.x, min(c.y, c.z));
}

fn lum(c: vec3<f32>) -> f32 {
    return dot(c, vec3(0.3, 0.59, 0.11));
}

fn clip_color(c_in: vec3<f32>) -> vec3<f32> {
    var c = c_in;
    let l = lum(c);
    let n = min(c.x, min(c.y, c.z));
    let x = max(c.x, max(c.y, c.z));
    if n < 0.0 && l - n > 0.0 {
        c = l + (((c - l) * l) / (l - n));
    }
    if x > 1.0 && x - l > 0.0 {
        c = l + (((c - l) * (1.0 - l)) / (x - l));
    }
    return c;
}

fn set_lum(c: vec3<f32>, l: f32) -> vec3<f32> {
    return clip_color(c + (l - lum(c)));
}

fn set_sat_inner(cmin: ptr<function, f32>, cmid: ptr<function, f32>, cmax: ptr<function, f32>, s: f32) {
    if *cmax > *cmin {
        *cmid = ((*cmid - *cmin) * s) / (*cmax - *cmin);
        *cmax = s;
    } else {
        *cmid = 0.0;
        *cmax = 0.0;
    }
    *cmin = 0.0;
}

fn set_sat(c: vec3<f32>, s: f32) -> vec3<f32> {
    var r = c.r;
    var g = c.g;
    var b = c.b;
    if r <= g {
        if g <= b {
            set_sat_inner(&r, &g, &b, s);
        } else {
            if r <= b {
                set_sat_inner(&r, &b, &g, s);
            } else {
                set_sat_inner(&b, &r, &g, s);
            }
        }
    } else {
        if r <= b {
            set_sat_inner(&g, &r, &b, s);
        } else {
            if g <= b {
                set_sat_inner(&g, &b, &r, s);
            } else {
                set_sat_inner(&b, &g, &r, s);
            }
        }
    }
    return vec3(r, g, b);
}

fn blend_mix(cb: vec3<f32>, cs: vec3<f32>, mode: u32) -> vec3<f32> {
    var b = vec3(0.0);
    switch mode {
        case MIX_MULTIPLY { b = cb * cs; }
        case MIX_SCREEN { b = screen(cb, cs); }
        case MIX_OVERLAY { b = hard_light(cs, cb); }
        case MIX_DARKEN { b = min(cb, cs); }
        case MIX_LIGHTEN { b = max(cb, cs); }
        case MIX_COLOR_DODGE {
            b = vec3(color_dodge(cb.x, cs.x), color_dodge(cb.y, cs.y), color_dodge(cb.z, cs.z));
        }
        case MIX_COLOR_BURN {
            b = vec3(color_burn(cb.x, cs.x), color_burn(cb.y, cs.y), color_burn(cb.z, cs.z));
        }
        case MIX_HARD_LIGHT { b = hard_light(cb, cs); }
        case MIX_SOFT_LIGHT { b = soft_light(cb, cs); }
        case MIX_DIFFERENCE { b = abs(cb - cs); }
        case MIX_EXCLUSION { b = cb + cs - 2.0 * cb * cs; }
        case MIX_HUE { b = set_lum(set_sat(cs, sat(cb)), lum(cb)); }
        case MIX_SATURATION { b = set_lum(set_sat(cb, sat(cs)), lum(cb)); }
        case MIX_COLOR { b = set_lum(cs, lum(cb)); }
        case MIX_LUMINOSITY { b = set_lum(cb, lum(cs)); }
        default { b = cs; }
    }
    return b;
}

// Vello helpers/blend.wesl 43-70 (blend_mix_compose) with COMPOSE_SRC_OVER: premultiplied in, premultiplied out.
fn blend_over(backdrop: vec4<f32>, src: vec4<f32>, mode: u32) -> vec4<f32> {
    let cs = src.rgb / max(src.a, 1e-15);
    let cb = backdrop.rgb / max(backdrop.a, 1e-15);
    let mixed = mix(cs, blend_mix(cb, cs, mode), backdrop.a);
    return vec4<f32>(mix(backdrop.rgb, mixed, src.a), src.a + backdrop.a * (1.0 - src.a));
}

// Blend state one, one-minus-src-alpha: source-over.
@fragment
fn fs_over(in: VertexOutput) -> @location(0) vec4<f32> {
    let s = source(in);
    return s.coverage * s.color;
}

// No blend state: the backdrop copy under this pixel, blended, mixed by coverage (Vello blend.wesl 117-130). A pixel
// the shape does not cover is left as the pass has it: the copy was taken before the pass, and another blend of the
// same pass may have drawn there.
@fragment
fn fs_blend(in: VertexOutput) -> @location(0) vec4<f32> {
    let s = source(in);
    if s.coverage == 0.0 {
        discard;
    }
    let b = textureLoad(backdrop_texture, vec2<i32>(floor(in.position.xy)), 0);
    return mix(b, blend_over(b, s.color, s.mode), s.coverage);
}

// Blend state zero, one-minus-src-alpha: a knockout element's shape taken out (pdf.js destination-out,
// build/pdf.mjs 10605).
@fragment
fn fs_erase(in: VertexOutput) -> @location(0) vec4<f32> {
    let s = source(in);
    return vec4<f32>(0.0, 0.0, 0.0, s.shape);
}

// Blend state one-minus-dst-alpha, one: the group's backdrop under the shape (pdf.js destination-over,
// build/pdf.mjs 10608-10617).
@fragment
fn fs_restore(in: VertexOutput) -> @location(0) vec4<f32> {
    let s = source(in);
    return s.shape * textureLoad(backdrop_texture, vec2<i32>(floor(in.position.xy)), 0);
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
