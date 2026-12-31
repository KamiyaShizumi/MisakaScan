//! C99 FFI layer bridging `misaka-scan-core` to Swift (`MisakaScannerKit` on macOS Apple Silicon).

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int};
use std::ptr;
use std::slice;

use crate::bmp_writer::{BmpFormat, BmpOptions, StreamingBmpWriter};
use crate::branding::{
    advance_flower_index, flower_theme, sanitize_tiff_compression, ReflectiveConfig, SaveFormat,
    ScanRectInches, BED_HEIGHT_INCHES, BED_WIDTH_INCHES, FLOWER_THEMES,
};
use crate::checksum::Sha256;
use crate::mosaic::plan_tiles;
use crate::png_writer::{PngColorFormat, PngOptions, StreamingPngWriter};
use crate::preview_bounds::{
    deskew_quad_rgb8, detect_document_rgb8, expand_border_with_margin, Point2,
};
use crate::simulator::{VirtualPixelFormat, VirtualScanConfig, VirtualV550Scanner};
use crate::tiff_writer::{StreamingTiffWriter, TiffCompression, TiffOptions};
use crate::v550_protocol::{
    build_rtc_sync_payload, decode_boot_status, decode_ext_fault_65, extract_identity_ascii,
    validate_byo_firmware,
};

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MisakaStatus {
    Ok = 0,
    InvalidArg = 1,
    IoError = 2,
    AlreadyExists = 3,
    NotFound = 4,
    Cancelled = 5,
    InvalidFirmware = 6,
    InternalError = 7,
}

#[repr(C)]
pub struct MisakaFlowerInfo {
    pub index: u32,
    pub next_index: u32,
    pub slug: *mut c_char,
    pub name_zh: *mut c_char,
    pub name_en: *mut c_char,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct MisakaPoint2 {
    pub x: f64,
    pub y: f64,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct MisakaDetectedQuad {
    pub corners: [MisakaPoint2; 4],
    pub angle_deg: f64,
    pub fill_ratio: f64,
    pub border_contrast: f64,
    pub is_axis_aligned: c_int,
    pub found: c_int,
}

#[repr(C)]
pub struct MisakaFirmwareSummary {
    pub total_len: usize,
    pub payload_len: usize,
    pub magic_ok: c_int,
    pub matches_known_v550_hash: c_int,
    pub computed_checksum: u8,
    pub embedded_last_byte: u8,
    pub checksum_matches_file: c_int,
    pub sha256_hex: *mut c_char,
}

#[repr(C)]
pub struct MisakaV550BootStatus {
    pub raw_0: u8,
    pub raw_1: u8,
    pub firmware_loaded: c_int,
    pub busy: c_int,
    pub fatal_error: c_int,
    pub cancel_or_cover: c_int,
    pub mode_flag_08: c_int,
    pub option_attached: c_int,
    pub option_unit_code: u8,
}

#[repr(C)]
pub struct MisakaBandInfo {
    pub y_start: u32,
    pub rows: u32,
    pub byte_len: usize,
    pub finished: c_int,
}

pub struct MisakaPngWriter(StreamingPngWriter);
pub struct MisakaTiffWriter(StreamingTiffWriter);
pub struct MisakaBmpWriter(StreamingBmpWriter);
pub struct MisakaVirtualScanner(VirtualV550Scanner);

fn to_cstring(s: &str) -> *mut c_char {
    CString::new(s).map(|c| c.into_raw()).unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn misaka_core_version() -> *mut c_char {
    to_cstring(crate::CORE_VERSION)
}

#[no_mangle]
pub unsafe extern "C" fn misaka_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[no_mangle]
pub extern "C" fn misaka_flower_count() -> u32 {
    FLOWER_THEMES.len() as u32
}

#[no_mangle]
pub unsafe extern "C" fn misaka_flower_advance(
    stored_index: u32,
    out_info: *mut MisakaFlowerInfo,
) -> MisakaStatus {
    if out_info.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let (selected, next_index) = advance_flower_index(stored_index);
    let theme = flower_theme(selected);
    *out_info = MisakaFlowerInfo {
        index: selected,
        next_index,
        slug: to_cstring(theme.slug),
        name_zh: to_cstring(theme.name_zh),
        name_en: to_cstring(theme.name_en),
    };
    MisakaStatus::Ok
}

#[no_mangle]
pub unsafe extern "C" fn misaka_flower_info_free(info: *mut MisakaFlowerInfo) {
    if info.is_null() {
        return;
    }
    misaka_string_free((*info).slug);
    misaka_string_free((*info).name_zh);
    misaka_string_free((*info).name_en);
    (*info).slug = ptr::null_mut();
    (*info).name_zh = ptr::null_mut();
    (*info).name_en = ptr::null_mut();
}

#[no_mangle]
pub unsafe extern "C" fn misaka_normalize_legacy_format(code: *const c_char) -> c_int {
    if code.is_null() {
        return SaveFormat::Tiff as c_int;
    }
    match CStr::from_ptr(code).to_str() {
        Ok(s) => SaveFormat::normalize_legacy(s) as c_int,
        Err(_) => SaveFormat::Tiff as c_int,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_bytes_free(ptr: *mut u8, len: usize) {
    if !ptr.is_null() && len > 0 {
        drop(Box::from_raw(slice::from_raw_parts_mut(ptr, len)));
    }
}

#[no_mangle]
pub extern "C" fn misaka_sanitize_reflective_source(raw_source_code: c_int) -> c_int {
    let cfg = ReflectiveConfig::sanitize_legacy(
        raw_source_code,
        raw_source_code,
        300,
        "tif",
        1,
        3.0,
        ScanRectInches {
            x: 0.0,
            y: 0.0,
            width: BED_WIDTH_INCHES,
            height: BED_HEIGHT_INCHES,
        },
    );
    cfg.source as c_int
}

#[no_mangle]
pub extern "C" fn misaka_sanitize_tiff_compression(raw_tag: u16) -> u16 {
    sanitize_tiff_compression(raw_tag)
}

#[no_mangle]
pub extern "C" fn misaka_build_rtc_sync_payload(unix_seconds: i64, out_buf: *mut u8) -> MisakaStatus {
    if out_buf.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let payload = build_rtc_sync_payload(unix_seconds);
    unsafe {
        ptr::copy_nonoverlapping(payload.as_ptr(), out_buf, 6);
    }
    MisakaStatus::Ok
}

#[no_mangle]
pub unsafe extern "C" fn misaka_v550_decode_boot_status(
    s0: u8,
    s1: u8,
    out_status: *mut MisakaV550BootStatus,
) -> MisakaStatus {
    if out_status.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let d = decode_boot_status([s0, s1]);
    *out_status = MisakaV550BootStatus {
        raw_0: d.raw[0],
        raw_1: d.raw[1],
        firmware_loaded: d.firmware_loaded as c_int,
        busy: d.busy as c_int,
        fatal_error: d.fatal_error as c_int,
        cancel_or_cover: d.cancel_or_cover as c_int,
        mode_flag_08: d.mode_flag_08 as c_int,
        option_attached: d.option_attached as c_int,
        option_unit_code: d.option_unit_code,
    };
    MisakaStatus::Ok
}

#[no_mangle]
pub unsafe extern "C" fn misaka_v550_decode_ext_fault_65(
    raw: u8,
    out_is_fatal: *mut c_int,
) -> MisakaStatus {
    if out_is_fatal.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let f = decode_ext_fault_65(raw);
    *out_is_fatal = f.is_fatal as c_int;
    MisakaStatus::Ok
}

#[no_mangle]
pub unsafe extern "C" fn misaka_v550_extract_identity_ascii(
    raw_28: *const u8,
    len: usize,
    out_ascii: *mut *mut c_char,
) -> MisakaStatus {
    if raw_28.is_null() || out_ascii.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let slice = slice::from_raw_parts(raw_28, len);
    *out_ascii = to_cstring(&extract_identity_ascii(slice));
    MisakaStatus::Ok
}

#[no_mangle]
pub unsafe extern "C" fn misaka_verify_byo_firmware(
    data: *const u8,
    len: usize,
    out_summary: *mut MisakaFirmwareSummary,
) -> MisakaStatus {
    if data.is_null() || out_summary.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let bytes = slice::from_raw_parts(data, len);
    match validate_byo_firmware(bytes) {
        Ok(fw) => {
            *out_summary = MisakaFirmwareSummary {
                total_len: fw.summary.total_len,
                payload_len: fw.summary.payload_len,
                magic_ok: fw.summary.magic_ok as c_int,
                matches_known_v550_hash: fw.summary.matches_known_v550_hash as c_int,
                computed_checksum: fw.summary.computed_checksum,
                embedded_last_byte: fw.summary.embedded_last_byte,
                checksum_matches_file: fw.summary.checksum_matches_file as c_int,
                sha256_hex: to_cstring(&fw.summary.sha256),
            };
            MisakaStatus::Ok
        }
        Err(_) => MisakaStatus::InvalidFirmware,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_firmware_summary_free(summary: *mut MisakaFirmwareSummary) {
    if summary.is_null() {
        return;
    }
    misaka_string_free((*summary).sha256_hex);
    (*summary).sha256_hex = ptr::null_mut();
}

#[no_mangle]
pub unsafe extern "C" fn misaka_detect_document_rgb8(
    rgb: *const u8,
    width: u32,
    height: u32,
    out_quad: *mut MisakaDetectedQuad,
) -> MisakaStatus {
    if rgb.is_null() || out_quad.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let expected = (width as usize).saturating_mul(height as usize).saturating_mul(3);
    let buf = slice::from_raw_parts(rgb, expected);
    match detect_document_rgb8(buf, width as usize, height as usize) {
        Some(q) => {
            *out_quad = MisakaDetectedQuad {
                corners: [
                    MisakaPoint2 { x: q.corners[0].x, y: q.corners[0].y },
                    MisakaPoint2 { x: q.corners[1].x, y: q.corners[1].y },
                    MisakaPoint2 { x: q.corners[2].x, y: q.corners[2].y },
                    MisakaPoint2 { x: q.corners[3].x, y: q.corners[3].y },
                ],
                angle_deg: q.angle_deg,
                fill_ratio: q.fill_ratio,
                border_contrast: q.border_contrast,
                is_axis_aligned: q.is_axis_aligned as c_int,
                found: 1,
            };
            MisakaStatus::Ok
        }
        None => {
            (*out_quad).found = 0;
            MisakaStatus::NotFound
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_expand_border_mm(
    corners: *const MisakaPoint2,
    img_w: f64,
    img_h: f64,
    dpi_x: f64,
    dpi_y: f64,
    margin_mm: f64,
    out_corners: *mut MisakaPoint2,
    out_actual_mm: *mut f64,
) -> MisakaStatus {
    if corners.is_null() || out_corners.is_null() || out_actual_mm.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let in_c = slice::from_raw_parts(corners, 4);
    let q = [
        Point2 { x: in_c[0].x, y: in_c[0].y },
        Point2 { x: in_c[1].x, y: in_c[1].y },
        Point2 { x: in_c[2].x, y: in_c[2].y },
        Point2 { x: in_c[3].x, y: in_c[3].y },
    ];
    let res = expand_border_with_margin(q, img_w, img_h, dpi_x, dpi_y, margin_mm);
    let out_c = slice::from_raw_parts_mut(out_corners, 4);
    for i in 0..4 {
        out_c[i] = MisakaPoint2 { x: res.quad[i].x, y: res.quad[i].y };
    }
    *out_actual_mm = res.actual_margin_mm;
    MisakaStatus::Ok
}

#[no_mangle]
pub unsafe extern "C" fn misaka_deskew_quad_rgb8(
    rgb: *const u8,
    width: u32,
    height: u32,
    corners: *const MisakaPoint2,
    out_rgb: *mut *mut u8,
    out_width: *mut u32,
    out_height: *mut u32,
    out_len: *mut usize,
) -> MisakaStatus {
    if rgb.is_null()
        || corners.is_null()
        || out_rgb.is_null()
        || out_width.is_null()
        || out_height.is_null()
        || out_len.is_null()
    {
        return MisakaStatus::InvalidArg;
    }
    let expected = (width as usize).saturating_mul(height as usize).saturating_mul(3);
    let src = slice::from_raw_parts(rgb, expected);
    let in_c = slice::from_raw_parts(corners, 4);
    let q = [
        Point2 { x: in_c[0].x, y: in_c[0].y },
        Point2 { x: in_c[1].x, y: in_c[1].y },
        Point2 { x: in_c[2].x, y: in_c[2].y },
        Point2 { x: in_c[3].x, y: in_c[3].y },
    ];
    match deskew_quad_rgb8(src, width as usize, height as usize, q) {
        Ok((data, dw, dh)) => {
            let boxed = data.into_boxed_slice();
            let len = boxed.len();
            let ptr = Box::into_raw(boxed) as *mut u8;
            *out_rgb = ptr;
            *out_width = dw as u32;
            *out_height = dh as u32;
            *out_len = len;
            MisakaStatus::Ok
        }
        Err(_) => MisakaStatus::InvalidArg,
    }
}

// --- Streaming PNG writer ---

fn parse_png_format(code: c_int, invert: c_int, input_le: c_int) -> Option<PngColorFormat> {
    match code {
        0 => Some(PngColorFormat::Gray1 { invert: invert != 0 }),
        1 => Some(PngColorFormat::Gray8),
        2 => Some(PngColorFormat::Gray16 { input_little_endian: input_le != 0 }),
        3 => Some(PngColorFormat::Rgb8),
        4 => Some(PngColorFormat::Rgb16 { input_little_endian: input_le != 0 }),
        _ => None,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_png_writer_create(
    path: *const c_char,
    width: u32,
    height: u32,
    dpi_x: f64,
    dpi_y: f64,
    format_code: c_int,
    invert_gray1: c_int,
    input_little_endian: c_int,
    icc_data: *const u8,
    icc_len: usize,
    overwrite: c_int,
    out_writer: *mut *mut MisakaPngWriter,
) -> MisakaStatus {
    if path.is_null() || out_writer.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let path_str = match CStr::from_ptr(path).to_str() {
        Ok(s) => s,
        Err(_) => return MisakaStatus::InvalidArg,
    };
    let format = match parse_png_format(format_code, invert_gray1, input_little_endian) {
        Some(f) => f,
        None => return MisakaStatus::InvalidArg,
    };
    let icc_profile = if !icc_data.is_null() && icc_len > 0 {
        Some(slice::from_raw_parts(icc_data, icc_len).to_vec())
    } else {
        None
    };
    let opts = PngOptions {
        width,
        height,
        dpi_x,
        dpi_y,
        format,
        icc_profile,
        overwrite: overwrite != 0,
    };
    match StreamingPngWriter::create(path_str, opts) {
        Ok(w) => {
            *out_writer = Box::into_raw(Box::new(MisakaPngWriter(w)));
            MisakaStatus::Ok
        }
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => MisakaStatus::AlreadyExists,
        Err(_) => MisakaStatus::IoError,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_png_writer_write_row(
    writer: *mut MisakaPngWriter,
    row: *const u8,
    len: usize,
) -> MisakaStatus {
    if writer.is_null() || row.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let data = slice::from_raw_parts(row, len);
    match (*writer).0.write_row(data) {
        Ok(()) => MisakaStatus::Ok,
        Err(_) => MisakaStatus::IoError,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_png_writer_finish(writer: *mut MisakaPngWriter) -> MisakaStatus {
    if writer.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let w = Box::from_raw(writer);
    match w.0.finish() {
        Ok(_) => MisakaStatus::Ok,
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => MisakaStatus::AlreadyExists,
        Err(_) => MisakaStatus::IoError,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_png_writer_cancel(writer: *mut MisakaPngWriter) {
    if !writer.is_null() {
        let w = Box::from_raw(writer);
        w.0.cancel();
    }
}

// --- Streaming TIFF writer ---

#[no_mangle]
pub unsafe extern "C" fn misaka_tiff_writer_create(
    path: *const c_char,
    width: u32,
    height: u32,
    dpi_x: f64,
    dpi_y: f64,
    bits_per_sample: u16,
    samples_per_pixel: u16,
    compression_tag: u16,
    force_bigtiff: c_int,
    icc_data: *const u8,
    icc_len: usize,
    overwrite: c_int,
    out_writer: *mut *mut MisakaTiffWriter,
) -> MisakaStatus {
    if path.is_null() || out_writer.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let path_str = match CStr::from_ptr(path).to_str() {
        Ok(s) => s,
        Err(_) => return MisakaStatus::InvalidArg,
    };
    let compression = match sanitize_tiff_compression(compression_tag) {
        5 => TiffCompression::Lzw,
        8 => TiffCompression::Deflate,
        4 => TiffCompression::Group4FallbackUncompressed,
        _ => TiffCompression::Uncompressed,
    };
    let icc_profile = if !icc_data.is_null() && icc_len > 0 {
        Some(slice::from_raw_parts(icc_data, icc_len).to_vec())
    } else {
        None
    };
    let opts = TiffOptions {
        width,
        height,
        dpi_x,
        dpi_y,
        bits_per_sample,
        samples_per_pixel,
        compression,
        icc_profile,
        force_bigtiff: force_bigtiff != 0,
        overwrite: overwrite != 0,
    };
    match StreamingTiffWriter::create(path_str, opts) {
        Ok(w) => {
            *out_writer = Box::into_raw(Box::new(MisakaTiffWriter(w)));
            MisakaStatus::Ok
        }
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => MisakaStatus::AlreadyExists,
        Err(_) => MisakaStatus::IoError,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_tiff_writer_write_row(
    writer: *mut MisakaTiffWriter,
    row: *const u8,
    len: usize,
) -> MisakaStatus {
    if writer.is_null() || row.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let data = slice::from_raw_parts(row, len);
    match (*writer).0.write_row(data) {
        Ok(()) => MisakaStatus::Ok,
        Err(_) => MisakaStatus::IoError,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_tiff_writer_finish(
    writer: *mut MisakaTiffWriter,
    out_pixel_sha256: *mut *mut c_char,
) -> MisakaStatus {
    if writer.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let w = Box::from_raw(writer);
    match w.0.finish() {
        Ok(res) => {
            if !out_pixel_sha256.is_null() {
                *out_pixel_sha256 = to_cstring(&res.pixel_sha256);
            }
            MisakaStatus::Ok
        }
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => MisakaStatus::AlreadyExists,
        Err(_) => MisakaStatus::IoError,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_tiff_writer_cancel(writer: *mut MisakaTiffWriter) {
    if !writer.is_null() {
        let w = Box::from_raw(writer);
        w.0.cancel();
    }
}

// --- Streaming BMP writer ---

#[no_mangle]
pub unsafe extern "C" fn misaka_bmp_writer_create(
    path: *const c_char,
    width: u32,
    height: u32,
    dpi_x: f64,
    dpi_y: f64,
    format_code: c_int,
    invert_gray1: c_int,
    overwrite: c_int,
    out_writer: *mut *mut MisakaBmpWriter,
) -> MisakaStatus {
    if path.is_null() || out_writer.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let path_str = match CStr::from_ptr(path).to_str() {
        Ok(s) => s,
        Err(_) => return MisakaStatus::InvalidArg,
    };
    let format = match format_code {
        0 => BmpFormat::Gray1 { invert: invert_gray1 != 0 },
        1 => BmpFormat::Gray8,
        3 => BmpFormat::Rgb8,
        _ => return MisakaStatus::InvalidArg,
    };
    let opts = BmpOptions {
        width,
        height,
        dpi_x,
        dpi_y,
        format,
        overwrite: overwrite != 0,
    };
    match StreamingBmpWriter::create(path_str, opts) {
        Ok(w) => {
            *out_writer = Box::into_raw(Box::new(MisakaBmpWriter(w)));
            MisakaStatus::Ok
        }
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => MisakaStatus::AlreadyExists,
        Err(_) => MisakaStatus::IoError,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_bmp_writer_write_row(
    writer: *mut MisakaBmpWriter,
    row: *const u8,
    len: usize,
) -> MisakaStatus {
    if writer.is_null() || row.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let data = slice::from_raw_parts(row, len);
    match (*writer).0.write_row(data) {
        Ok(()) => MisakaStatus::Ok,
        Err(_) => MisakaStatus::IoError,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_bmp_writer_finish(writer: *mut MisakaBmpWriter) -> MisakaStatus {
    if writer.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let w = Box::from_raw(writer);
    match w.0.finish() {
        Ok(_) => MisakaStatus::Ok,
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => MisakaStatus::AlreadyExists,
        Err(_) => MisakaStatus::IoError,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_bmp_writer_cancel(writer: *mut MisakaBmpWriter) {
    if !writer.is_null() {
        let w = Box::from_raw(writer);
        w.0.cancel();
    }
}

// --- Virtual V550 scanner ---

#[no_mangle]
pub unsafe extern "C" fn misaka_virtual_scanner_create(
    width: u32,
    height: u32,
    dpi: u32,
    band_rows: u32,
    format_code: c_int,
    out_scanner: *mut *mut MisakaVirtualScanner,
) -> MisakaStatus {
    if out_scanner.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let format = match format_code {
        0 => VirtualPixelFormat::Gray1,
        1 => VirtualPixelFormat::Gray8,
        2 => VirtualPixelFormat::Gray16,
        3 => VirtualPixelFormat::Rgb8,
        4 => VirtualPixelFormat::Rgb16,
        _ => return MisakaStatus::InvalidArg,
    };
    let cfg = VirtualScanConfig {
        width,
        height,
        dpi,
        band_rows,
        format,
        inject_fault_at_band: None,
    };
    match VirtualV550Scanner::new(cfg) {
        Ok(s) => {
            *out_scanner = Box::into_raw(Box::new(MisakaVirtualScanner(s)));
            MisakaStatus::Ok
        }
        Err(_) => MisakaStatus::InvalidArg,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_virtual_scanner_next_band(
    scanner: *mut MisakaVirtualScanner,
    out_buf: *mut u8,
    buf_cap: usize,
    out_info: *mut MisakaBandInfo,
) -> MisakaStatus {
    if scanner.is_null() || out_info.is_null() {
        return MisakaStatus::InvalidArg;
    }
    match (*scanner).0.next_band() {
        Ok(Some((y_start, rows, data))) => {
            if out_buf.is_null() || buf_cap < data.len() {
                return MisakaStatus::InvalidArg;
            }
            ptr::copy_nonoverlapping(data.as_ptr(), out_buf, data.len());
            *out_info = MisakaBandInfo {
                y_start,
                rows,
                byte_len: data.len(),
                finished: 0,
            };
            MisakaStatus::Ok
        }
        Ok(None) => {
            *out_info = MisakaBandInfo {
                y_start: 0,
                rows: 0,
                byte_len: 0,
                finished: 1,
            };
            MisakaStatus::Ok
        }
        Err(_) => MisakaStatus::Cancelled,
    }
}

#[no_mangle]
pub unsafe extern "C" fn misaka_virtual_scanner_cancel(scanner: *mut MisakaVirtualScanner) {
    if !scanner.is_null() {
        (*scanner).0.cancel();
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct MisakaTileRect {
    pub index: u32,
    pub row: u32,
    pub col: u32,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub capture_dpi: u32,
}

#[no_mangle]
pub unsafe extern "C" fn misaka_sha256_file(
    path: *const c_char,
    out_hex: *mut *mut c_char,
) -> MisakaStatus {
    use std::io::Read;
    if path.is_null() || out_hex.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let path_str = match CStr::from_ptr(path).to_str() {
        Ok(s) => s,
        Err(_) => return MisakaStatus::InvalidArg,
    };
    let mut file = match std::fs::File::open(path_str) {
        Ok(f) => f,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return MisakaStatus::NotFound,
        Err(_) => return MisakaStatus::IoError,
    };
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 65_536];
    loop {
        match file.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => hasher.update(&buf[..n]),
            Err(_) => return MisakaStatus::IoError,
        }
    }
    *out_hex = to_cstring(&hasher.finalize_hex());
    MisakaStatus::Ok
}

#[no_mangle]
pub unsafe extern "C" fn misaka_plan_tiles(
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    dpi: u32,
    overlap_inches: f64,
    max_tile_pixels: u64,
    out_tiles: *mut MisakaTileRect,
    max_tiles: usize,
    out_count: *mut usize,
) -> MisakaStatus {
    if out_count.is_null() {
        return MisakaStatus::InvalidArg;
    }
    let region = ScanRectInches { x, y, width, height };
    let planned = match plan_tiles(&region, dpi, overlap_inches, max_tile_pixels) {
        Ok(p) => p,
        Err(_) => return MisakaStatus::InvalidArg,
    };
    *out_count = planned.len();
    if !out_tiles.is_null() {
        let copy_n = planned.len().min(max_tiles);
        let dst = slice::from_raw_parts_mut(out_tiles, copy_n);
        for (i, t) in planned.iter().take(copy_n).enumerate() {
            dst[i] = MisakaTileRect {
                index: t.index as u32,
                row: t.row as u32,
                col: t.col as u32,
                x: t.rect_inches.x,
                y: t.rect_inches.y,
                width: t.rect_inches.width,
                height: t.rect_inches.height,
                capture_dpi: t.capture_dpi,
            };
        }
    }
    MisakaStatus::Ok
}

#[no_mangle]
pub unsafe extern "C" fn misaka_virtual_scanner_free(scanner: *mut MisakaVirtualScanner) {
    if !scanner.is_null() {
        drop(Box::from_raw(scanner));
    }
}
