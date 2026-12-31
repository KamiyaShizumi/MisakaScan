//! Command-line harness for cross-verifying `misaka-scan-core` on Windows and macOS.

use std::env;
use std::fs;
use std::process;

use misaka_scan_core::band_layout::{
    BandAssembler, BandDescriptor, BandError, BandPixelType, IcaLifecycleError,
    IcaLifecycleState, IcaScanKind, IcaSessionLifecycle, NormalizedPixelFormat,
};
use misaka_scan_core::bmp_writer::{BmpFormat, BmpOptions, StreamingBmpWriter};
use misaka_scan_core::branding::{advance_flower_index, flower_theme};
use misaka_scan_core::mosaic::{aligned_offset, blend_tiles, BlendMode, TileImage};
use misaka_scan_core::png_writer::{PngColorFormat, PngOptions, StreamingPngWriter};
use misaka_scan_core::preview_bounds::{deskew_quad_rgb8, detect_document_rgb8, expand_border_with_margin};
use misaka_scan_core::simulator::{VirtualPixelFormat, VirtualScanConfig, VirtualV550Scanner};
use misaka_scan_core::tiff_writer::{StreamingTiffWriter, TiffCompression, TiffOptions};
use misaka_scan_core::v550_protocol::{
    upload_volatile_firmware, validate_byo_firmware, CaptureSessionMachine, CaptureSessionState,
    MockUsbPipe, ProtocolError, V550SessionState, V550SessionStateMachine, ACK,
    FIRMWARE_EXPECTED_LEN, FIRMWARE_HEADER_LEN, FIRMWARE_MAGIC,
};

fn arg_val(args: &[String], flag: &str) -> Option<String> {
    args.windows(2).find(|w| w[0] == flag).map(|w| w[1].clone())
}

fn has_flag(args: &[String], flag: &str) -> bool {
    args.iter().any(|a| a == flag)
}

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() < 2 {
        eprintln!("usage: misaka-core-cli <encode-png|encode-tiff|encode-bmp|detect-bounds|virtual-bounds|band-replay|stitch-demo|verify-firmware|protocol-replay|flower-info|bench> [options]");
        process::exit(2);
    }
    let result = match args[1].as_str() {
        "encode-png" => cmd_encode_png(&args[2..]),
        "encode-tiff" => cmd_encode_tiff(&args[2..]),
        "encode-bmp" => cmd_encode_bmp(&args[2..]),
        "detect-bounds" => cmd_detect_bounds(&args[2..]),
        "virtual-bounds" => cmd_virtual_bounds(&args[2..]),
        "band-replay" => cmd_band_replay(),
        "stitch-demo" => cmd_stitch_demo(&args[2..]),
        "verify-firmware" => cmd_verify_firmware(&args[2..]),
        "protocol-replay" => cmd_protocol_replay(),
        "flower-info" => cmd_flower_info(&args[2..]),
        "bench" => cmd_bench(),
        other => Err(format!("unknown subcommand: {other}")),
    };
    if let Err(err) = result {
        eprintln!("error: {err}");
        process::exit(1);
    }
}

fn cmd_encode_png(args: &[String]) -> Result<(), String> {
    let input = arg_val(args, "--input").ok_or("missing --input")?;
    let out = arg_val(args, "--out").ok_or("missing --out")?;
    let width: u32 = arg_val(args, "--width").ok_or("missing --width")?.parse().map_err(|e| format!("{e}"))?;
    let height: u32 = arg_val(args, "--height").ok_or("missing --height")?.parse().map_err(|e| format!("{e}"))?;
    let dpi_x: f64 = arg_val(args, "--dpi-x").unwrap_or_else(|| "300".into()).parse().map_err(|e| format!("{e}"))?;
    let dpi_y: f64 = arg_val(args, "--dpi-y").unwrap_or_else(|| "300".into()).parse().map_err(|e| format!("{e}"))?;
    let fmt_s = arg_val(args, "--format").ok_or("missing --format")?;
    let invert = has_flag(args, "--invert");
    let le = has_flag(args, "--input-le");
    let format = match fmt_s.as_str() {
        "gray1" => PngColorFormat::Gray1 { invert },
        "gray8" => PngColorFormat::Gray8,
        "gray16" => PngColorFormat::Gray16 { input_little_endian: le },
        "rgb8" => PngColorFormat::Rgb8,
        "rgb16" => PngColorFormat::Rgb16 { input_little_endian: le },
        other => return Err(format!("unsupported png format: {other}")),
    };
    let icc_profile = match arg_val(args, "--icc-file") {
        Some(p) => Some(fs::read(p).map_err(|e| format!("read icc: {e}"))?),
        None => None,
    };
    let raw = fs::read(input).map_err(|e| format!("read input: {e}"))?;
    let rb = format.row_bytes(width).map_err(|e| format!("{e}"))?;
    let mut w = StreamingPngWriter::create(
        &out,
        PngOptions {
            width,
            height,
            dpi_x,
            dpi_y,
            format,
            icc_profile,
            overwrite: true,
        },
    )
    .map_err(|e| format!("{e}"))?;
    for y in 0..height as usize {
        w.write_row(&raw[y * rb..(y + 1) * rb]).map_err(|e| format!("{e}"))?;
    }
    let res = w.finish().map_err(|e| format!("{e}"))?;
    println!(
        "{{\"width\":{},\"height\":{},\"rows_written\":{},\"icc_embedded\":{},\"phys_written\":{},\"bytes_written\":{}}}",
        res.width, res.height, res.rows_written, res.icc_embedded, res.phys_written, res.bytes_written
    );
    Ok(())
}

fn cmd_encode_tiff(args: &[String]) -> Result<(), String> {
    let input = arg_val(args, "--input").ok_or("missing --input")?;
    let out = arg_val(args, "--out").ok_or("missing --out")?;
    let width: u32 = arg_val(args, "--width").ok_or("missing --width")?.parse().map_err(|e| format!("{e}"))?;
    let height: u32 = arg_val(args, "--height").ok_or("missing --height")?.parse().map_err(|e| format!("{e}"))?;
    let dpi_x: f64 = arg_val(args, "--dpi-x").unwrap_or_else(|| "300".into()).parse().map_err(|e| format!("{e}"))?;
    let dpi_y: f64 = arg_val(args, "--dpi-y").unwrap_or_else(|| "300".into()).parse().map_err(|e| format!("{e}"))?;
    let bps: u16 = arg_val(args, "--bps").unwrap_or_else(|| "8".into()).parse().map_err(|e| format!("{e}"))?;
    let spp: u16 = arg_val(args, "--spp").unwrap_or_else(|| "3".into()).parse().map_err(|e| format!("{e}"))?;
    let comp_s = arg_val(args, "--compression").unwrap_or_else(|| "uncompressed".into());
    let compression = match comp_s.as_str() {
        "uncompressed" | "none" => TiffCompression::Uncompressed,
        "lzw" => TiffCompression::Lzw,
        "deflate" => TiffCompression::Deflate,
        other => return Err(format!("unsupported compression: {other}")),
    };
    let force_bigtiff = has_flag(args, "--bigtiff");
    let icc_profile = match arg_val(args, "--icc-file") {
        Some(p) => Some(fs::read(p).map_err(|e| format!("read icc: {e}"))?),
        None => None,
    };
    let raw = fs::read(input).map_err(|e| format!("read input: {e}"))?;
    let rb = (((width as u64) * (bps as u64) * (spp as u64) + 7) / 8) as usize;
    let mut w = StreamingTiffWriter::create(
        &out,
        TiffOptions {
            width,
            height,
            dpi_x,
            dpi_y,
            bits_per_sample: bps,
            samples_per_pixel: spp,
            compression,
            icc_profile,
            force_bigtiff,
            overwrite: true,
        },
    )
    .map_err(|e| format!("{e}"))?;
    for y in 0..height as usize {
        w.write_row(&raw[y * rb..(y + 1) * rb]).map_err(|e| format!("{e}"))?;
    }
    let res = w.finish().map_err(|e| format!("{e}"))?;
    println!(
        "{{\"width\":{},\"height\":{},\"strips\":{},\"bigtiff\":{},\"compression\":{},\"icc_embedded\":{},\"pixel_sha256\":\"{}\",\"bytes_written\":{}}}",
        res.width, res.height, res.strips, res.bigtiff, res.compression, res.icc_embedded, res.pixel_sha256, res.bytes_written
    );
    Ok(())
}

fn cmd_encode_bmp(args: &[String]) -> Result<(), String> {
    let input = arg_val(args, "--input").ok_or("missing --input")?;
    let out = arg_val(args, "--out").ok_or("missing --out")?;
    let width: u32 = arg_val(args, "--width").ok_or("missing --width")?.parse().map_err(|e| format!("{e}"))?;
    let height: u32 = arg_val(args, "--height").ok_or("missing --height")?.parse().map_err(|e| format!("{e}"))?;
    let dpi_x: f64 = arg_val(args, "--dpi-x").unwrap_or_else(|| "300".into()).parse().map_err(|e| format!("{e}"))?;
    let dpi_y: f64 = arg_val(args, "--dpi-y").unwrap_or_else(|| "300".into()).parse().map_err(|e| format!("{e}"))?;
    let fmt_s = arg_val(args, "--format").ok_or("missing --format")?;
    let invert = has_flag(args, "--invert");
    let format = match fmt_s.as_str() {
        "gray1" => BmpFormat::Gray1 { invert },
        "gray8" => BmpFormat::Gray8,
        "rgb8" => BmpFormat::Rgb8,
        other => return Err(format!("unsupported bmp format: {other}")),
    };
    let raw = fs::read(input).map_err(|e| format!("read input: {e}"))?;
    let rb = format.input_row_bytes(width);
    let mut w = StreamingBmpWriter::create(
        &out,
        BmpOptions {
            width,
            height,
            dpi_x,
            dpi_y,
            format,
            overwrite: true,
        },
    )
    .map_err(|e| format!("{e}"))?;
    for y in 0..height as usize {
        w.write_row(&raw[y * rb..(y + 1) * rb]).map_err(|e| format!("{e}"))?;
    }
    let res = w.finish().map_err(|e| format!("{e}"))?;
    println!(
        "{{\"width\":{},\"height\":{},\"bytes_written\":{}}}",
        res.width, res.height, res.bytes_written
    );
    Ok(())
}

fn cmd_detect_bounds(args: &[String]) -> Result<(), String> {
    let input = arg_val(args, "--input").ok_or("missing --input")?;
    let width: usize = arg_val(args, "--width").ok_or("missing --width")?.parse().map_err(|e| format!("{e}"))?;
    let height: usize = arg_val(args, "--height").ok_or("missing --height")?.parse().map_err(|e| format!("{e}"))?;
    let dpi_x: f64 = arg_val(args, "--dpi-x").unwrap_or_else(|| "150".into()).parse().map_err(|e| format!("{e}"))?;
    let dpi_y: f64 = arg_val(args, "--dpi-y").unwrap_or_else(|| "150".into()).parse().map_err(|e| format!("{e}"))?;
    let margin_mm: f64 = arg_val(args, "--margin-mm").unwrap_or_else(|| "3.0".into()).parse().map_err(|e| format!("{e}"))?;
    let raw = fs::read(input).map_err(|e| format!("read input: {e}"))?;
    let q = detect_document_rgb8(&raw, width, height).ok_or("no document detected")?;
    let exp = expand_border_with_margin(q.corners, width as f64, height as f64, dpi_x, dpi_y, margin_mm);
    let (deskewed, dw, dh) = deskew_quad_rgb8(&raw, width, height, exp.quad)?;
    if let Some(out) = arg_val(args, "--deskew-out") {
        let mut w = StreamingPngWriter::create(
            &out,
            PngOptions {
                width: dw as u32,
                height: dh as u32,
                dpi_x,
                dpi_y,
                format: PngColorFormat::Rgb8,
                icc_profile: None,
                overwrite: true,
            },
        )
        .map_err(|e| format!("{e}"))?;
        let rb = dw * 3;
        for y in 0..dh {
            w.write_row(&deskewed[y * rb..(y + 1) * rb]).map_err(|e| format!("{e}"))?;
        }
        w.finish().map_err(|e| format!("{e}"))?;
    }
    println!(
        "{{\"found\":true,\"angle_deg\":{:.4},\"fill_ratio\":{:.4},\"border_contrast\":{:.4},\"actual_margin_mm\":{:.3},\"deskew_width\":{},\"deskew_height\":{}}}",
        q.angle_deg, q.fill_ratio, q.border_contrast, exp.actual_margin_mm, dw, dh
    );
    Ok(())
}

fn cmd_stitch_demo(args: &[String]) -> Result<(), String> {
    let out = arg_val(args, "--out").ok_or("missing --out")?;
    let fw = 200usize;
    let fh = 140usize;
    let mut full = vec![0u8; fw * fh * 3];
    for y in 0..fh {
        for x in 0..fw {
            let idx = (y * fw + x) * 3;
            full[idx] = ((x * 9 + y * 5) ^ ((x * y) >> 2)) as u8;
            full[idx + 1] = ((x * 7 + y * 13) ^ (x >> 1)) as u8;
            full[idx + 2] = ((x * 11 + y * 3) ^ (y >> 1)) as u8;
        }
    }
    let crop = |x0: usize, y0: usize, w: usize, h: usize| -> TileImage {
        let mut buf = Vec::with_capacity(w * h * 3);
        for y in y0..y0 + h {
            buf.extend_from_slice(&full[(y * fw + x0) * 3..(y * fw + x0 + w) * 3]);
        }
        TileImage { width: w, height: h, rgb8: buf, capture_dpi: 300 }
    };
    let t0 = crop(0, 0, 120, 120);
    let t1 = crop(80, 0, 120, 120);
    let aln = aligned_offset(&t0, &t1, 77, 0, 10);
    if !aln.accepted {
        return Err(format!("alignment rejected: {aln:?}"));
    }
    let (stitched, sw, sh) = blend_tiles(&[t0, t1], &[(0, 0), (77 + aln.dx, aln.dy)], BlendMode::Linear)?;
    let mut w = StreamingTiffWriter::create(
        &out,
        TiffOptions {
            width: sw as u32,
            height: sh as u32,
            dpi_x: 300.0,
            dpi_y: 300.0,
            bits_per_sample: 8,
            samples_per_pixel: 3,
            compression: TiffCompression::Lzw,
            icc_profile: None,
            force_bigtiff: false,
            overwrite: true,
        },
    )
    .map_err(|e| format!("{e}"))?;
    let rb = sw * 3;
    for y in 0..sh {
        w.write_row(&stitched[y * rb..(y + 1) * rb]).map_err(|e| format!("{e}"))?;
    }
    let res = w.finish().map_err(|e| format!("{e}"))?;
    println!(
        "{{\"aligned\":true,\"dx\":{},\"dy\":{},\"peak_ncc\":{:.5},\"width\":{},\"height\":{},\"pixel_sha256\":\"{}\"}}",
        aln.dx, aln.dy, aln.peak_ncc, sw, sh, res.pixel_sha256
    );
    Ok(())
}

fn cmd_verify_firmware(args: &[String]) -> Result<(), String> {
    let path = args.first().ok_or("missing firmware path")?;
    let bytes = fs::read(path).map_err(|e| format!("read firmware: {e}"))?;
    let fw = validate_byo_firmware(&bytes).map_err(|e| format!("{e}"))?;
    let s = fw.summary;
    println!(
        "{{\"total_len\":{},\"payload_len\":{},\"magic_ok\":{},\"sha256\":\"{}\",\"matches_known_v550_hash\":{},\"computed_checksum\":{},\"embedded_last_byte\":{},\"checksum_matches_file\":{}}}",
        s.total_len, s.payload_len, s.magic_ok, s.sha256, s.matches_known_v550_hash, s.computed_checksum, s.embedded_last_byte, s.checksum_matches_file
    );
    Ok(())
}

fn cmd_protocol_replay() -> Result<(), String> {
    let mut raw_fw = vec![0u8; FIRMWARE_EXPECTED_LEN];
    raw_fw[0..4].copy_from_slice(FIRMWARE_MAGIC);
    for (i, b) in raw_fw[FIRMWARE_HEADER_LEN..FIRMWARE_EXPECTED_LEN - 1].iter_mut().enumerate() {
        *b = (i as u8).wrapping_mul(5).wrapping_add(7);
    }
    let sum = raw_fw[FIRMWARE_HEADER_LEN..FIRMWARE_EXPECTED_LEN - 1]
        .iter()
        .fold(0u8, |a, &b| a.wrapping_add(b));
    raw_fw[FIRMWARE_EXPECTED_LEN - 1] = sum;
    let fw = validate_byo_firmware(&raw_fw).map_err(|e| format!("{e}"))?;

    let mut id13 = vec![0u8; 28];
    id13[8..22].copy_from_slice(b"PerfectionV550");

    // 1. Cold boot -> upload -> busy poll -> full read-only diagnostics -> RTC -> soft reset -> abort -> gate
    let mut pipe = MockUsbPipe::new(vec![
        vec![0x00, 0x00],
        vec![ACK],
        vec![ACK],
        vec![ACK],
        vec![ACK],
        vec![0x50, 0x01],
        vec![0x10, 0x01],
        vec![0x01],
        id13,
        vec![0x55; 42],
        vec![0x00],
        vec![0x11],
        vec![ACK],
        vec![0x00],
        vec![ACK],
        vec![0x10, 0x01],
        vec![0x00],
        vec![0x10, 0x01],
    ]);
    let mut sm = V550SessionStateMachine::new();
    let before = sm.check_boot_status(&mut pipe, 1000).map_err(|e| format!("{e}"))?;
    let uploaded = sm.upload_firmware_if_needed(&mut pipe, &fw, 1000).map_err(|e| format!("{e}"))?;
    let diag = sm.run_safe_diagnostics(&mut pipe, 4, 1000).map_err(|e| format!("{e}"))?;
    let rtc_reply = sm.sync_rtc(&mut pipe, 0x03C2_6700, 1000).map_err(|e| format!("{e}"))?;
    let reset_st = sm.soft_reset(&mut pipe, 2, 1000).map_err(|e| format!("{e}"))?;
    let mut waited_ms = 0u32;
    let (abort_reply, _) = sm.abort_active_scan(&mut pipe, |ms| waited_ms = ms, 2, 1000).map_err(|e| format!("{e}"))?;
    let gate_ok = sm.request_raw_acquisition() == Err(ProtocolError::RawScanProtocolPendingCapture)
        && sm.state == V550SessionState::AcquisitionGated;

    // 2. NAK rejection check
    let mut nak_pipe = MockUsbPipe::new(vec![vec![0x15]]);
    let nak_rejected = upload_volatile_firmware(&mut nak_pipe, &fw, 1000) == Err(ProtocolError::UnexpectedAck(0x15));

    // 3. Capture state machine check
    let mut cap = CaptureSessionMachine::new(64);
    cap.begin_preflight()?;
    cap.open_stream()?;
    cap.accept_band(0, 32)?;
    cap.accept_band(32, 32)?;
    cap.commit()?;
    let cap_completed = cap.state == CaptureSessionState::Completed;

    println!(
        "{{\"ok\":true,\"before_loaded\":{},\"uploaded\":{},\"after_loaded\":{},\"busy_polls\":{},\"writes\":{},\"identity_ascii\":\"{}\",\"status_9f\":{},\"param_53_len\":{},\"fault_65_fatal\":{},\"button_a1\":{},\"rtc_reply\":{},\"reset_loaded\":{},\"abort_wait_ms\":{},\"abort_reply\":{},\"gate_ok\":{},\"nak_rejected\":{},\"capture_completed\":{},\"rs_prefix_verified\":{}}}",
        before.firmware_loaded,
        uploaded,
        diag.boot_status.firmware_loaded,
        sm.busy_polls_used,
        pipe.writes.len(),
        diag.identity.model_ascii,
        diag.identity.status_9f,
        diag.param_state_53.len(),
        diag.ext_fault_65.is_fatal,
        diag.button_event_a1.unwrap_or(0),
        rtc_reply,
        reset_st.firmware_loaded,
        waited_ms,
        abort_reply,
        gate_ok,
        nak_rejected,
        cap_completed,
        pipe.writes[10] == vec![0x1E, 0x9F]
            && pipe.writes[12] == vec![0x1E, 0x53]
            && pipe.writes[13] == vec![0x1E, 0x65]
            && pipe.writes[14] == vec![0x1E, 0xA1]
            && pipe.writes[15] == vec![0x1E, 0xE1]
            && pipe.writes[17] == vec![0x1B, 0x40]
            && pipe.writes[19] == vec![0x1E, 0x18]
    );
    Ok(())
}

fn cmd_flower_info(args: &[String]) -> Result<(), String> {
    let idx: u32 = args.first().ok_or("missing index")?.parse().map_err(|e| format!("{e}"))?;
    let (sel, next) = advance_flower_index(idx);
    let t = flower_theme(sel);
    println!(
        "{{\"index\":{},\"next_index\":{},\"slug\":\"{}\",\"name_zh\":\"{}\",\"name_en\":\"{}\"}}",
        t.index, next, t.slug, t.name_zh, t.name_en
    );
    Ok(())
}

fn cmd_virtual_bounds(args: &[String]) -> Result<(), String> {
    let width: u32 = arg_val(args, "--width").unwrap_or_else(|| "1275".into()).parse().map_err(|e| format!("{e}"))?;
    let height: u32 = arg_val(args, "--height").unwrap_or_else(|| "1755".into()).parse().map_err(|e| format!("{e}"))?;
    let dpi: u32 = arg_val(args, "--dpi").unwrap_or_else(|| "150".into()).parse().map_err(|e| format!("{e}"))?;
    let margin_mm: f64 = arg_val(args, "--margin-mm").unwrap_or_else(|| "3.0".into()).parse().map_err(|e| format!("{e}"))?;

    let mut scanner = VirtualV550Scanner::new(VirtualScanConfig {
        width,
        height,
        dpi,
        band_rows: 64,
        format: VirtualPixelFormat::Rgb8,
        inject_fault_at_band: None,
    })?;
    let mut raw = Vec::with_capacity((width as usize) * (height as usize) * 3);
    while let Some((_, _, band)) = scanner.next_band()? {
        raw.extend_from_slice(&band);
    }
    let q = detect_document_rgb8(&raw, width as usize, height as usize).ok_or("no document detected")?;
    let exp = expand_border_with_margin(q.corners, width as f64, height as f64, dpi as f64, dpi as f64, margin_mm);
    let (_deskewed, dw, dh) = deskew_quad_rgb8(&raw, width as usize, height as usize, exp.quad)?;
    println!(
        "{{\"found\":true,\"width\":{},\"height\":{},\"dpi\":{},\"angle_deg\":{:.4},\"fill_ratio\":{:.4},\"border_contrast\":{:.4},\"actual_margin_mm\":{:.3},\"deskew_width\":{},\"deskew_height\":{}}}",
        width, height, dpi, q.angle_deg, q.fill_ratio, q.border_contrast, exp.actual_margin_mm, dw, dh
    );
    Ok(())
}

fn cmd_band_replay() -> Result<(), String> {
    // 1. Padded odd-width out-of-order RGB8
    let mut a8 = BandAssembler::new();
    let w = 17usize;
    let h = 4usize;
    let bpr = 64usize;
    let mut b1 = vec![0xEEu8; 2 * bpr];
    let mut b0 = vec![0xAAu8; 2 * bpr];
    for r in 0..2 {
        for x in 0..w {
            b0[r * bpr + x * 3] = r as u8;
            b0[r * bpr + x * 3 + 1] = x as u8;
            b0[r * bpr + x * 3 + 2] = (r + x) as u8;
            let y = r + 2;
            b1[r * bpr + x * 3] = y as u8;
            b1[r * bpr + x * 3 + 1] = x as u8;
            b1[r * bpr + x * 3 + 2] = (y + x) as u8;
        }
    }
    let desc0 = BandDescriptor {
        full_width: w,
        full_height: h,
        bytes_per_row: bpr,
        bits_per_component: 8,
        bits_per_pixel: 24,
        num_components: 3,
        is_big_endian: false,
        pixel_type: BandPixelType::Rgb,
        data_start_row: 2,
        data_num_rows: 2,
    };
    a8.append(desc0, &b1).map_err(|e| format!("{e}"))?;
    let mut desc1 = desc0;
    desc1.data_start_row = 0;
    a8.append(desc1, &b0).map_err(|e| format!("{e}"))?;
    let img8 = a8.finalize().map_err(|e| format!("{e}"))?;
    let padded_rgb8_ok = img8.pixels.len() == w * h * 3 && img8.source_bytes_per_row == 64;

    // 2. BE16 RGBX -> tight LE16 RGB3
    let mut a16 = BandAssembler::new();
    let mut buf16 = vec![0u8; 2 * 48];
    buf16[0..2].copy_from_slice(&0x1234u16.to_be_bytes());
    buf16[2..4].copy_from_slice(&0x5678u16.to_be_bytes());
    buf16[4..6].copy_from_slice(&0x9ABCu16.to_be_bytes());
    a16.append(
        BandDescriptor {
            full_width: 4,
            full_height: 2,
            bytes_per_row: 48,
            bits_per_component: 16,
            bits_per_pixel: 64,
            num_components: 4,
            is_big_endian: true,
            pixel_type: BandPixelType::Rgb,
            data_start_row: 0,
            data_num_rows: 2,
        },
        &buf16,
    )
    .map_err(|e| format!("{e}"))?;
    let img16 = a16.finalize().map_err(|e| format!("{e}"))?;
    let be16_rgbx_ok = img16.format == NormalizedPixelFormat::Rgb16Le
        && u16::from_le_bytes([img16.pixels[0], img16.pixels[1]]) == 0x1234
        && u16::from_le_bytes([img16.pixels[2], img16.pixels[3]]) == 0x5678
        && u16::from_le_bytes([img16.pixels[4], img16.pixels[5]]) == 0x9ABC;

    // 3. Truncation rejected
    let mut atr = BandAssembler::new();
    let tr_desc = BandDescriptor {
        full_width: 4,
        full_height: 4,
        bytes_per_row: 12,
        bits_per_component: 8,
        bits_per_pixel: 24,
        num_components: 3,
        is_big_endian: false,
        pixel_type: BandPixelType::Rgb,
        data_start_row: 0,
        data_num_rows: 2,
    };
    atr.append(tr_desc, &vec![0u8; 24]).map_err(|e| format!("{e}"))?;
    let truncation_rejected = matches!(
        atr.finalize(),
        Err(BandError::IncompleteImage { received: 2, expected: 4 })
    );

    // 4. ICA lifecycle replay
    let mut lc = IcaSessionLifecycle::new();
    lc.begin_scan(IcaScanKind::Preview).map_err(|e| format!("{e:?}"))?;
    lc.on_session_opened(IcaScanKind::Preview).map_err(|e| format!("{e:?}"))?;
    lc.on_flatbed_selected(IcaScanKind::Preview).map_err(|e| format!("{e:?}"))?;
    lc.on_scan_completed().map_err(|e| format!("{e:?}"))?;
    lc.begin_scan(IcaScanKind::FormalScan).map_err(|e| format!("{e:?}"))?;
    let reused_session = lc.open_count == 1 && lc.scan_count == 2;
    lc.on_scan_completed().map_err(|e| format!("{e:?}"))?;
    lc.begin_close();
    lc.on_session_closed();
    let close_ok = lc.state == IcaLifecycleState::Idle && lc.close_count == 1;
    lc.begin_scan(IcaScanKind::FormalScan).map_err(|e| format!("{e:?}"))?;
    lc.on_session_opened(IcaScanKind::FormalScan).map_err(|e| format!("{e:?}"))?;
    lc.on_flatbed_selected(IcaScanKind::FormalScan).map_err(|e| format!("{e:?}"))?;
    let cancel_ok = lc.cancel_active() == Err(IcaLifecycleError::Cancelled) && lc.cancel_active().is_ok();
    lc.begin_scan(IcaScanKind::FormalScan).map_err(|e| format!("{e:?}"))?;
    let timeout_ok = matches!(lc.on_timeout("scan"), IcaLifecycleError::TimedOut(_));
    lc.begin_scan(IcaScanKind::FormalScan).map_err(|e| format!("{e:?}"))?;
    let disconnect_ok = lc.on_device_removed() == Some(IcaLifecycleError::Disconnected);

    println!(
        "{{\"ok\":true,\"padded_rgb8_ok\":{},\"be16_rgbx_ok\":{},\"truncation_rejected\":{},\"reused_session\":{},\"close_ok\":{},\"cancel_ok\":{},\"timeout_ok\":{},\"disconnect_ok\":{}}}",
        padded_rgb8_ok, be16_rgbx_ok, truncation_rejected, reused_session, close_ok, cancel_ok, timeout_ok, disconnect_ok
    );
    Ok(())
}

fn cmd_bench() -> Result<(), String> {
    use misaka_scan_core::installer_plan::{
        evaluate_ica_driver_state, plan_uninstall, IcaDriverDecision, IcaDriverProbe,
        OFFICIAL_ICA_TEAM_ID,
    };
    use std::time::Instant;

    // 1. 2550x3510 RGB8 virtual flatbed + PNG streaming encode benchmark
    let t_png = Instant::now();
    let mut scanner = VirtualV550Scanner::new(VirtualScanConfig {
        width: 2550,
        height: 3510,
        dpi: 300,
        band_rows: 64,
        format: VirtualPixelFormat::Rgb8,
        inject_fault_at_band: None,
    })?;
    let tmp_png = env::temp_dir().join(format!("misaka-bench-{}.png", process::id()));
    let mut pw = StreamingPngWriter::create(
        &tmp_png,
        PngOptions {
            width: 2550,
            height: 3510,
            dpi_x: 300.0,
            dpi_y: 300.0,
            format: PngColorFormat::Rgb8,
            icc_profile: None,
            overwrite: true,
        },
    )
    .map_err(|e| format!("{e}"))?;
    let rb = 2550 * 3;
    while let Some((_, rows, band)) = scanner.next_band()? {
        for r in 0..rows as usize {
            pw.write_row(&band[r * rb..(r + 1) * rb])
                .map_err(|e| format!("{e}"))?;
        }
    }
    let png_res = pw.finish().map_err(|e| format!("{e}"))?;
    let png_ms = t_png.elapsed().as_secs_f64() * 1000.0;
    let _ = fs::remove_file(&tmp_png);

    // 2. 1275x1755 virtual bounds + deskew benchmark
    let t_bounds = Instant::now();
    let mut bscan = VirtualV550Scanner::new(VirtualScanConfig {
        width: 1275,
        height: 1755,
        dpi: 150,
        band_rows: 64,
        format: VirtualPixelFormat::Rgb8,
        inject_fault_at_band: None,
    })?;
    let mut raw = Vec::with_capacity(1275 * 1755 * 3);
    while let Some((_, _, band)) = bscan.next_band()? {
        raw.extend_from_slice(&band);
    }
    let q = detect_document_rgb8(&raw, 1275, 1755).ok_or("bench bounds failed")?;
    let exp = expand_border_with_margin(q.corners, 1275.0, 1755.0, 150.0, 150.0, 3.0);
    let (_d, _dw, _dh) = deskew_quad_rgb8(&raw, 1275, 1755, exp.quad)?;
    let bounds_ms = t_bounds.elapsed().as_secs_f64() * 1000.0;

    // 3. Mosaic NCC search=12 benchmark
    let fw = 240usize;
    let fh = 160usize;
    let mut full = vec![0u8; fw * fh * 3];
    for y in 0..fh {
        for x in 0..fw {
            let idx = (y * fw + x) * 3;
            full[idx] = ((x * 9 + y * 5) ^ ((x * y) >> 2)) as u8;
            full[idx + 1] = ((x * 7 + y * 13) ^ (x >> 1)) as u8;
            full[idx + 2] = ((x * 11 + y * 3) ^ (y >> 1)) as u8;
        }
    }
    let crop = |x0: usize, y0: usize, w: usize, h: usize| -> TileImage {
        let mut buf = Vec::with_capacity(w * h * 3);
        for y in y0..y0 + h {
            buf.extend_from_slice(&full[(y * fw + x0) * 3..(y * fw + x0 + w) * 3]);
        }
        TileImage { width: w, height: h, rgb8: buf, capture_dpi: 300 }
    };
    let t0 = crop(0, 0, 150, 150);
    let t1 = crop(90, 0, 150, 150);
    let t_ncc = Instant::now();
    let aln = aligned_offset(&t0, &t1, 86, 0, 12);
    let ncc_ms = t_ncc.elapsed().as_secs_f64() * 1000.0;
    if !aln.accepted {
        return Err("bench ncc alignment failed".into());
    }

    // 4. Installer plan smoke check
    let probe = IcaDriverProbe {
        bundle_exists: true,
        bundle_version: Some("5.8.23".into()),
        codesign_strict_ok: true,
        team_identifier: Some(OFFICIAL_ICA_TEAM_ID.into()),
        receipt_present: true,
    };
    let installer_ok = matches!(
        evaluate_ica_driver_state(&probe),
        IcaDriverDecision::SkipAlreadyInstalled { .. }
    ) && plan_uninstall(true, true).preserve_official_ica_driver;

    println!(
        "{{\"version\":\"{}\",\"virtual_2550x3510_png_ms\":{:.2},\"png_bytes\":{},\"virtual_1275x1755_bounds_ms\":{:.2},\"mosaic_ncc_search12_ms\":{:.2},\"installer_plan_ok\":{}}}",
        misaka_scan_core::CORE_VERSION,
        png_ms,
        png_res.bytes_written,
        bounds_ms,
        ncc_ms,
        installer_ok
    );
    Ok(())
}
