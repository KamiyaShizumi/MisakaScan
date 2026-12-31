//! Preview auto-crop, oriented document detection, physical margin expansion, and deskew.
//!
//! Clean-room Rust port of `scripts/preview_bounds.py`.

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Point2 {
    pub x: f64,
    pub y: f64,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct DetectedQuad {
    /// Corners in order: top-left, top-right, bottom-right, bottom-left (image pixels).
    pub corners: [Point2; 4],
    /// Angle in degrees within [-45, 45].
    pub angle_deg: f64,
    pub fill_ratio: f64,
    pub border_contrast: f64,
    pub is_axis_aligned: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ExpandedMarginResult {
    pub quad: [Point2; 4],
    pub actual_margin_mm: f64,
}

fn clamp_i(v: i32, lo: i32, hi: i32) -> i32 {
    v.max(lo).min(hi)
}

/// Bilinear downscale so max dimension <= `max_dim`.
pub fn downscale_rgb8(
    src: &[u8],
    width: usize,
    height: usize,
    max_dim: usize,
) -> (Vec<u8>, usize, usize) {
    let long = width.max(height);
    if long <= max_dim {
        return (src.to_vec(), width, height);
    }
    let scale = max_dim as f64 / long as f64;
    let nw = (width as f64 * scale).round().max(1.0) as usize;
    let nh = (height as f64 * scale).round().max(1.0) as usize;
    let mut dst = vec![0u8; nw * nh * 3];
    for y in 0..nh {
        let sy = ((y as f64 + 0.5) * height as f64 / nh as f64 - 0.5).clamp(0.0, (height - 1) as f64);
        let y0 = sy.floor() as usize;
        let y1 = (y0 + 1).min(height - 1);
        let fy = sy - y0 as f64;
        for x in 0..nw {
            let sx = ((x as f64 + 0.5) * width as f64 / nw as f64 - 0.5).clamp(0.0, (width - 1) as f64);
            let x0 = sx.floor() as usize;
            let x1 = (x0 + 1).min(width - 1);
            let fx = sx - x0 as f64;
            for c in 0..3 {
                let p00 = src[(y0 * width + x0) * 3 + c] as f64;
                let p10 = src[(y0 * width + x1) * 3 + c] as f64;
                let p01 = src[(y1 * width + x0) * 3 + c] as f64;
                let p11 = src[(y1 * width + x1) * 3 + c] as f64;
                let top = p00 + (p10 - p00) * fx;
                let bot = p01 + (p11 - p01) * fx;
                dst[(y * nw + x) * 3 + c] = (top + (bot - top) * fy).round().clamp(0.0, 255.0) as u8;
            }
        }
    }
    (dst, nw, nh)
}

/// 3x3 median filter on RGB8 buffer.
pub fn median_filter_3x3_rgb8(src: &[u8], width: usize, height: usize) -> Vec<u8> {
    let mut dst = src.to_vec();
    if width < 3 || height < 3 {
        return dst;
    }
    let mut win = [0u8; 9];
    for y in 1..height - 1 {
        for x in 1..width - 1 {
            for c in 0..3 {
                let mut k = 0;
                for dy in -1..=1i32 {
                    for dx in -1..=1i32 {
                        let yy = (y as i32 + dy) as usize;
                        let xx = (x as i32 + dx) as usize;
                        win[k] = src[(yy * width + xx) * 3 + c];
                        k += 1;
                    }
                }
                win.sort_unstable();
                dst[(y * width + x) * 3 + c] = win[4];
            }
        }
    }
    dst
}

fn median_u8(vals: &mut [u8]) -> u8 {
    vals.sort_unstable();
    vals[vals.len() / 2]
}

fn cross(o: Point2, a: Point2, b: Point2) -> f64 {
    (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
}

/// Andrew's monotone chain convex hull.
fn convex_hull(mut pts: Vec<Point2>) -> Vec<Point2> {
    if pts.len() <= 2 {
        return pts;
    }
    pts.sort_by(|a, b| {
        a.x.partial_cmp(&b.x)
            .unwrap()
            .then_with(|| a.y.partial_cmp(&b.y).unwrap())
    });
    pts.dedup_by(|a, b| (a.x - b.x).abs() < 1e-9 && (a.y - b.y).abs() < 1e-9);
    if pts.len() <= 2 {
        return pts;
    }
    let mut lower = Vec::with_capacity(pts.len());
    for &p in &pts {
        while lower.len() >= 2 && cross(lower[lower.len() - 2], lower[lower.len() - 1], p) <= 0.0 {
            lower.pop();
        }
        lower.push(p);
    }
    let mut upper = Vec::with_capacity(pts.len());
    for &p in pts.iter().rev() {
        while upper.len() >= 2 && cross(upper[upper.len() - 2], upper[upper.len() - 1], p) <= 0.0 {
            upper.pop();
        }
        upper.push(p);
    }
    lower.pop();
    upper.pop();
    lower.extend(upper);
    lower
}

/// Returns `(corners TL/TR/BR/BL, angle_deg in [-45,45], rect_area)` of minimum-area oriented rect.
fn min_area_rect(hull: &[Point2]) -> ([Point2; 4], f64, f64) {
    let n = hull.len();
    let mut best_area = f64::INFINITY;
    let mut best_corners = [Point2 { x: 0.0, y: 0.0 }; 4];
    let mut best_angle = 0.0f64;

    for i in 0..n {
        let p0 = hull[i];
        let p1 = hull[(i + 1) % n];
        let dx = p1.x - p0.x;
        let dy = p1.y - p0.y;
        let edge_len = (dx * dx + dy * dy).sqrt();
        if edge_len < 1e-9 {
            continue;
        }
        let ux = dx / edge_len;
        let uy = dy / edge_len;
        let vx = -uy;
        let vy = ux;

        let mut min_u = f64::INFINITY;
        let mut max_u = f64::NEG_INFINITY;
        let mut min_v = f64::INFINITY;
        let mut max_v = f64::NEG_INFINITY;
        for p in hull {
            let u = p.x * ux + p.y * uy;
            let v = p.x * vx + p.y * vy;
            min_u = min_u.min(u);
            max_u = max_u.max(u);
            min_v = min_v.min(v);
            max_v = max_v.max(v);
        }
        let area = (max_u - min_u) * (max_v - min_v);
        if area < best_area {
            best_area = area;
            let mut angle = dy.atan2(dx).to_degrees();
            while angle > 45.0 {
                angle -= 90.0;
            }
            while angle < -45.0 {
                angle += 90.0;
            }
            best_angle = angle;
            best_corners = [
                Point2 { x: ux * min_u + vx * min_v, y: uy * min_u + vy * min_v },
                Point2 { x: ux * max_u + vx * min_v, y: uy * max_u + vy * min_v },
                Point2 { x: ux * max_u + vx * max_v, y: uy * max_u + vy * max_v },
                Point2 { x: ux * min_u + vx * max_v, y: uy * min_u + vy * max_v },
            ];
        }
    }

    (order_quad(best_corners), best_angle, best_area)
}

fn order_quad(pts: [Point2; 4]) -> [Point2; 4] {
    let cx = pts.iter().map(|p| p.x).sum::<f64>() * 0.25;
    let cy = pts.iter().map(|p| p.y).sum::<f64>() * 0.25;
    let mut with_angle: Vec<(f64, Point2)> = pts
        .iter()
        .map(|&p| ((p.y - cy).atan2(p.x - cx), p))
        .collect();
    with_angle.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap());
    // In image coordinates (y down): TL is ~ -135 deg, TR ~ -45, BR ~ +45, BL ~ +135.
    // Find vertex with smallest x + y -> TL.
    let mut min_idx = 0usize;
    let mut min_sum = f64::INFINITY;
    for (i, (_, p)) in with_angle.iter().enumerate() {
        let s = p.x + p.y;
        if s < min_sum {
            min_sum = s;
            min_idx = i;
        }
    }
    [
        with_angle[min_idx].1,
        with_angle[(min_idx + 1) % 4].1,
        with_angle[(min_idx + 2) % 4].1,
        with_angle[(min_idx + 3) % 4].1,
    ]
}

fn sample_rgb(rgb: &[u8], w: usize, h: usize, x: f64, y: f64) -> [f64; 3] {
    let xi = clamp_i(x.round() as i32, 0, w as i32 - 1) as usize;
    let yi = clamp_i(y.round() as i32, 0, h as i32 - 1) as usize;
    let idx = (yi * w + xi) * 3;
    [rgb[idx] as f64, rgb[idx + 1] as f64, rgb[idx + 2] as f64]
}

fn border_contrast(rgb: &[u8], w: usize, h: usize, quad: &[Point2; 4]) -> f64 {
    // Match Windows `scripts/preview_bounds.py`: require visible contrast on EVERY side
    // by taking the 35th-percentile delta per side and returning the minimum across all 4 sides.
    let mut min_side = f64::INFINITY;
    let mut deltas = Vec::with_capacity(33);
    for side in 0..4 {
        deltas.clear();
        let a = quad[side];
        let b = quad[(side + 1) % 4];
        let dx = b.x - a.x;
        let dy = b.y - a.y;
        let len = (dx * dx + dy * dy).sqrt();
        if len < 4.0 {
            return 0.0;
        }
        let off = (len / 12.0).min(3.0).max(1.5);
        let nx = -dy / len;
        let ny = dx / len;
        for k in 0..33 {
            let t = 0.12 + 0.76 * (k as f64 / 32.0);
            let px = a.x + dx * t;
            let py = a.y + dy * t;
            let p_in = sample_rgb(rgb, w, h, px + nx * off, py + ny * off);
            let p_out = sample_rgb(rgb, w, h, px - nx * off, py - ny * off);
            let d = (p_in[0] - p_out[0])
                .abs()
                .max((p_in[1] - p_out[1]).abs())
                .max((p_in[2] - p_out[2]).abs());
            deltas.push(d);
        }
        deltas.sort_by(|a, b| a.partial_cmp(b).unwrap());
        let p35 = ((deltas.len() as f64) * 0.35).floor() as usize;
        min_side = min_side.min(deltas[p35.min(deltas.len() - 1)]);
    }
    if min_side.is_finite() { min_side } else { 0.0 }
}

/// Detects an oriented document/photo on a flatbed RGB8 preview image.
pub fn detect_document_rgb8(src: &[u8], width: usize, height: usize) -> Option<DetectedQuad> {
    if width < 40 || height < 40 || src.len() < width * height * 3 {
        return None;
    }
    let (small, sw, sh) = downscale_rgb8(src, width, height, 840);
    let smooth = median_filter_3x3_rgb8(&small, sw, sh);

    // Estimate flatbed background from 7-pixel rim around perimeter.
    let rim = 7usize.min(sw / 8).min(sh / 8).max(1);
    let mut rs = Vec::new();
    let mut gs = Vec::new();
    let mut bs = Vec::new();
    for y in 0..sh {
        for x in 0..sw {
            if y < rim || y >= sh - rim || x < rim || x >= sw - rim {
                let i = (y * sw + x) * 3;
                rs.push(smooth[i]);
                gs.push(smooth[i + 1]);
                bs.push(smooth[i + 2]);
            }
        }
    }
    let bg = [median_u8(&mut rs), median_u8(&mut gs), median_u8(&mut bs)];
    let min_area = ((sw * sh) as f64 * 0.002).max(100.0);

    let mut best: Option<(f64, DetectedQuad)> = None;
    let sx = width as f64 / sw as f64;
    let sy = height as f64 / sh as f64;

    // Reuse scratch buffers across threshold passes to avoid repeated heap churn.
    let mut mask = vec![false; sw * sh];
    let mut visited = vec![false; sw * sh];
    let mut stack = Vec::with_capacity(4096);

    for thresh in [40u8, 24, 13, 8] {
        for i in 0..(sw * sh) {
            let dr = (smooth[i * 3] as i16 - bg[0] as i16).unsigned_abs() as u8;
            let dg = (smooth[i * 3 + 1] as i16 - bg[1] as i16).unsigned_abs() as u8;
            let db = (smooth[i * 3 + 2] as i16 - bg[2] as i16).unsigned_abs() as u8;
            mask[i] = dr.max(dg).max(db) >= thresh;
        }

        // 4-connected component labeling via iterative flood fill.
        visited.fill(false);
        for start_y in 3..sh.saturating_sub(3) {
            for start_x in 3..sw.saturating_sub(3) {
                let sidx = start_y * sw + start_x;
                if !mask[sidx] || visited[sidx] {
                    continue;
                }
                visited[sidx] = true;
                stack.clear();
                stack.push((start_x, start_y));
                let mut area = 0usize;
                let mut min_x = start_x;
                let mut max_x = start_x;
                let mut min_y = start_y;
                let mut max_y = start_y;
                let mut boundary = Vec::new();

                while let Some((cx, cy)) = stack.pop() {
                    area += 1;
                    min_x = min_x.min(cx);
                    max_x = max_x.max(cx);
                    min_y = min_y.min(cy);
                    max_y = max_y.max(cy);

                    let mut is_boundary = false;
                    let neighbors = [
                        (cx.wrapping_sub(1), cy),
                        (cx + 1, cy),
                        (cx, cy.wrapping_sub(1)),
                        (cx, cy + 1),
                    ];
                    for (nx, ny) in neighbors {
                        if nx >= sw || ny >= sh {
                            is_boundary = true;
                            continue;
                        }
                        let nidx = ny * sw + nx;
                        if !mask[nidx] {
                            is_boundary = true;
                        } else if !visited[nidx] {
                            visited[nidx] = true;
                            stack.push((nx, ny));
                        }
                    }
                    if is_boundary {
                        boundary.push(Point2 {
                            x: cx as f64 + 0.5,
                            y: cy as f64 + 0.5,
                        });
                    }
                }

                if (area as f64) < min_area {
                    continue;
                }
                if min_x < 3 || min_y < 3 || max_x >= sw - 3 || max_y >= sh - 3 {
                    continue;
                }
                if (max_x - min_x) < 14 || (max_y - min_y) < 14 {
                    continue;
                }
                let hull = convex_hull(boundary);
                if hull.len() < 4 {
                    continue;
                }
                let (quad_s, angle_deg, rect_area) = min_area_rect(&hull);
                if rect_area < 1.0 {
                    continue;
                }
                let fill_ratio = (area as f64) / rect_area;
                if fill_ratio < 0.69 {
                    continue;
                }
                let contrast = border_contrast(&smooth, sw, sh, &quad_s);
                if contrast < 7.0 {
                    continue;
                }
                let score = contrast.min(60.0) * (area as f64).sqrt();
                if best.as_ref().map_or(true, |(bs, _)| score > *bs) {
                    let is_axis_aligned = angle_deg.abs() < 0.7;
                    let mut corners = [
                        Point2 { x: quad_s[0].x * sx, y: quad_s[0].y * sy },
                        Point2 { x: quad_s[1].x * sx, y: quad_s[1].y * sy },
                        Point2 { x: quad_s[2].x * sx, y: quad_s[2].y * sy },
                        Point2 { x: quad_s[3].x * sx, y: quad_s[3].y * sy },
                    ];
                    let final_angle = if is_axis_aligned {
                        let x0 = corners.iter().map(|p| p.x).fold(f64::INFINITY, f64::min);
                        let x1 = corners.iter().map(|p| p.x).fold(f64::NEG_INFINITY, f64::max);
                        let y0 = corners.iter().map(|p| p.y).fold(f64::INFINITY, f64::min);
                        let y1 = corners.iter().map(|p| p.y).fold(f64::NEG_INFINITY, f64::max);
                        corners = [
                            Point2 { x: x0, y: y0 },
                            Point2 { x: x1, y: y0 },
                            Point2 { x: x1, y: y1 },
                            Point2 { x: x0, y: y1 },
                        ];
                        0.0
                    } else {
                        angle_deg
                    };
                    best = Some((
                        score,
                        DetectedQuad {
                            corners,
                            angle_deg: final_angle,
                            fill_ratio,
                            border_contrast: contrast,
                            is_axis_aligned,
                        },
                    ));
                }
            }
        }
    }

    best.map(|(_, q)| q)
        .or_else(|| detect_axis_aligned_bounds_rgb8(&smooth, sw, sh, width, height))
}

/// Axis-aligned bounding-box fallback mirroring Windows `preview_bounds.py` `detect_bounds`
/// for low-skew documents when the oriented minimum-area rectangle pass finds no candidate.
pub fn detect_axis_aligned_bounds_rgb8(
    smooth: &[u8],
    sw: usize,
    sh: usize,
    full_width: usize,
    full_height: usize,
) -> Option<DetectedQuad> {
    if sw < 24 || sh < 24 || smooth.len() < sw * sh * 3 {
        return None;
    }
    let rim = 5usize.min(sw / 8).min(sh / 8).max(1);
    let mut rs = Vec::new();
    let mut gs = Vec::new();
    let mut bs = Vec::new();
    for y in 0..sh {
        for x in 0..sw {
            if y < rim || y >= sh - rim || x < rim || x >= sw - rim {
                let i = (y * sw + x) * 3;
                rs.push(smooth[i]);
                gs.push(smooth[i + 1]);
                bs.push(smooth[i + 2]);
            }
        }
    }
    let bg = [median_u8(&mut rs), median_u8(&mut gs), median_u8(&mut bs)];
    let mut min_x = sw;
    let mut max_x = 0usize;
    let mut min_y = sh;
    let mut max_y = 0usize;
    let mut fg_count = 0usize;
    for y in rim..sh.saturating_sub(rim) {
        for x in rim..sw.saturating_sub(rim) {
            let i = (y * sw + x) * 3;
            let dr = (smooth[i] as i16 - bg[0] as i16).unsigned_abs() as u8;
            let dg = (smooth[i + 1] as i16 - bg[1] as i16).unsigned_abs() as u8;
            let db = (smooth[i + 2] as i16 - bg[2] as i16).unsigned_abs() as u8;
            if dr.max(dg).max(db) >= 18 {
                fg_count += 1;
                min_x = min_x.min(x);
                max_x = max_x.max(x);
                min_y = min_y.min(y);
                max_y = max_y.max(y);
            }
        }
    }
    if fg_count < 100 || max_x <= min_x + 14 || max_y <= min_y + 14 {
        return None;
    }
    let box_area = ((max_x - min_x + 1) * (max_y - min_y + 1)) as f64;
    let fill_ratio = fg_count as f64 / box_area;
    if fill_ratio < 0.72 {
        return None;
    }
    let quad_s = [
        Point2 { x: min_x as f64, y: min_y as f64 },
        Point2 { x: (max_x + 1) as f64, y: min_y as f64 },
        Point2 { x: (max_x + 1) as f64, y: (max_y + 1) as f64 },
        Point2 { x: min_x as f64, y: (max_y + 1) as f64 },
    ];
    let contrast = border_contrast(smooth, sw, sh, &quad_s);
    if contrast < 10.0 {
        return None;
    }
    let sx = full_width as f64 / sw as f64;
    let sy = full_height as f64 / sh as f64;
    Some(DetectedQuad {
        corners: [
            Point2 { x: quad_s[0].x * sx, y: quad_s[0].y * sy },
            Point2 { x: quad_s[1].x * sx, y: quad_s[1].y * sy },
            Point2 { x: quad_s[2].x * sx, y: quad_s[2].y * sy },
            Point2 { x: quad_s[3].x * sx, y: quad_s[3].y * sy },
        ],
        angle_deg: 0.0,
        fill_ratio,
        border_contrast: contrast,
        is_axis_aligned: true,
    })
}

/// Expands a quad outward by `margin_mm` using exact `(dpi_x, dpi_y)` and clamps uniformly
/// so all corners remain inside `[0, img_w] x [0, img_h]`.
pub fn expand_border_with_margin(
    quad: [Point2; 4],
    img_w: f64,
    img_h: f64,
    dpi_x: f64,
    dpi_y: f64,
    margin_mm: f64,
) -> ExpandedMarginResult {
    let target_mm = margin_mm.clamp(0.0, 30.0);
    if target_mm <= 0.0 || dpi_x <= 0.0 || dpi_y <= 0.0 {
        return ExpandedMarginResult {
            quad,
            actual_margin_mm: 0.0,
        };
    }

    let mm_to_px_x = dpi_x / 25.4;
    let mm_to_px_y = dpi_y / 25.4;

    let compute = |mm: f64| -> [Point2; 4] {
        // Compute outward unit normal (in physical mm space) for each edge, then intersect adjacent shifted lines.
        let mut lines = [(Point2 { x: 0.0, y: 0.0 }, Point2 { x: 1.0, y: 0.0 }); 4];
        let cx = quad.iter().map(|p| p.x / mm_to_px_x).sum::<f64>() * 0.25;
        let cy = quad.iter().map(|p| p.y / mm_to_px_y).sum::<f64>() * 0.25;
        for i in 0..4 {
            let a = Point2 {
                x: quad[i].x / mm_to_px_x,
                y: quad[i].y / mm_to_px_y,
            };
            let b = Point2 {
                x: quad[(i + 1) % 4].x / mm_to_px_x,
                y: quad[(i + 1) % 4].y / mm_to_px_y,
            };
            let dx = b.x - a.x;
            let dy = b.y - a.y;
            let len = (dx * dx + dy * dy).sqrt().max(1e-9);
            let mut nx = -dy / len;
            let mut ny = dx / len;
            let mx = (a.x + b.x) * 0.5;
            let my = (a.y + b.y) * 0.5;
            if (mx - cx) * nx + (my - cy) * ny < 0.0 {
                nx = -nx;
                ny = -ny;
            }
            lines[i] = (
                Point2 {
                    x: a.x + nx * mm,
                    y: a.y + ny * mm,
                },
                Point2 { x: dx / len, y: dy / len },
            );
        }
        let mut out = [Point2 { x: 0.0, y: 0.0 }; 4];
        for i in 0..4 {
            let (p1, d1) = lines[(i + 3) % 4];
            let (p2, d2) = lines[i];
            let det = d1.x * d2.y - d1.y * d2.x;
            if det.abs() < 1e-9 {
                out[i] = Point2 {
                    x: p2.x * mm_to_px_x,
                    y: p2.y * mm_to_px_y,
                };
            } else {
                let t = ((p2.x - p1.x) * d2.y - (p2.y - p1.y) * d2.x) / det;
                out[i] = Point2 {
                    x: (p1.x + d1.x * t) * mm_to_px_x,
                    y: (p1.y + d1.y * t) * mm_to_px_y,
                };
            }
        }
        out
    };

    let fits = |q: &[Point2; 4]| -> bool {
        q.iter()
            .all(|p| p.x >= 0.0 && p.x <= img_w && p.y >= 0.0 && p.y <= img_h)
    };

    let full = compute(target_mm);
    if fits(&full) {
        return ExpandedMarginResult {
            quad: full,
            actual_margin_mm: target_mm,
        };
    }

    // Binary search largest uniform margin that fits within the image bounds.
    let mut lo = 0.0f64;
    let mut hi = target_mm;
    for _ in 0..24 {
        let mid = (lo + hi) * 0.5;
        if fits(&compute(mid)) {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    ExpandedMarginResult {
        quad: compute(lo),
        actual_margin_mm: (lo * 100.0).round() / 100.0,
    }
}

/// Deskews a quad region from an RGB8 image using bilinear resampling (rejects output > 2x input area).
pub fn deskew_quad_rgb8(
    src: &[u8],
    width: usize,
    height: usize,
    quad: [Point2; 4],
) -> Result<(Vec<u8>, usize, usize), String> {
    let dist = |a: Point2, b: Point2| ((a.x - b.x).powi(2) + (a.y - b.y).powi(2)).sqrt();
    let out_w = dist(quad[0], quad[1]).max(dist(quad[3], quad[2])).round().max(1.0) as usize;
    let out_h = dist(quad[0], quad[3]).max(dist(quad[1], quad[2])).round().max(1.0) as usize;
    if (out_w as u64) * (out_h as u64) > (width as u64) * (height as u64) * 2 {
        return Err("deskew output area exceeds 2x input area".into());
    }
    let mut out = vec![0u8; out_w * out_h * 3];
    for y in 0..out_h {
        let v = if out_h == 1 { 0.0 } else { y as f64 / (out_h - 1) as f64 };
        let lx = quad[0].x + (quad[3].x - quad[0].x) * v;
        let ly = quad[0].y + (quad[3].y - quad[0].y) * v;
        let rx = quad[1].x + (quad[2].x - quad[1].x) * v;
        let ry = quad[1].y + (quad[2].y - quad[1].y) * v;
        for x in 0..out_w {
            let u = if out_w == 1 { 0.0 } else { x as f64 / (out_w - 1) as f64 };
            let sx = (lx + (rx - lx) * u).clamp(0.0, (width - 1) as f64);
            let sy = (ly + (ry - ly) * u).clamp(0.0, (height - 1) as f64);
            let x0 = sx.floor() as usize;
            let y0 = sy.floor() as usize;
            let x1 = (x0 + 1).min(width - 1);
            let y1 = (y0 + 1).min(height - 1);
            let fx = sx - x0 as f64;
            let fy = sy - y0 as f64;
            for c in 0..3 {
                let p00 = src[(y0 * width + x0) * 3 + c] as f64;
                let p10 = src[(y0 * width + x1) * 3 + c] as f64;
                let p01 = src[(y1 * width + x0) * 3 + c] as f64;
                let p11 = src[(y1 * width + x1) * 3 + c] as f64;
                let top = p00 + (p10 - p00) * fx;
                let bot = p01 + (p11 - p01) * fx;
                out[(y * out_w + x) * 3 + c] = (top + (bot - top) * fy).round().clamp(0.0, 255.0) as u8;
            }
        }
    }
    Ok((out, out_w, out_h))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detect_rotated_card_and_expand_margin() {
        let w = 240usize;
        let h = 240usize;
        let mut img = vec![240u8; w * h * 3]; // bright platen
        let angle = 6.0f64.to_radians();
        let (ca, sa) = (angle.cos(), angle.sin());
        for y in 0..h {
            for x in 0..w {
                let dx = x as f64 - 120.0;
                let dy = y as f64 - 120.0;
                let rx = dx * ca + dy * sa;
                let ry = -dx * sa + dy * ca;
                if rx.abs() <= 55.0 && ry.abs() <= 40.0 {
                    let idx = (y * w + x) * 3;
                    img[idx] = 40;
                    img[idx + 1] = 80;
                    img[idx + 2] = 160;
                }
            }
        }
        let detected = detect_document_rgb8(&img, w, h).expect("should detect card");
        assert!((detected.angle_deg - 6.0).abs() < 2.0, "angle={}", detected.angle_deg);
        let expanded = expand_border_with_margin(detected.corners, w as f64, h as f64, 150.0, 150.0, 3.0);
        assert!((expanded.actual_margin_mm - 3.0).abs() < 0.05);
        let (deskewed, dw, dh) = deskew_quad_rgb8(&img, w, h, expanded.quad).unwrap();
        assert!(dw > 100 && dh > 70 && deskewed.len() == dw * dh * 3);
    }
}
