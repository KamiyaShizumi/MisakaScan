//! Deterministic Virtual Epson V550 Photo flatbed scanner for offline macOS & Windows verification.
//!
//! Generates realistic progressive bands containing a bright platen and a slightly rotated
//! high-contrast photo card so progressive rendering, auto-crop, deskew, margin expansion,
//! and cancellation/error-recovery can be exercised end-to-end without physical hardware.

use crate::branding::{BED_HEIGHT_INCHES, BED_WIDTH_INCHES};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub enum VirtualPixelFormat {
    Gray1 = 0,
    Gray8 = 1,
    Gray16 = 2,
    Rgb8 = 3,
    Rgb16 = 4,
}

impl VirtualPixelFormat {
    pub fn row_bytes(self, width: u32) -> usize {
        match self {
            Self::Gray1 => ((width as usize) + 7) / 8,
            Self::Gray8 => width as usize,
            Self::Gray16 => (width as usize) * 2,
            Self::Rgb8 => (width as usize) * 3,
            Self::Rgb16 => (width as usize) * 6,
        }
    }
}

#[derive(Clone, Debug)]
pub struct VirtualScanConfig {
    pub width: u32,
    pub height: u32,
    pub dpi: u32,
    pub band_rows: u32,
    pub format: VirtualPixelFormat,
    /// If `Some(n)`, injects a simulated device error on band index `n` (0-based).
    pub inject_fault_at_band: Option<u32>,
}

pub struct VirtualV550Scanner {
    config: VirtualScanConfig,
    current_row: u32,
    band_index: u32,
    cancelled: bool,
    cx: f64,
    cy: f64,
    half_w: f64,
    half_h: f64,
    ca: f64,
    sa: f64,
}

impl VirtualV550Scanner {
    pub fn new(config: VirtualScanConfig) -> Result<Self, String> {
        if config.width == 0 || config.height == 0 {
            return Err("virtual scan dimensions must be positive".into());
        }
        if config.dpi < 50 || config.dpi > 6400 {
            return Err("dpi must be in 50..=6400".into());
        }
        let max_w = (BED_WIDTH_INCHES * config.dpi as f64).ceil() as u32 + 8;
        let max_h = (BED_HEIGHT_INCHES * config.dpi as f64).ceil() as u32 + 8;
        if config.width > max_w || config.height > max_h {
            return Err("virtual scan region exceeds 8.5 x 11.7 in flatbed".into());
        }
        let w = config.width as f64;
        let h = config.height as f64;
        let ang = 3.5f64.to_radians();
        Ok(Self {
            config: VirtualScanConfig {
                band_rows: config.band_rows.max(1),
                ..config
            },
            current_row: 0,
            band_index: 0,
            cancelled: false,
            cx: w * 0.5,
            cy: h * 0.48,
            half_w: w * 0.28,
            half_h: h * 0.22,
            ca: ang.cos(),
            sa: ang.sin(),
        })
    }

    pub fn cancel(&mut self) {
        self.cancelled = true;
    }

    pub fn row_bytes(&self) -> usize {
        self.config.format.row_bytes(self.config.width)
    }

    /// Synthesizes one RGB pixel on the virtual flatbed scene (slightly rotated photo card on neutral white lid).
    /// Rotation is performed in isotropic pixel space so all 4 corners remain strictly orthogonal (90°)
    /// across every flatbed aspect ratio and DPI tier (`240x300`, `638x878`, `1275x1755`, `2550x3510`).
    fn sample_scene_rgb(&self, x: u32, y: u32) -> [u8; 3] {
        let dx = (x as f64 + 0.5) - self.cx;
        let dy = (y as f64 + 0.5) - self.cy;
        let rx = dx * self.ca + dy * self.sa;
        let ry = -dx * self.sa + dy * self.ca;
        let half_w = self.half_w;
        let half_h = self.half_h;

        if rx.abs() <= half_w && ry.abs() <= half_h {
            // Subtle crisp paper-edge shadow so downscaled borders keep high contrast on all 4 sides.
            if rx.abs() > half_w * 0.965 || ry.abs() > half_h * 0.965 {
                return [186, 190, 198];
            }
            // Inner white mat border.
            if rx.abs() > half_w * 0.92 || ry.abs() > half_h * 0.92 {
                return [248, 248, 250];
            }
            // Smooth photo gradient inside the mat.
            let tx = (rx + half_w) / (half_w * 2.0);
            let ty = (ry + half_h) / (half_h * 2.0);
            let r = (28.0 + 180.0 * tx * (1.0 - ty * 0.45)).round() as u8;
            let g = (48.0 + 145.0 * ty).round() as u8;
            let b = (115.0 + 120.0 * (1.0 - tx * 0.6)).round() as u8;
            return [r, g, b];
        }

        // Light neutral flatbed lid with tiny natural variation
        let grain = (((x.wrapping_mul(17) ^ y.wrapping_mul(31)) & 3) as u8).saturating_sub(1);
        let base = 240u8.saturating_add(grain);
        [base, base, base.saturating_add(1)]
    }

    /// Returns `Ok(Some((y_start, rows, data)))`, `Ok(None)` when finished, or `Err` on fault/cancel.
    pub fn next_band(&mut self) -> Result<Option<(u32, u32, Vec<u8>)>, String> {
        if self.cancelled {
            return Err("scan cancelled".into());
        }
        if self.current_row >= self.config.height {
            return Ok(None);
        }
        if self.config.inject_fault_at_band == Some(self.band_index) {
            return Err(format!("injected device error at band {}", self.band_index));
        }

        let y_start = self.current_row;
        let rows = self.config.band_rows.min(self.config.height - y_start);
        let w = self.config.width;
        let rb = self.row_bytes();
        let mut buf = vec![0u8; rb * rows as usize];

        for dy in 0..rows {
            let y = y_start + dy;
            let row = &mut buf[(dy as usize) * rb..((dy as usize) + 1) * rb];
            match self.config.format {
                VirtualPixelFormat::Gray1 => {
                    for x in 0..w {
                        let [r, g, b] = self.sample_scene_rgb(x, y);
                        let lum = (r as u32 * 77 + g as u32 * 150 + b as u32 * 29) >> 8;
                        if lum >= 160 {
                            row[(x / 8) as usize] |= 0x80 >> (x & 7);
                        }
                    }
                }
                VirtualPixelFormat::Gray8 => {
                    for x in 0..w {
                        let [r, g, b] = self.sample_scene_rgb(x, y);
                        row[x as usize] = ((r as u32 * 77 + g as u32 * 150 + b as u32 * 29) >> 8) as u8;
                    }
                }
                VirtualPixelFormat::Gray16 => {
                    for x in 0..w {
                        let [r, g, b] = self.sample_scene_rgb(x, y);
                        let lum8 = ((r as u32 * 77 + g as u32 * 150 + b as u32 * 29) >> 8) as u16;
                        let lum16 = lum8 * 257;
                        let le = lum16.to_le_bytes();
                        row[x as usize * 2] = le[0];
                        row[x as usize * 2 + 1] = le[1];
                    }
                }
                VirtualPixelFormat::Rgb8 => {
                    for x in 0..w {
                        let rgb = self.sample_scene_rgb(x, y);
                        let i = x as usize * 3;
                        row[i] = rgb[0];
                        row[i + 1] = rgb[1];
                        row[i + 2] = rgb[2];
                    }
                }
                VirtualPixelFormat::Rgb16 => {
                    for x in 0..w {
                        let [r, g, b] = self.sample_scene_rgb(x, y);
                        let i = x as usize * 6;
                        let r16 = (r as u16 * 257).to_le_bytes();
                        let g16 = (g as u16 * 257).to_le_bytes();
                        let b16 = (b as u16 * 257).to_le_bytes();
                        row[i..i + 2].copy_from_slice(&r16);
                        row[i + 2..i + 4].copy_from_slice(&g16);
                        row[i + 4..i + 6].copy_from_slice(&b16);
                    }
                }
            }
        }

        self.current_row += rows;
        self.band_index += 1;
        Ok(Some((y_start, rows, buf)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::preview_bounds::{deskew_quad_rgb8, detect_document_rgb8, expand_border_with_margin};

    #[test]
    fn virtual_scanner_generates_detectable_card_and_faults() {
        let mut s = VirtualV550Scanner::new(VirtualScanConfig {
            width: 240,
            height: 300,
            dpi: 100,
            band_rows: 32,
            format: VirtualPixelFormat::Rgb8,
            inject_fault_at_band: None,
        })
        .unwrap();
        let mut full = Vec::new();
        while let Some((_, _, band)) = s.next_band().unwrap() {
            full.extend_from_slice(&band);
        }
        assert_eq!(full.len(), 240 * 300 * 3);
        let quad = detect_document_rgb8(&full, 240, 300).expect("detect virtual card");
        assert!((quad.angle_deg - 3.5).abs() < 1.5, "angle={}", quad.angle_deg);
        assert!(quad.border_contrast >= 20.0, "contrast={}", quad.border_contrast);

        let mut sf = VirtualV550Scanner::new(VirtualScanConfig {
            width: 64,
            height: 64,
            dpi: 100,
            band_rows: 16,
            format: VirtualPixelFormat::Rgb8,
            inject_fault_at_band: Some(1),
        })
        .unwrap();
        assert!(sf.next_band().unwrap().is_some());
        assert!(sf.next_band().is_err());
    }

    #[test]
    fn virtual_scanner_detects_border_at_full_bed_preview_1275x1755() {
        for (w, h, dpi) in [(240u32, 300u32, 100u32), (638, 878, 75), (1275, 1755, 150)] {
            let mut s = VirtualV550Scanner::new(VirtualScanConfig {
                width: w,
                height: h,
                dpi,
                band_rows: 64,
                format: VirtualPixelFormat::Rgb8,
                inject_fault_at_band: None,
            })
            .unwrap();
            let mut full = Vec::with_capacity((w as usize) * (h as usize) * 3);
            while let Some((_, _, band)) = s.next_band().unwrap() {
                full.extend_from_slice(&band);
            }
            let quad = detect_document_rgb8(&full, w as usize, h as usize)
                .unwrap_or_else(|| panic!("expected border detection at {w}x{h} @{dpi}"));
            assert!(
                (quad.angle_deg - 3.5).abs() < 1.5,
                "{w}x{h} @{dpi}: angle={}",
                quad.angle_deg
            );
            assert!(
                quad.border_contrast >= 20.0,
                "{w}x{h} @{dpi}: contrast={}",
                quad.border_contrast
            );
            let exp = expand_border_with_margin(
                quad.corners,
                w as f64,
                h as f64,
                dpi as f64,
                dpi as f64,
                3.0,
            );
            assert!((exp.actual_margin_mm - 3.0).abs() < 0.05);
            let (deskewed, dw, dh) =
                deskew_quad_rgb8(&full, w as usize, h as usize, exp.quad).unwrap();
            assert!(dw > w as usize / 3 && dh > h as usize / 4);
            assert_eq!(deskewed.len(), dw * dh * 3);
        }
    }
}
