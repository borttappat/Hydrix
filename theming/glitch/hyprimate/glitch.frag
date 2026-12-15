// Stylized old-school GPU glitch for hyprimate matching hydrix-launcher: the window pops in
// cleanly in place with an untouched interior (no VSync-like screen tearing), framed by
// muted translucent outlined edge layers that lock in over a launcher-style double pulse,
// paired with stylized edge-only border slices + coloured echoes, subtle RGB split, sparse
// glitch bars, and light 2-of-4 CRT scanlines.
//
// Lengths are logical px; source and output are premultiplied.
layout(location = 0) out vec4 color;

const float SLICE_PX = 16.0;   // stylized horizontal slice offset on outer edge/outlines
const float CHROMA_PX = 4.5;   // subtle old-school RGB channel split at strength=1.0
const float SCANLINES = 0.28;  // classic 2-of-4 CRT scanline darkening at full strength

uint mixu(uint x) {
    x ^= x >> 16u;
    x *= 0x7feb352du;
    x ^= x >> 15u;
    x *= 0x846ca68bu;
    x ^= x >> 16u;
    return x;
}

uint seed_u() {
    return mixu(uint(hypr_seed.x * 16777216.0));
}

// A value in [0,1) for (cell, salt), stable for the given salt.
float rnd(int cell, uint salt) {
    return float(mixu(seed_u() ^ mixu(uint(cell + 65536) ^ mixu(salt))) >> 8u) / 16777216.0;
}

// Smooth launcher-style double-pulse envelope: stays readable through the first ~65%
// with a secondary pulse around t=0.42, then settles cleanly to 0 at t=1.
float pulse_env(float x) {
    float t = clamp(x, 0.0, 1.0);
    float base = 1.0 - smoothstep(0.05, 1.0, t);
    float d1 = (t - 0.24) / 0.11;
    float d2 = (t - 0.44) / 0.12;
    float dip = 1.0 - 0.35 * exp(-(d1 * d1));
    float second = 0.28 * exp(-(d2 * d2));
    return clamp(base * dip + second * (1.0 - smoothstep(0.65, 1.0, t)), 0.0, 1.0);
}

vec4 over(vec4 dst, vec4 src) {
    return src + dst * (1.0 - src.a);
}

vec4 sample_px(vec2 p) {
    return hypr_sample_source(p / hypr_size);
}

// Uneven bands: cells of `cell` px, each split once at random. Returns a band id.
int band(float pos, float cell, uint salt) {
    float c = floor(pos / cell);
    float cut = mix(0.25, 0.75, rnd(int(c), salt)) * cell;
    return int(c) * 2 + (pos - c * cell > cut ? 1 : 0);
}

// Signed distance to a rectangle of size `sz` expanded by `pad` and shifted by `off`.
float rect_sdf(vec2 pt, vec2 sz, vec2 off, vec2 pad) {
    vec2 h = max(sz * 0.5 + pad, vec2(1.0));
    vec2 d = abs(pt - (sz * 0.5 + off)) - h;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

void main() {
    vec2 size = hypr_size;
    float t = clamp(hypr_progress, 0.0, 1.0);
    bool opening = hypr_event != 1;
    vec2 q = hypr_window_uv() * size;

    float k_base = clamp(strength, 0.0, 1.0);
    // Engage the full double-pulse glitch immediately on both open and close.
    float k = pulse_env(t) * k_base;
    // Close: dissolve the window body first while keeping glitch echoes crisp until t=1.
    float body_alpha = opening ? 1.0 : (1.0 - smoothstep(0.25, 0.80, t));
    float effect_alpha = opening ? 1.0 : (1.0 - smoothstep(0.55, 1.0, t));

    if (k < 0.005) {
        color = sample_px(q) * body_alpha;
        return;
    }

    float u = clamp(size.y * 0.06, 10.0, unit);
    float sp = spread * 2.0; // 1.0 at default spread=0.5
    int tick = int(floor(hypr_elapsed * tick_hz));
    uint utick = uint(tick);

    // Distance from any edge and specifically from left/right borders.
    float edge_d = min(min(q.x, size.x - q.x), min(q.y, size.y - q.y));
    float rim = 1.0 - smoothstep(0.0, u * mix(1.8, 3.4, k_base), max(edge_d, 0.0));
    float edge_lr = 1.0 - smoothstep(0.0, u * 1.1, max(min(q.x, size.x - q.x), 0.0));

    // Stylized horizontal glitch slices: only displace the translucent outline layers and
    // the immediate border edge (never creating VSync-like screen tears across the body).
    int sb = band(q.y, max(u * 0.65, 14.0), 1u + utick * 31u);
    bool s_on = rnd(sb, 2u + utick * 17u) < clamp(0.38 * k, 0.0, 0.45);
    float s_dir = rnd(sb, 3u + utick * 19u) < 0.5 ? -1.0 : 1.0;
    float s_mag = mix(0.45, 1.0, rnd(sb, 4u + utick * 23u));
    float slice_dx = s_on ? s_dir * s_mag * SLICE_PX * sp * k : 0.0;
    slice_dx = clamp(slice_dx, -size.x * 0.035, size.x * 0.035);

    // Keep the window body cleanly anchored, with only a crisp edge-border step on active slices.
    vec2 p_body = q - vec2(slice_dx * edge_lr * 0.55, 0.0);
    vec2 p_frame = q - vec2(slice_dx, 0.0);
    vec4 body = sample_px(p_body);

    // Border colours: sample the window's border ring when present, else configured pair.
    vec3 ca = color_a;
    vec3 cb = color_b;
    if (sample_border && border_px > 0.0) {
        vec4 sl = sample_px(vec2(border_px * 0.5, size.y * 0.5));
        vec4 sr = sample_px(vec2(size.x - border_px * 0.5, size.y * 0.5));
        if (sl.a > 0.5) ca = sl.rgb / sl.a;
        if (sr.a > 0.5) cb = sr.rgb / sr.a;
    }

    // Subtle old-school RGB chromatic split (hits borders/text cleanly, dark bg stays dark).
    float chroma = CHROMA_PX * sp * k * (0.35 + 0.65 * rim);
    if (chroma > 0.35 && body.a > 0.02) {
        vec4 sr_c = sample_px(p_body + vec2(chroma, 0.0));
        vec4 sb_c = sample_px(p_body - vec2(chroma, 0.0));
        body.r = min(mix(body.r, sr_c.r, 0.55), body.a);
        body.b = min(mix(body.b, sb_c.b, 0.55), body.a);
    }

    // Muted translucent outlined echo layers around the outer edges: on open they
    // lock straight into the border by t ~ 0.55; on close they burst outward immediately
    // and linger briefly as the window body dissolves underneath.
    float out_t = opening ? (1.0 - smoothstep(0.0, 0.55, t)) : (1.0 - smoothstep(0.15, 0.95, t));
    float spread_t = opening ? out_t : mix(0.35, 1.0, smoothstep(0.0, 0.45, t));
    float ox = min((10.0 * sp + 4.0) * spread_t * k_base, size.x * 0.026);
    float oy = min((5.0 * sp + 2.0) * spread_t * k_base, size.y * 0.013);
    float ghost = clamp(out_t * k_base * 1.5, 0.0, 1.0) * effect_alpha;
    float line_w = max(border_px, 1.5);
    float edge_only = 1.0 - smoothstep(0.05, 0.2, body.a);

    vec4 body_draw = body * body_alpha;
    vec4 out_c = body_draw;
    if (ghost > 0.005) {
        float da = rect_sdf(p_frame, size, vec2(-ox * 0.85, oy * 0.75), vec2(ox * 0.55, oy * 0.55));
        float db = rect_sdf(p_frame, size, vec2(ox * 0.85, -oy * 0.75), vec2(ox * 0.35, oy * 0.35));
        float stroke_a = 1.0 - smoothstep(line_w * 0.4, line_w * 1.2, abs(da));
        float stroke_b = 1.0 - smoothstep(line_w * 0.4, line_w * 1.2, abs(db));
        float fill_a = (1.0 - smoothstep(-1.0, 1.0, da)) * edge_only * 0.10;
        float fill_b = (1.0 - smoothstep(-1.0, 1.0, db)) * edge_only * 0.08;

        vec4 halo = vec4(0.0);
        halo = over(halo, vec4(ca, 1.0) * clamp(stroke_a * 0.38 + fill_a, 0.0, 0.44) * ghost);
        halo = over(halo, vec4(cb, 1.0) * clamp(stroke_b * 0.32 + fill_b, 0.0, 0.38) * ghost);
        out_c = over(halo, body_draw);

        // Matching muted inset translucent outline echo for edge-flush tiled windows.
        if (rim > 0.02) {
            float inset = max(ox * 0.6, 2.0);
            float dc = rect_sdf(p_frame, size, vec2(0.0), vec2(-inset));
            float stroke_c = 1.0 - smoothstep(line_w * 0.35, line_w * 1.0, abs(dc));
            float band_c = (1.0 - smoothstep(0.0, inset + 1.0, edge_d)) * step(0.0, edge_d) * 0.07;
            float ca_mix = clamp(stroke_c * 0.26 + band_c, 0.0, 0.32);
            vec3 ec = mix(ca, cb, clamp(q.x / max(size.x, 1.0), 0.0, 1.0));
            out_c = over(out_c, vec4(ec, 1.0) * ca_mix * ghost * body.a);
        }
    }

    // Crisp stylized horizontal glitch bars hugging the edges (muted border colours).
    if (rim > 0.08 && density > 0.0) {
        vec2 cell = vec2(max(u * 2.4, 26.0), max(u * 2.0, 22.0));
        vec2 ci = floor(q / cell);
        vec2 local = fract(q / cell);
        int bid = int(ci.x) * 977 + int(ci.y) + tick * 7919;
        float inside = step(0.0, q.x) * step(q.x, size.x) * step(0.0, q.y) * step(q.y, size.y);
        float b_prob = clamp(0.24 * k_base * density * rim, 0.0, 0.55);
        if (inside > 0.0 && rnd(bid, 8u) < b_prob) {
            float bw = mix(0.28, 0.72, rnd(bid, 9u));
            float bh = mix(0.10, 0.22, rnd(bid, 10u));
            float bx = rnd(bid, 11u) * (1.0 - bw);
            float by = rnd(bid, 12u) * (1.0 - bh);
            if (local.x >= bx && local.x <= bx + bw && local.y >= by && local.y <= by + bh) {
                vec3 bc = rnd(bid, 13u) < 0.5 ? ca : cb;
                out_c = over(out_c, vec4(bc, 1.0) * clamp(k * 0.90, 0.0, 0.45) * effect_alpha);
            }
        }
    }

    // Subtle 2-of-4 CRT scanlines near the edges, fading cleanly with k.
    if (mod(floor(q.y), 4.0) < 2.0) out_c *= 1.0 - SCANLINES * clamp(k * 1.3, 0.0, 1.0) * mix(rim, 1.0, 0.25);

    color = out_c;
}
