//! Extra-Exposure tiling, normalized cross-correlation overlap alignment, MST registration,
//! and multi-mode blending (port of `scripts/scan_mosaic.py` and `extra_exposure.py`).

use crate::branding::{BED_HEIGHT_INCHES, BED_WIDTH_INCHES, ScanRectInches};

pub const MIN_TILES: usize = 2;
pub const MAX_TILES: usize = 128;
pub const DEFAULT_SEARCH_RADIUS: i32 = 12;
pub const MIN_NCC_PEAK: f64 = 0.75;
pub const MIN_NCC_SEPARATION: f64 = 0.004;

/// Original Epson Scan 3.9.2.4 single-pass dimension limit.
pub fn epson_scan_size_limit(bit_depth: u16, rotated: bool) -> (u32, u32) {
    let (w, h) = if bit_depth == 48 {
        (10_500u32, 30_000u32)
    } else {
        (21_000u32, 30_000u32)
    };
    if rotated { (h, w) } else { (w, h) }
}

#[derive(Clone, Debug, PartialEq)]
pub struct TilePlan {
    pub index: usize,
    pub row: usize,
    pub col: usize,
    pub rect_inches: ScanRectInches,
    pub capture_dpi: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BlendMode {
    Linear,
    Midpoint,
    HigherDpi,
}

#[derive(Clone, Debug, PartialEq)]
pub struct AlignmentResult {
    pub dx: i32,
    pub dy: i32,
    pub peak_ncc: f64,
    pub runner_up_ncc: f64,
    pub accepted: bool,
}

/// Evenly distributes intervals so the final tile is never a tiny sliver.
pub fn capture_intervals(total_in: f64, max_tile_in: f64, overlap_in: f64) -> Vec<(f64, f64)> {
    if total_in <= max_tile_in {
        return vec![(0.0, total_in)];
    }
    let step_max = (max_tile_in - overlap_in).max(0.05);
    let count = ((total_in - overlap_in) / step_max).ceil().max(2.0) as usize;
    let span = ((total_in + overlap_in * (count - 1) as f64) / count as f64).min(total_in);
    let step = (total_in - span) / (count - 1) as f64;
    (0..count)
        .map(|i| {
            let start = (i as f64 * step).max(0.0);
            let end = if i + 1 == count { total_in } else { (start + span).min(total_in) };
            (start, end)
        })
        .collect()
}

pub fn plan_tiles(
    region: &ScanRectInches,
    dpi: u32,
    overlap_inches: f64,
    max_tile_pixels: u64,
) -> Result<Vec<TilePlan>, String> {
    if region.width <= 0.0 || region.height <= 0.0 {
        return Err("region dimensions must be positive".into());
    }
    if dpi == 0 {
        return Err("dpi must be positive".into());
    }
    let x0 = region.x.clamp(0.0, BED_WIDTH_INCHES);
    let y0 = region.y.clamp(0.0, BED_HEIGHT_INCHES);
    let w = region.width.min(BED_WIDTH_INCHES - x0);
    let h = region.height.min(BED_HEIGHT_INCHES - y0);
    let max_side_in = ((max_tile_pixels as f64).sqrt() / dpi as f64).max(0.25);
    let xs = capture_intervals(w, max_side_in, overlap_inches.max(0.05));
    let ys = capture_intervals(h, max_side_in, overlap_inches.max(0.05));
    let mut tiles = Vec::with_capacity(xs.len() * ys.len());
    for (row, &(ry0, ry1)) in ys.iter().enumerate() {
        for (col, &(rx0, rx1)) in xs.iter().enumerate() {
            tiles.push(TilePlan {
                index: tiles.len(),
                row,
                col,
                rect_inches: ScanRectInches {
                    x: x0 + rx0,
                    y: y0 + ry0,
                    width: rx1 - rx0,
                    height: ry1 - ry0,
                },
                capture_dpi: dpi,
            });
        }
    }
    if tiles.len() > MAX_TILES {
        return Err(format!("tile count {} exceeds limit {MAX_TILES}", tiles.len()));
    }
    Ok(tiles)
}

#[derive(Clone, Debug)]
pub struct TileImage {
    pub width: usize,
    pub height: usize,
    pub rgb8: Vec<u8>,
    pub capture_dpi: u32,
}

#[inline]
fn luminance(rgb: &[u8], idx: usize) -> f64 {
    0.299 * rgb[idx] as f64 + 0.587 * rgb[idx + 1] as f64 + 0.114 * rgb[idx + 2] as f64
}

fn precompute_luminance(tile: &TileImage) -> Vec<f64> {
    let count = tile.width * tile.height;
    let mut out = Vec::with_capacity(count);
    for i in 0..count {
        out.push(luminance(&tile.rgb8, i * 3));
    }
    out
}

/// Computes normalized cross-correlation offset `(dx, dy)` between reference tile `a` and moving tile `b`
/// around an expected relative placement `(expected_x, expected_y)`.
pub fn aligned_offset(
    a: &TileImage,
    b: &TileImage,
    expected_x: i32,
    expected_y: i32,
    search: i32,
) -> AlignmentResult {
    let lum_a = precompute_luminance(a);
    let lum_b = precompute_luminance(b);

    let mut best_ncc = f64::NEG_INFINITY;
    let mut best_dx = 0i32;
    let mut best_dy = 0i32;
    let mut scores = Vec::with_capacity(((search * 2 + 1) as usize).pow(2));

    for dy in -search..=search {
        for dx in -search..=search {
            let ox = expected_x + dx;
            let oy = expected_y + dy;
            let x0 = ox.max(0) as usize;
            let y0 = oy.max(0) as usize;
            let x1 = (ox + b.width as i32).min(a.width as i32).max(0) as usize;
            let y1 = (oy + b.height as i32).min(a.height as i32).max(0) as usize;
            if x1 <= x0 + 8 || y1 <= y0 + 8 {
                continue;
            }
            let step_x = ((x1 - x0) / 64).max(1);
            let step_y = ((y1 - y0) / 64).max(1);
            let mut sum_a = 0.0;
            let mut sum_b = 0.0;
            let mut n = 0.0;
            let mut y = y0;
            while y < y1 {
                let by = (y as i32 - oy) as usize;
                let a_row = y * a.width;
                let b_row = by * b.width;
                let mut x = x0;
                while x < x1 {
                    let bx = (x as i32 - ox) as usize;
                    sum_a += lum_a[a_row + x];
                    sum_b += lum_b[b_row + bx];
                    n += 1.0;
                    x += step_x;
                }
                y += step_y;
            }
            if n < 16.0 {
                continue;
            }
            let mean_a = sum_a / n;
            let mean_b = sum_b / n;
            let mut num = 0.0;
            let mut da2 = 0.0;
            let mut db2 = 0.0;
            let mut y = y0;
            while y < y1 {
                let by = (y as i32 - oy) as usize;
                let a_row = y * a.width;
                let b_row = by * b.width;
                let mut x = x0;
                while x < x1 {
                    let bx = (x as i32 - ox) as usize;
                    let va = lum_a[a_row + x] - mean_a;
                    let vb = lum_b[b_row + bx] - mean_b;
                    num += va * vb;
                    da2 += va * va;
                    db2 += vb * vb;
                    x += step_x;
                }
                y += step_y;
            }
            let denom = (da2 * db2).sqrt();
            if denom < 3.0 * n.sqrt() {
                continue;
            }
            let ncc = num / denom;
            scores.push((dx, dy, ncc));
            if ncc > best_ncc {
                best_ncc = ncc;
                best_dx = dx;
                best_dy = dy;
            }
        }
    }

    let runner_up = scores
        .iter()
        .filter(|(dx, dy, _)| (dx - best_dx).abs() > 2 || (dy - best_dy).abs() > 2)
        .map(|(_, _, s)| *s)
        .fold(f64::NEG_INFINITY, f64::max);

    let accepted = best_ncc.is_finite()
        && best_ncc >= MIN_NCC_PEAK
        && (!runner_up.is_finite() || (best_ncc - runner_up) >= MIN_NCC_SEPARATION);

    AlignmentResult {
        dx: best_dx,
        dy: best_dy,
        peak_ncc: if best_ncc.is_finite() { best_ncc } else { 0.0 },
        runner_up_ncc: if runner_up.is_finite() { runner_up } else { 0.0 },
        accepted,
    }
}

/// Registers a grid of tiles into global `(x, y)` coordinates using maximum-NCC
/// Prim spanning-tree traversal across 4-connected neighbors (mirrors `scan_mosaic.py`).
pub fn register_grid(
    tiles: &[TileImage],
    expected_positions: &[(i32, i32)],
    grid_coords: &[(usize, usize)],
    search: i32,
) -> Result<Vec<(i32, i32)>, String> {
    let n = tiles.len();
    if n == 0 || expected_positions.len() != n || grid_coords.len() != n {
        return Err("register_grid input length mismatch".into());
    }
    let mut edges: Vec<(f64, usize, usize, i32, i32)> = Vec::new();
    for i in 0..n {
        for j in (i + 1)..n {
            let dr = grid_coords[i].0.abs_diff(grid_coords[j].0);
            let dc = grid_coords[i].1.abs_diff(grid_coords[j].1);
            if dr + dc == 1 {
                let ex = expected_positions[j].0 - expected_positions[i].0;
                let ey = expected_positions[j].1 - expected_positions[i].1;
                let aln = aligned_offset(&tiles[i], &tiles[j], ex, ey, search);
                if aln.accepted {
                    edges.push((aln.peak_ncc, i, j, ex + aln.dx, ey + aln.dy));
                }
            }
        }
    }
    let mut placed = vec![false; n];
    let mut resolved = expected_positions.to_vec();
    placed[0] = true;
    for _ in 1..n {
        let mut best: Option<(f64, usize, i32, i32)> = None;
        for &(score, u, v, rx, ry) in &edges {
            if placed[u] && !placed[v] {
                let px = resolved[u].0 + rx;
                let py = resolved[u].1 + ry;
                if best.map_or(true, |(bs, _, _, _)| score > bs) {
                    best = Some((score, v, px, py));
                }
            } else if placed[v] && !placed[u] {
                let px = resolved[v].0 - rx;
                let py = resolved[v].1 - ry;
                if best.map_or(true, |(bs, _, _, _)| score > bs) {
                    best = Some((score, u, px, py));
                }
            }
        }
        if let Some((_, idx, px, py)) = best {
            placed[idx] = true;
            resolved[idx] = (px, py);
        } else {
            return Err("disconnected tile graph during MST registration".into());
        }
    }
    let min_x = resolved.iter().map(|p| p.0).min().unwrap();
    let min_y = resolved.iter().map(|p| p.1).min().unwrap();
    for p in &mut resolved {
        p.0 -= min_x;
        p.1 -= min_y;
    }
    Ok(resolved)
}

/// Blends placed RGB8 tiles into a single canvas according to `BlendMode`.
pub fn blend_tiles(
    tiles: &[TileImage],
    positions: &[(i32, i32)],
    mode: BlendMode,
) -> Result<(Vec<u8>, usize, usize), String> {
    if tiles.is_empty() || tiles.len() != positions.len() {
        return Err("tiles and positions length mismatch".into());
    }
    let min_x = positions.iter().map(|p| p.0).min().unwrap();
    let min_y = positions.iter().map(|p| p.1).min().unwrap();
    let max_x = tiles
        .iter()
        .zip(positions)
        .map(|(t, p)| p.0 + t.width as i32)
        .max()
        .unwrap();
    let max_y = tiles
        .iter()
        .zip(positions)
        .map(|(t, p)| p.1 + t.height as i32)
        .max()
        .unwrap();
    let cw = (max_x - min_x) as usize;
    let ch = (max_y - min_y) as usize;

    let mut acc = vec![0f32; cw * ch * 3];
    let mut wsum = vec![0f32; cw * ch];
    let mut best_dpi = vec![0u32; cw * ch];
    let mut best_dist = vec![-1.0f32; cw * ch];

    for (tile, &(px, py)) in tiles.iter().zip(positions) {
        let ox = (px - min_x) as usize;
        let oy = (py - min_y) as usize;
        for y in 0..tile.height {
            let cy = oy + y;
            let dy = (y + 1).min(tile.height - y) as f32;
            for x in 0..tile.width {
                let cx = ox + x;
                let dx = (x + 1).min(tile.width - x) as f32;
                let dist = dx.min(dy);
                let ti = (y * tile.width + x) * 3;
                let ci = cy * cw + cx;
                match mode {
                    BlendMode::Linear => {
                        let w = dist.max(1.0);
                        acc[ci * 3] += tile.rgb8[ti] as f32 * w;
                        acc[ci * 3 + 1] += tile.rgb8[ti + 1] as f32 * w;
                        acc[ci * 3 + 2] += tile.rgb8[ti + 2] as f32 * w;
                        wsum[ci] += w;
                    }
                    BlendMode::Midpoint => {
                        if dist > best_dist[ci] {
                            best_dist[ci] = dist;
                            acc[ci * 3] = tile.rgb8[ti] as f32;
                            acc[ci * 3 + 1] = tile.rgb8[ti + 1] as f32;
                            acc[ci * 3 + 2] = tile.rgb8[ti + 2] as f32;
                            wsum[ci] = 1.0;
                        }
                    }
                    BlendMode::HigherDpi => {
                        if tile.capture_dpi > best_dpi[ci]
                            || (tile.capture_dpi == best_dpi[ci] && dist > best_dist[ci])
                        {
                            best_dpi[ci] = tile.capture_dpi;
                            best_dist[ci] = dist;
                            acc[ci * 3] = tile.rgb8[ti] as f32;
                            acc[ci * 3 + 1] = tile.rgb8[ti + 1] as f32;
                            acc[ci * 3 + 2] = tile.rgb8[ti + 2] as f32;
                            wsum[ci] = 1.0;
                        }
                    }
                }
            }
        }
    }

    let mut out = vec![0u8; cw * ch * 3];
    for i in 0..(cw * ch) {
        if wsum[i] <= 0.0 {
            return Err("uncovered pixel detected in stitched mosaic".into());
        }
        let inv = 1.0 / wsum[i];
        out[i * 3] = (acc[i * 3] * inv).round().clamp(0.0, 255.0) as u8;
        out[i * 3 + 1] = (acc[i * 3 + 1] * inv).round().clamp(0.0, 255.0) as u8;
        out[i * 3 + 2] = (acc[i * 3 + 2] * inv).round().clamp(0.0, 255.0) as u8;
    }
    Ok((out, cw, ch))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn size_limits_match_epson_scan() {
        assert_eq!(epson_scan_size_limit(48, false), (10_500, 30_000));
        assert_eq!(epson_scan_size_limit(48, true), (30_000, 10_500));
        assert_eq!(epson_scan_size_limit(24, false), (21_000, 30_000));
    }

    #[test]
    fn ncc_aligns_shifted_tiles() {
        let fw = 180usize;
        let fh = 120usize;
        let mut full = vec![0u8; fw * fh * 3];
        for y in 0..fh {
            for x in 0..fw {
                let idx = (y * fw + x) * 3;
                full[idx] = ((x * 7 + y * 3) ^ ((x * y) >> 3)) as u8;
                full[idx + 1] = ((x * 5 + y * 11) ^ (x >> 1)) as u8;
                full[idx + 2] = ((x * 13 + y * 2) ^ (y >> 1)) as u8;
            }
        }
        let crop = |x0: usize, y0: usize, w: usize, h: usize| -> TileImage {
            let mut buf = Vec::with_capacity(w * h * 3);
            for y in y0..y0 + h {
                buf.extend_from_slice(&full[(y * fw + x0) * 3..(y * fw + x0 + w) * 3]);
            }
            TileImage { width: w, height: h, rgb8: buf, capture_dpi: 300 }
        };
        let t0 = crop(0, 0, 110, 100);
        let t1 = crop(70, 4, 110, 100); // true offset (70, 4)
        let aln = aligned_offset(&t0, &t1, 68, 0, 8);
        assert!(aln.accepted, "alignment failed: {aln:?}");
        assert_eq!(aln.dx, 2);
        assert_eq!(aln.dy, 4);
        // Full horizontal blend test with vertically aligned tiles (no corner gaps)
        let b0 = crop(0, 0, 110, 100);
        let b1 = crop(70, 0, 110, 100);
        let (stitched, sw, sh) = blend_tiles(&[b0, b1], &[(0, 0), (70, 0)], BlendMode::Linear).unwrap();
        assert_eq!((sw, sh), (180, 100));
        assert_eq!(stitched.len(), sw * sh * 3);
    }

    #[test]
    fn register_grid_mst_2x2_recovers_offsets() {
        let fw = 200usize;
        let fh = 200usize;
        let mut full = vec![0u8; fw * fh * 3];
        for y in 0..fh {
            for x in 0..fw {
                let idx = (y * fw + x) * 3;
                full[idx] = ((x * 7 + y * 13) ^ ((x * y) >> 3)) as u8;
                full[idx + 1] = ((x * 11 + y * 5) ^ (x >> 1)) as u8;
                full[idx + 2] = ((x * 3 + y * 17) ^ (y >> 1)) as u8;
            }
        }
        let crop = |x0: usize, y0: usize, w: usize, h: usize| -> TileImage {
            let mut buf = Vec::with_capacity(w * h * 3);
            for y in y0..y0 + h {
                buf.extend_from_slice(&full[(y * fw + x0) * 3..(y * fw + x0 + w) * 3]);
            }
            TileImage { width: w, height: h, rgb8: buf, capture_dpi: 300 }
        };
        let tiles = vec![
            crop(0, 0, 120, 120),
            crop(80, 0, 120, 120),
            crop(0, 80, 120, 120),
            crop(80, 80, 120, 120),
        ];
        let expected = vec![(0, 0), (78, 1), (1, 79), (79, 82)];
        let coords = vec![(0, 0), (0, 1), (1, 0), (1, 1)];
        let solved = register_grid(&tiles, &expected, &coords, 6).unwrap();
        assert_eq!(solved, vec![(0, 0), (80, 0), (0, 80), (80, 80)]);
    }
}
