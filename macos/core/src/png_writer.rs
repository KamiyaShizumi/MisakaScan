//! Streaming lossless PNG encoder (port of `scripts/PngScanWriter.cs`).
//!
//! Supports:
//! - 1-bit Grayscale (with optional invert and trailing-bit mask)
//! - 8-bit Grayscale
//! - 16-bit Grayscale (optional LE -> BE swap + Sub filter in single pass)
//! - 24-bit RGB (8 bpc)
//! - 48-bit RGB (16 bpc, optional LE -> BE swap + Sub filter in single pass)
//!
//! Writes `IHDR`, optional `pHYs` (DPI), optional `iCCP` (validated ICC profile),
//! 64 KiB `IDAT` chunks using Sub filter (type 1), and `IEND`. Publishes atomically
//! from a hidden temporary file in the destination directory.

use std::fs::{self, File, OpenOptions};
use std::io::{self, BufWriter, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use crate::checksum::Crc32;
use crate::deflate::{zlib_compress, ZlibStreamEncoder};

const PNG_SIGNATURE: [u8; 8] = [0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];
const IDAT_BUFFER_SIZE: usize = 65_536;
pub const MAX_ICC_PROFILE_BYTES: usize = 16 * 1024 * 1024;
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PngColorFormat {
    Gray1 { invert: bool },
    Gray8,
    Gray16 { input_little_endian: bool },
    Rgb8,
    Rgb16 { input_little_endian: bool },
}

impl PngColorFormat {
    pub fn bit_depth(self) -> u8 {
        match self {
            Self::Gray1 { .. } => 1,
            Self::Gray8 | Self::Rgb8 => 8,
            Self::Gray16 { .. } | Self::Rgb16 { .. } => 16,
        }
    }

    pub fn components(self) -> usize {
        match self {
            Self::Gray1 { .. } | Self::Gray8 | Self::Gray16 { .. } => 1,
            Self::Rgb8 | Self::Rgb16 { .. } => 3,
        }
    }

    pub fn color_type(self) -> u8 {
        match self.components() {
            1 => 0,
            3 => 2,
            _ => unreachable!(),
        }
    }

    pub fn bpp_bytes(self) -> usize {
        match self {
            Self::Gray1 { .. } | Self::Gray8 => 1,
            Self::Gray16 { .. } => 2,
            Self::Rgb8 => 3,
            Self::Rgb16 { .. } => 6,
        }
    }

    pub fn row_bytes(self, width: u32) -> Result<usize, io::Error> {
        let bits = (width as u64)
            .checked_mul(self.bit_depth() as u64)
            .and_then(|v| v.checked_mul(self.components() as u64))
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "row size overflow"))?;
        Ok(((bits + 7) / 8) as usize)
    }

    pub fn expected_icc_space(self) -> &'static [u8; 4] {
        if self.components() == 3 {
            b"RGB "
        } else {
            b"GRAY"
        }
    }
}

#[derive(Clone, Debug)]
pub struct PngOptions {
    pub width: u32,
    pub height: u32,
    pub dpi_x: f64,
    pub dpi_y: f64,
    pub format: PngColorFormat,
    pub icc_profile: Option<Vec<u8>>,
    pub overwrite: bool,
}

#[derive(Clone, Debug)]
pub struct PngWriteResult {
    pub path: PathBuf,
    pub width: u32,
    pub height: u32,
    pub rows_written: u32,
    pub icc_embedded: bool,
    pub phys_written: bool,
    pub bytes_written: u64,
}

pub fn is_compatible_icc(profile: &[u8], format: PngColorFormat) -> bool {
    profile.len() >= 128
        && profile.len() <= MAX_ICC_PROFILE_BYTES
        && &profile[36..40] == b"acsp"
        && &profile[16..20] == format.expected_icc_space()
}

fn write_chunk<W: Write>(w: &mut W, chunk_type: &[u8; 4], data: &[u8]) -> io::Result<()> {
    let len = u32::try_from(data.len())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "PNG chunk exceeds 4 GiB"))?;
    w.write_all(&len.to_be_bytes())?;
    w.write_all(chunk_type)?;
    w.write_all(data)?;
    let mut crc = Crc32::new();
    crc.update(chunk_type);
    crc.update(data);
    w.write_all(&crc.finalize().to_be_bytes())?;
    Ok(())
}

/// Internal writer that buffers compressed zlib output and emits 64 KiB `IDAT` chunks.
struct IdatChunkWriter {
    file: BufWriter<File>,
    buffer: Vec<u8>,
}

impl IdatChunkWriter {
    fn new(file: File) -> Self {
        Self {
            file: BufWriter::with_capacity(IDAT_BUFFER_SIZE, file),
            buffer: Vec::with_capacity(IDAT_BUFFER_SIZE),
        }
    }

    fn flush_idat(&mut self) -> io::Result<()> {
        if !self.buffer.is_empty() {
            write_chunk(&mut self.file, b"IDAT", &self.buffer)?;
            self.buffer.clear();
        }
        Ok(())
    }
}

impl Write for IdatChunkWriter {
    fn write(&mut self, mut buf: &[u8]) -> io::Result<usize> {
        let total = buf.len();
        while !buf.is_empty() {
            let space = IDAT_BUFFER_SIZE - self.buffer.len();
            let take = space.min(buf.len());
            self.buffer.extend_from_slice(&buf[..take]);
            buf = &buf[take..];
            if self.buffer.len() == IDAT_BUFFER_SIZE {
                self.flush_idat()?;
            }
        }
        Ok(total)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.flush_idat()?;
        self.file.flush()
    }
}

fn create_temp_path(target: &Path) -> io::Result<PathBuf> {
    let parent = target.parent().unwrap_or_else(|| Path::new("."));
    if !parent.as_os_str().is_empty() {
        fs::create_dir_all(parent)?;
    }
    let pid = std::process::id();
    let seq = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    Ok(parent.join(format!(".misaka-{pid}-{seq}.tmp")))
}

pub fn publish_atomic(temp: &Path, target: &Path, overwrite: bool) -> io::Result<()> {
    if !overwrite {
        return publish_exclusive(temp, target);
    }
    #[cfg(windows)]
    if target.exists() {
        fs::remove_file(target)?;
    }
    fs::rename(temp, target)
}

#[cfg(target_os = "macos")]
fn publish_exclusive(temp: &Path, target: &Path) -> io::Result<()> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;

    // Darwin sys/stdio.h. The existence check and rename are one filesystem operation.
    const RENAME_EXCL: u32 = 0x00000004;
    unsafe extern "C" {
        fn renamex_np(from: *const std::ffi::c_char, to: *const std::ffi::c_char, flags: u32) -> i32;
    }
    let source = CString::new(temp.as_os_str().as_bytes())?;
    let destination = CString::new(target.as_os_str().as_bytes())?;
    // Both C strings remain alive for the duration of the call.
    if unsafe { renamex_np(source.as_ptr(), destination.as_ptr(), RENAME_EXCL) } == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[cfg(not(target_os = "macos"))]
fn publish_exclusive(temp: &Path, target: &Path) -> io::Result<()> {
    fs::hard_link(temp, target)?;
    // The destination is committed even if removing the temporary name fails.
    let _ = fs::remove_file(temp);
    Ok(())
}

pub struct StreamingPngWriter {
    target_path: PathBuf,
    temp_path: PathBuf,
    options: PngOptions,
    row_bytes: usize,
    rows_written: u32,
    icc_embedded: bool,
    phys_written: bool,
    encoder: Option<ZlibStreamEncoder<IdatChunkWriter>>,
    pending_rows: Vec<u8>,
    batch_bytes: usize,
    published: bool,
}

impl StreamingPngWriter {
    pub fn create<P: AsRef<Path>>(target: P, options: PngOptions) -> io::Result<Self> {
        if options.width == 0 || options.height == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "PNG dimensions must be positive",
            ));
        }
        if !options.overwrite && target.as_ref().exists() {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                "destination file already exists",
            ));
        }

        let target_path = target.as_ref().to_path_buf();
        let temp_path = create_temp_path(&target_path)?;
        let row_bytes = options.format.row_bytes(options.width)?;
        let row_stride = row_bytes + 1;
        let rows_per_batch = (IDAT_BUFFER_SIZE / row_stride).max(1);
        let batch_bytes = rows_per_batch * row_stride;

        let file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temp_path)?;
        let mut idat = IdatChunkWriter::new(file);

        idat.file.write_all(&PNG_SIGNATURE)?;

        // IHDR
        let mut ihdr = [0u8; 13];
        ihdr[0..4].copy_from_slice(&options.width.to_be_bytes());
        ihdr[4..8].copy_from_slice(&options.height.to_be_bytes());
        ihdr[8] = options.format.bit_depth();
        ihdr[9] = options.format.color_type();
        ihdr[10] = 0; // compression: deflate
        ihdr[11] = 0; // filter: adaptive
        ihdr[12] = 0; // interlace: none
        write_chunk(&mut idat.file, b"IHDR", &ihdr)?;

        // pHYs
        let mut phys_written = false;
        if options.dpi_x > 0.0
            && options.dpi_y > 0.0
            && options.dpi_x < 1_000_000.0
            && options.dpi_y < 1_000_000.0
            && options.dpi_x.is_finite()
            && options.dpi_y.is_finite()
        {
            let px = (options.dpi_x / 0.0254).round() as u32;
            let py = (options.dpi_y / 0.0254).round() as u32;
            let mut phys = [0u8; 9];
            phys[0..4].copy_from_slice(&px.to_be_bytes());
            phys[4..8].copy_from_slice(&py.to_be_bytes());
            phys[8] = 1; // unit: meter
            write_chunk(&mut idat.file, b"pHYs", &phys)?;
            phys_written = true;
        }

        // iCCP
        let mut icc_embedded = false;
        if let Some(ref profile) = options.icc_profile {
            if is_compatible_icc(profile, options.format) {
                let compressed = zlib_compress(profile);
                let mut iccp = Vec::with_capacity(5 + compressed.len());
                iccp.extend_from_slice(b"ICC\0\0");
                iccp.extend_from_slice(&compressed);
                write_chunk(&mut idat.file, b"iCCP", &iccp)?;
                icc_embedded = true;
            }
        }

        let encoder = ZlibStreamEncoder::new(idat)?;

        Ok(Self {
            target_path,
            temp_path,
            options,
            row_bytes,
            rows_written: 0,
            icc_embedded,
            phys_written,
            encoder: Some(encoder),
            pending_rows: Vec::with_capacity(batch_bytes),
            batch_bytes,
            published: false,
        })
    }

    /// Appends one scanline matching the configured pixel format and width.
    pub fn write_row(&mut self, row: &[u8]) -> io::Result<()> {
        if self.rows_written >= self.options.height {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "more rows written than image height",
            ));
        }
        if row.len() < self.row_bytes {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!(
                    "row too short: got {}, need {}",
                    row.len(),
                    self.row_bytes
                ),
            ));
        }
        let src = &row[..self.row_bytes];

        // PNG Filter 1 (Sub) on every row, matching PngScanWriter.cs.
        self.pending_rows.push(1u8);
        let start = self.pending_rows.len();
        self.pending_rows.resize(start + self.row_bytes, 0);
        let dst = &mut self.pending_rows[start..start + self.row_bytes];

        match self.options.format {
            PngColorFormat::Gray1 { invert } => {
                let tail_bits = self.options.width & 7;
                let last_mask = if tail_bits == 0 {
                    0xFFu8
                } else {
                    0xFFu8 << (8 - tail_bits)
                };
                let mut prev = 0u8;
                for i in 0..self.row_bytes {
                    let mut v = if invert { !src[i] } else { src[i] };
                    if i + 1 == self.row_bytes {
                        v &= last_mask;
                    }
                    dst[i] = v.wrapping_sub(prev);
                    prev = v;
                }
            }
            PngColorFormat::Gray8 | PngColorFormat::Rgb8 => {
                let bpp = self.options.format.bpp_bytes();
                for i in 0..bpp.min(self.row_bytes) {
                    dst[i] = src[i];
                }
                for i in bpp..self.row_bytes {
                    dst[i] = src[i].wrapping_sub(src[i - bpp]);
                }
            }
            PngColorFormat::Gray16 {
                input_little_endian,
            }
            | PngColorFormat::Rgb16 {
                input_little_endian,
            } => {
                // Single-pass optional LE->BE byte swap + Sub filter.
                let bpp = self.options.format.bpp_bytes();
                if input_little_endian {
                    for i in (0..self.row_bytes).step_by(2) {
                        let hi = src[i + 1];
                        let lo = src[i];
                        if i >= bpp {
                            dst[i] = hi.wrapping_sub(src[i - bpp + 1]);
                            dst[i + 1] = lo.wrapping_sub(src[i - bpp]);
                        } else {
                            dst[i] = hi;
                            dst[i + 1] = lo;
                        }
                    }
                } else {
                    for i in 0..bpp.min(self.row_bytes) {
                        dst[i] = src[i];
                    }
                    for i in bpp..self.row_bytes {
                        dst[i] = src[i].wrapping_sub(src[i - bpp]);
                    }
                }
            }
        }

        self.rows_written += 1;
        if self.pending_rows.len() >= self.batch_bytes {
            self.flush_pending()?;
        }
        Ok(())
    }

    pub fn write_rows(&mut self, data: &[u8], stride: usize) -> io::Result<()> {
        if stride < self.row_bytes {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "row stride smaller than row bytes",
            ));
        }
        if data.len() % stride != 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "buffer length is not a multiple of stride",
            ));
        }
        for row in data.chunks_exact(stride) {
            self.write_row(&row[..self.row_bytes])?;
        }
        Ok(())
    }

    fn flush_pending(&mut self) -> io::Result<()> {
        if !self.pending_rows.is_empty() {
            if let Some(ref mut enc) = self.encoder {
                enc.write_data(&self.pending_rows)?;
            }
            self.pending_rows.clear();
        }
        Ok(())
    }

    pub fn finish(mut self) -> io::Result<PngWriteResult> {
        if self.rows_written != self.options.height {
            return Err(io::Error::new(
                io::ErrorKind::UnexpectedEof,
                format!(
                    "incomplete PNG: wrote {} of {} rows",
                    self.rows_written, self.options.height
                ),
            ));
        }
        self.flush_pending()?;
        let mut idat = self
            .encoder
            .take()
            .ok_or_else(|| io::Error::new(io::ErrorKind::Other, "PNG encoder already closed"))?
            .finish()?;
        idat.flush()?;
        write_chunk(&mut idat.file, b"IEND", &[])?;
        idat.file.flush()?;
        let file = idat.file.into_inner()?;
        file.sync_all()?;
        let bytes_written = file.metadata()?.len();
        drop(file);

        publish_atomic(&self.temp_path, &self.target_path, self.options.overwrite)?;
        self.published = true;

        Ok(PngWriteResult {
            path: self.target_path.clone(),
            width: self.options.width,
            height: self.options.height,
            rows_written: self.rows_written,
            icc_embedded: self.icc_embedded,
            phys_written: self.phys_written,
            bytes_written,
        })
    }

    pub fn cancel(mut self) {
        self.encoder.take();
        let _ = fs::remove_file(&self.temp_path);
        self.published = true;
    }
}

impl Drop for StreamingPngWriter {
    fn drop(&mut self) {
        self.encoder.take();
        if !self.published {
            let _ = fs::remove_file(&self.temp_path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::deflate::zlib_decompress;

    fn make_synthetic_icc(space: &[u8; 4]) -> Vec<u8> {
        let mut icc = vec![0u8; 160];
        icc[0..4].copy_from_slice(&(160u32).to_be_bytes());
        icc[16..20].copy_from_slice(space);
        icc[36..40].copy_from_slice(b"acsp");
        icc[128..132].copy_from_slice(b"desc");
        icc
    }

    #[test]
    fn late_destination_is_preserved_without_overwrite() {
        let dir = std::env::temp_dir().join(format!("misaka-publish-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        let temp = dir.join("staged.tmp");
        let target = dir.join("output.png");
        fs::write(&temp, b"new").unwrap();
        fs::write(&target, b"original").unwrap();
        let err = publish_atomic(&temp, &target, false).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::AlreadyExists);
        assert_eq!(fs::read(&target).unwrap(), b"original");
        publish_atomic(&temp, &target, true).unwrap();
        assert_eq!(fs::read(&target).unwrap(), b"new");
        assert!(!temp.exists());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn png_cancel_removes_temp_file() {
        let dir = std::env::temp_dir().join(format!("misaka-png-cancel-{}", std::process::id()));
        let _ = fs::create_dir_all(&dir);
        let out = dir.join("cancelled.png");
        let _ = fs::remove_file(&out);
        let mut w = StreamingPngWriter::create(
            &out,
            PngOptions {
                width: 8,
                height: 4,
                dpi_x: 300.0,
                dpi_y: 300.0,
                format: PngColorFormat::Rgb8,
                icc_profile: None,
                overwrite: true,
            },
        )
        .unwrap();
        let temp = w.temp_path.clone();
        w.write_row(&[10u8; 24]).unwrap();
        w.cancel();
        assert!(!out.exists());
        assert!(!temp.exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn png_rgb16_sub_filter_and_iccp_valid() {
        let dir = std::env::temp_dir().join(format!("misaka-png-rgb16-{}", std::process::id()));
        let _ = fs::create_dir_all(&dir);
        let out = dir.join("test16.png");
        let icc = make_synthetic_icc(b"RGB ");
        let mut w = StreamingPngWriter::create(
            &out,
            PngOptions {
                width: 4,
                height: 2,
                dpi_x: 300.0,
                dpi_y: 600.0,
                format: PngColorFormat::Rgb16 {
                    input_little_endian: true,
                },
                icc_profile: Some(icc.clone()),
                overwrite: true,
            },
        )
        .unwrap();
        let row0: Vec<u8> = (0..12u16).flat_map(|v| (v * 1000).to_le_bytes()).collect();
        let row1: Vec<u8> = (0..12u16).flat_map(|v| (v * 2000).to_le_bytes()).collect();
        w.write_row(&row0).unwrap();
        w.write_row(&row1).unwrap();
        let res = w.finish().unwrap();
        assert!(res.icc_embedded);
        assert!(res.phys_written);

        let bytes = fs::read(&out).unwrap();
        assert_eq!(&bytes[0..8], &PNG_SIGNATURE);
        // Verify chunk CRCs and decompress IDAT
        let mut pos = 8usize;
        let mut idat = Vec::new();
        while pos < bytes.len() {
            let len = u32::from_be_bytes(bytes[pos..pos + 4].try_into().unwrap()) as usize;
            let ctype: &[u8; 4] = bytes[pos + 4..pos + 8].try_into().unwrap();
            let data = &bytes[pos + 8..pos + 8 + len];
            let expected_crc =
                u32::from_be_bytes(bytes[pos + 8 + len..pos + 12 + len].try_into().unwrap());
            let actual_crc = crate::checksum::crc32(&bytes[pos + 4..pos + 8 + len]);
            assert_eq!(actual_crc, expected_crc, "CRC mismatch on {ctype:?}");
            if ctype == b"IDAT" {
                idat.extend_from_slice(data);
            } else if ctype == b"iCCP" {
                assert_eq!(&data[0..5], b"ICC\0\0");
                assert_eq!(zlib_decompress(&data[5..]).unwrap(), icc);
            }
            pos += 12 + len;
        }
        let raw = zlib_decompress(&idat).unwrap();
        assert_eq!(raw.len(), 2 * (1 + 24));
        assert_eq!(raw[0], 1); // Sub filter
        let _ = fs::remove_dir_all(&dir);
    }
}
