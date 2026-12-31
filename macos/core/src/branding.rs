//! Branding, 11-flower rotation, exact 5-format order, and reflective-only preset sanitization.

pub const PRODUCT_NAME: &str = "MISAKA Scan";
pub const MAINTAINER: &str = "KamiyaShizumi (aka MisakaChey)";
pub const SPLASH_WORDMARK: &str = "MISAKA";
pub const SPLASH_FOOTER: &str = "Edited 2026, MISAKACHEY.";
pub const STARTUP_SPLASH_MS: u32 = 450;
pub const MAX_MARQUEES: usize = 64;
pub const BED_WIDTH_INCHES: f64 = 8.5;
pub const BED_HEIGHT_INCHES: f64 = 11.7;
pub const MIN_DPI: u32 = 50;
pub const MAX_DPI: u32 = 6400;
pub const MIN_MARGIN_MM: f64 = 1.0;
pub const MAX_MARGIN_MM: f64 = 30.0;
pub const DEFAULT_MARGIN_MM: f64 = 3.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FlowerTheme {
    pub index: u32,
    pub slug: &'static str,
    pub name_zh: &'static str,
    pub name_en: &'static str,
}

/// Approved 11 flower themes in exact MISAKA Scan 0.8.3+ rotation order.
pub const FLOWER_THEMES: [FlowerTheme; 11] = [
    FlowerTheme { index: 0, slug: "01-rose", name_zh: "玫瑰", name_en: "Rose" },
    FlowerTheme { index: 1, slug: "02-lily", name_zh: "百合", name_en: "Lily" },
    FlowerTheme { index: 2, slug: "03-tulip", name_zh: "郁金香", name_en: "Tulip" },
    FlowerTheme { index: 3, slug: "04-sunflower", name_zh: "向日葵", name_en: "Sunflower" },
    FlowerTheme { index: 4, slug: "05-hydrangea", name_zh: "绣球", name_en: "Hydrangea" },
    FlowerTheme { index: 5, slug: "06-orchid", name_zh: "蝴蝶兰", name_en: "Orchid" },
    FlowerTheme { index: 6, slug: "07-lotus", name_zh: "荷花", name_en: "Lotus" },
    FlowerTheme { index: 7, slug: "08-poppy", name_zh: "虞美人", name_en: "Poppy" },
    FlowerTheme { index: 8, slug: "09-dahlia", name_zh: "大丽花", name_en: "Dahlia" },
    FlowerTheme { index: 9, slug: "10-lily-of-the-valley", name_zh: "铃兰", name_en: "Lily of the Valley" },
    FlowerTheme { index: 10, slug: "11-cherry-blossom", name_zh: "樱花", name_en: "Cherry Blossom" },
];

/// Given stored `NextFlower` counter, returns `(selected_index, next_stored_index)`.
pub fn advance_flower_index(stored: u32) -> (u32, u32) {
    let selected = stored % (FLOWER_THEMES.len() as u32);
    let next_stored = (selected + 1) % (FLOWER_THEMES.len() as u32);
    (selected, next_stored)
}

pub fn flower_theme(index: u32) -> FlowerTheme {
    FLOWER_THEMES[(index as usize) % FLOWER_THEMES.len()]
}

/// Exact MISAKA Scan 5-format order: TIFF, BITMAP, PNG, JPEG, PDF.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub enum SaveFormat {
    Tiff = 0,
    Bitmap = 1,
    Png = 2,
    Jpeg = 3,
    Pdf = 4,
}

impl SaveFormat {
    pub const ALL: [SaveFormat; 5] = [
        Self::Tiff,
        Self::Bitmap,
        Self::Png,
        Self::Jpeg,
        Self::Pdf,
    ];

    pub fn extension(self) -> &'static str {
        match self {
            Self::Tiff => "tif",
            Self::Bitmap => "bmp",
            Self::Png => "png",
            Self::Jpeg => "jpg",
            Self::Pdf => "pdf",
        }
    }

    pub fn display_name(self) -> &'static str {
        match self {
            Self::Tiff => "TIFF (*.tif)",
            Self::Bitmap => "BITMAP (*.bmp)",
            Self::Png => "PNG (*.png)",
            Self::Jpeg => "JPEG (*.jpg)",
            Self::Pdf => "PDF (*.pdf)",
        }
    }

    /// Maps legacy or retired formats (`Epmtf`, `Eppij`, `Eppit`, unknown) back to `TIFF`.
    pub fn normalize_legacy(code: &str) -> Self {
        match code.trim().to_ascii_lowercase().as_str() {
            "tif" | "tiff" | "eptif" => Self::Tiff,
            "bmp" | "bitmap" | "epbmp" => Self::Bitmap,
            "png" | "eppng" => Self::Png,
            "jpg" | "jpeg" | "epjpg" => Self::Jpeg,
            "pdf" | "eppdf" => Self::Pdf,
            // Retired: Multi-TIFF, PIM JPEG, PIM TIFF, or unknown -> fall back to TIFF.
            _ => Self::Tiff,
        }
    }
}

/// Legacy TIFF compression fallback (JPEG7 -> Uncompressed 1).
pub fn sanitize_tiff_compression(raw_tag: u16) -> u16 {
    match raw_tag {
        1 => 1, // Uncompressed
        4 => 4, // CCITT Group 4 (1-bit bilevel)
        5 => 5, // LZW (lossless)
        8 => 8, // Deflate (lossless)
        // Retired JPEG7 (7) or any lossy/unknown -> Uncompressed (1).
        _ => 1,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub enum DocumentType {
    Reflective = 0,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub enum ScanSource {
    Flatbed = 0,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ScanRectInches {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ReflectiveConfig {
    pub document_type: DocumentType,
    pub source: ScanSource,
    pub dpi: u32,
    pub format: SaveFormat,
    pub tiff_compression_tag: u16,
    pub margin_mm: f64,
    pub region: ScanRectInches,
    pub was_sanitized: bool,
}

impl ReflectiveConfig {
    /// Sanitizes any incoming/legacy preset (including film/TPU source codes) to flatbed reflective.
    pub fn sanitize_legacy(
        legacy_source_code: i32,
        legacy_document_type: i32,
        dpi: u32,
        legacy_format: &str,
        legacy_tiff_compression: u16,
        margin_mm: f64,
        region: ScanRectInches,
    ) -> Self {
        let mut sanitized = legacy_source_code != 0 || legacy_document_type != 0;
        let clamped_dpi = dpi.clamp(MIN_DPI, MAX_DPI);
        if clamped_dpi != dpi {
            sanitized = true;
        }
        let format = SaveFormat::normalize_legacy(legacy_format);
        let tiff_compression_tag = sanitize_tiff_compression(legacy_tiff_compression);
        if tiff_compression_tag != legacy_tiff_compression {
            sanitized = true;
        }
        let clamped_margin = if margin_mm.is_finite() {
            margin_mm.clamp(MIN_MARGIN_MM, MAX_MARGIN_MM)
        } else {
            DEFAULT_MARGIN_MM
        };
        if (clamped_margin - margin_mm).abs() > 1e-9 {
            sanitized = true;
        }
        let x = region.x.clamp(0.0, BED_WIDTH_INCHES - 0.05);
        let y = region.y.clamp(0.0, BED_HEIGHT_INCHES - 0.05);
        let w = region.width.clamp(0.05, BED_WIDTH_INCHES - x);
        let h = region.height.clamp(0.05, BED_HEIGHT_INCHES - y);
        if (x - region.x).abs() > 1e-9
            || (y - region.y).abs() > 1e-9
            || (w - region.width).abs() > 1e-9
            || (h - region.height).abs() > 1e-9
        {
            sanitized = true;
        }
        Self {
            document_type: DocumentType::Reflective,
            source: ScanSource::Flatbed,
            dpi: clamped_dpi,
            format,
            tiff_compression_tag,
            margin_mm: clamped_margin,
            region: ScanRectInches { x, y, width: w, height: h },
            was_sanitized: sanitized,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flower_rotation_wraps_mod_11() {
        assert_eq!(advance_flower_index(0), (0, 1));
        assert_eq!(advance_flower_index(10), (10, 0));
        assert_eq!(advance_flower_index(11), (0, 1));
        assert_eq!(flower_theme(0).slug, "01-rose");
        assert_eq!(flower_theme(10).slug, "11-cherry-blossom");
    }

    #[test]
    fn format_order_and_legacy_fallback() {
        let names: Vec<&str> = SaveFormat::ALL.iter().map(|f| f.extension()).collect();
        assert_eq!(names, vec!["tif", "bmp", "png", "jpg", "pdf"]);
        assert_eq!(SaveFormat::normalize_legacy("Epmtf"), SaveFormat::Tiff);
        assert_eq!(SaveFormat::normalize_legacy("eppimt"), SaveFormat::Tiff);
        assert_eq!(SaveFormat::normalize_legacy("EpPng"), SaveFormat::Png);
        assert_eq!(sanitize_tiff_compression(7), 1); // JPEG7 -> Uncompressed
        assert_eq!(sanitize_tiff_compression(5), 5); // LZW kept
    }

    #[test]
    fn reflective_preset_sanitizes_film_source() {
        let cfg = ReflectiveConfig::sanitize_legacy(
            1, // TPU / transparency
            2, // film negative
            9999,
            "Eppij",
            7,
            0.2,
            ScanRectInches { x: -1.0, y: 0.0, width: 12.0, height: 15.0 },
        );
        assert_eq!(cfg.source, ScanSource::Flatbed);
        assert_eq!(cfg.document_type, DocumentType::Reflective);
        assert_eq!(cfg.dpi, 6400);
        assert_eq!(cfg.format, SaveFormat::Tiff);
        assert_eq!(cfg.tiff_compression_tag, 1);
        assert!((cfg.margin_mm - 1.0).abs() < 1e-9);
        assert_eq!(cfg.region.x, 0.0);
        assert!((cfg.region.width - BED_WIDTH_INCHES).abs() < 1e-9);
        assert!((cfg.region.height - BED_HEIGHT_INCHES).abs() < 1e-9);
        assert!(cfg.was_sanitized);
    }
}
