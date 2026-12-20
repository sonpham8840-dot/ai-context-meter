//! CPU renderer for egui: rasterizes tessellated meshes into a 0RGB buffer presented with softbuffer.
//!
//! A 300×550 HUD is ~165k pixels; drawing it on the CPU takes a few milliseconds and only happens
//! when something changed, while skipping a GPU context saves the 40–60 MB a graphics driver costs.

use egui::epaint::{ClippedPrimitive, ImageData, Primitive, Vertex};
use egui::{Color32, TextureId, TexturesDelta};
use std::collections::HashMap;

struct Texture {
    w: usize,
    h: usize,
    px: Vec<Color32>, // premultiplied sRGBA
}

#[derive(Default)]
pub struct Renderer {
    textures: HashMap<TextureId, Texture>,
}

impl Renderer {
    pub fn update_textures(&mut self, delta: &TexturesDelta) {
        for (id, d) in delta.set.iter().flat_map(|(id, list)| list.iter().map(move |d| (id, d))) {
            let ImageData::Color(img) = &d.image;
            let (w, h) = (img.width(), img.height());
            match d.pos {
                None => {
                    self.textures.insert(*id, Texture { w, h, px: img.pixels().to_vec() });
                }
                Some([x0, y0]) => {
                    if let Some(t) = self.textures.get_mut(id) {
                        for y in 0..h {
                            let dst = (y0 + y) * t.w + x0;
                            if y0 + y < t.h && x0 + w <= t.w {
                                t.px[dst..dst + w].copy_from_slice(&img.pixels()[y * w..(y + 1) * w]);
                            }
                        }
                    }
                }
            }
        }
        for id in &delta.free {
            self.textures.remove(id);
        }
    }

    pub fn paint(&self, prims: &[ClippedPrimitive], ppp: f32, buf: &mut [u32], w: usize, h: usize, clear: Color32) {
        let c = (clear.r() as u32) << 16 | (clear.g() as u32) << 8 | clear.b() as u32;
        buf.fill(c);
        for cp in prims {
            let clip = cp.clip_rect;
            let cx0 = ((clip.min.x * ppp).round().max(0.0) as usize).min(w);
            let cy0 = ((clip.min.y * ppp).round().max(0.0) as usize).min(h);
            let cx1 = ((clip.max.x * ppp).round().max(0.0) as usize).min(w);
            let cy1 = ((clip.max.y * ppp).round().max(0.0) as usize).min(h);
            if cx0 >= cx1 || cy0 >= cy1 {
                continue;
            }
            let Primitive::Mesh(mesh) = &cp.primitive else { continue };
            let Some(tex) = self.textures.get(&mesh.texture_id) else { continue };
            let v = &mesh.vertices;
            for tri in mesh.indices.chunks_exact(3) {
                raster(&v[tri[0] as usize], &v[tri[1] as usize], &v[tri[2] as usize], ppp, tex, buf, w, (cx0, cy0, cx1, cy1));
            }
        }
    }
}

#[inline]
fn sample(t: &Texture, u: f32, v: f32) -> [f32; 4] {
    // Bilinear, clamped. Most text quads hit texel centres exactly, so this stays crisp.
    let x = (u * t.w as f32 - 0.5).clamp(0.0, (t.w - 1) as f32);
    let y = (v * t.h as f32 - 0.5).clamp(0.0, (t.h - 1) as f32);
    let (x0, y0) = (x as usize, y as usize);
    let (x1, y1) = ((x0 + 1).min(t.w - 1), (y0 + 1).min(t.h - 1));
    let (fx, fy) = (x - x0 as f32, y - y0 as f32);
    let p = |xx: usize, yy: usize| t.px[yy * t.w + xx].to_array();
    let (a, b, c, d) = (p(x0, y0), p(x1, y0), p(x0, y1), p(x1, y1));
    let mut out = [0f32; 4];
    for i in 0..4 {
        let top = a[i] as f32 + (b[i] as f32 - a[i] as f32) * fx;
        let bot = c[i] as f32 + (d[i] as f32 - c[i] as f32) * fx;
        out[i] = (top + (bot - top) * fy) / 255.0;
    }
    out
}

#[allow(clippy::too_many_arguments)]
fn raster(a: &Vertex, b: &Vertex, c: &Vertex, ppp: f32, tex: &Texture, buf: &mut [u32], w: usize, clip: (usize, usize, usize, usize)) {
    let (ax, ay) = (a.pos.x * ppp, a.pos.y * ppp);
    let (bx, by) = (b.pos.x * ppp, b.pos.y * ppp);
    let (cx, cy) = (c.pos.x * ppp, c.pos.y * ppp);
    let area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
    if area.abs() < 1e-6 {
        return;
    }
    let x0 = (ax.min(bx).min(cx).floor().max(clip.0 as f32)) as usize;
    let y0 = (ay.min(by).min(cy).floor().max(clip.1 as f32)) as usize;
    let x1 = (ax.max(bx).max(cx).ceil().min(clip.2 as f32)).max(0.0) as usize;
    let y1 = (ay.max(by).max(cy).ceil().min(clip.3 as f32)).max(0.0) as usize;
    if x0 >= x1 || y0 >= y1 {
        return;
    }
    let inv = 1.0 / area;
    let ca = a.color.to_array().map(|x| x as f32 / 255.0);
    let cb = b.color.to_array().map(|x| x as f32 / 255.0);
    let cc = c.color.to_array().map(|x| x as f32 / 255.0);
    // Flat-colour triangles (all rectangles and most shapes) sample the white texel at uv≈0.
    let same_uv = a.uv == b.uv && b.uv == c.uv;
    let flat_tex = same_uv.then(|| sample(tex, a.uv.x, a.uv.y));
    let eps = -1e-4;
    for py in y0..y1 {
        let fy = py as f32 + 0.5;
        let row = py * w;
        for px in x0..x1 {
            let fx = px as f32 + 0.5;
            let w0 = ((bx - fx) * (cy - fy) - (by - fy) * (cx - fx)) * inv;
            let w1 = ((cx - fx) * (ay - fy) - (cy - fy) * (ax - fx)) * inv;
            let w2 = 1.0 - w0 - w1;
            if w0 < eps || w1 < eps || w2 < eps {
                continue;
            }
            let t = match flat_tex {
                Some(t) => t,
                None => sample(tex, a.uv.x * w0 + b.uv.x * w1 + c.uv.x * w2, a.uv.y * w0 + b.uv.y * w1 + c.uv.y * w2),
            };
            let mut s = [0f32; 4];
            for i in 0..4 {
                s[i] = (ca[i] * w0 + cb[i] * w1 + cc[i] * w2) * t[i];
            }
            if s[3] <= 0.0 && s[0] <= 0.0 && s[1] <= 0.0 && s[2] <= 0.0 {
                continue;
            }
            // Premultiplied "over" in gamma space, which is what egui's own painters do.
            let d = buf[row + px];
            let k = 1.0 - s[3].min(1.0);
            let r = (s[0] * 255.0 + ((d >> 16) & 0xff) as f32 * k + 0.5).min(255.0) as u32;
            let g = (s[1] * 255.0 + ((d >> 8) & 0xff) as f32 * k + 0.5).min(255.0) as u32;
            let bl = (s[2] * 255.0 + (d & 0xff) as f32 * k + 0.5).min(255.0) as u32;
            buf[row + px] = r << 16 | g << 8 | bl;
        }
    }
}
