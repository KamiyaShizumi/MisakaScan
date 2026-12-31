//! Streaming Classic TIFF & BigTIFF writer (port of `scripts/scan_tiff.py` + `tiff-compression.py`).
//!
//! Writes little-endian (`II`) TIFF strips with 1 MiB target strip batching,
//! optional Uncompressed (1), LZW (5), or Deflate (8) compression, optional ICC
//! profile (tag 34675, <= 16 MiB), automatic promotion to BigTIFF (version 43)
//! when projected file size approaches 4 GiB, and streaming `pixel_sha256`.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use crate::checksum::Sha256;
use crate::deflate::zlib_compress;
use crate::lzw::lzw_encode_tiff;
use crate::png_writer::{publish_atomic, MAX_ICC_PROFILE_BYTES};

pub const TIFF_STRIP_TARGET: usize = 1024 * 1024;
const BIGTIFF_THRESHOLD: u64 = 1u64 << 32;
static TIFF_TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TiffCompression {
    Uncompressed,
    Lzw,
    Deflate,
    /// Metadata placeholder for 1-bit bilevel compatibility; falls back to Uncompressed if
    /// Group 4 encoder is unavailable in this pure-Rust core.
    Group4FallbackUncompressed,
}

impl TiffCompression {
    pub fn tag_value(self) -> u16 {
        match self {
            Self::Uncompressed | Self::Group4FallbackUncompressed => 1,
            Self::Lzw => 5,
            Self::Deflate => 8,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Uncompressed => "uncompressed",
            Self::Lzw => "lzw",
            Self::Deflate => "deflate",
            Self::Group4FallbackUncompressed => "uncompressed",
        }
    }
}

#[derive(Clone, Debug)]
pub struct TiffOptions {
    pub width: u32,
    pub height: u32,
    pub dpi_x: f64,
    pub dpi_y: f64,
    pub bits_per_sample: u16,
    pub samples_per_pixel: u16,
    pub compression: TiffCompression,
    pub icc_profile: Option<Vec<u8>>,
    pub force_bigtiff: bool,
    pub overwrite: bool,
}

#[derive(Clone, Debug)]
pub struct TiffWriteResult {
    pub path: PathBuf,
    pub width: u32,
    pub height: u32,
    pub strips: usize,
    pub rows_per_strip: u32,
    pub bigtiff: bool,
    pub compression: u16,
    pub icc_embedded: bool,
    pub pixel_sha256: String,
    pub bytes_written: u64,
}

fn create_temp_path(target: &Path) -> io::Result<PathBuf> {
    let parent = target.parent().unwrap_or_else(|| Path::new("."));
    if !parent.as_os_str().is_empty() {
        fs::create_dir_all(parent)?;
    }
    let pid = std::process::id();
    let seq = TIFF_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    Ok(parent.join(format!(".misaka-tiff-{pid}-{seq}.tmp")))
}

fn rational_from_dpi(dpi: f64) -> (u32, u32) {
    let rounded = dpi.round();
    if (dpi - rounded).abs() < 1e-6 && rounded >= 1.0 && rounded <= u32::MAX as f64 {
        (rounded as u32, 1)
    } else {
        let num = (dpi * 1000.0).round().clamp(1.0, u32::MAX as f64) as u32;
        (num, 1000)
    }
}

pub struct StreamingTiffWriter {
    target_path: PathBuf,
    temp_path: PathBuf,
    options: TiffOptions,
    file: Option<File>,
    row_bytes: usize,
    rows_per_strip: u32,
    bigtiff: bool,
    header_size: u64,
    icc_profile: Option<Vec<u8>>,
    strip_buf: Vec<u8>,
    strip_rows: u32,
    rows_written: u32,
    offsets: Vec<u64>,
    counts: Vec<u64>,
    pixel_hash: Sha256,
    published: bool,
}

impl StreamingTiffWriter {
    pub fn create<P: AsRef<Path>>(target: P, options: TiffOptions) -> io::Result<Self> {
        if options.width == 0 || options.height == 0 || options.width > 100_000 || options.height > 100_000 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "TIFF dimensions must be in 1..=100000",
            ));
        }
        if !matches!(options.bits_per_sample, 1 | 8 | 16) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "bits_per_sample must be 1, 8, or 16",
            ));
        }
        if !matches!(options.samples_per_pixel, 1 | 3) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "samples_per_pixel must be 1 or 3",
            ));
        }
        if options.dpi_x <= 0.0 || options.dpi_y <= 0.0 || options.dpi_x > 6400.0 || options.dpi_y > 6400.0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "DPI must be in (0, 6400]",
            ));
        }
        if !options.overwrite && target.as_ref().exists() {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                "destination file already exists",
            ));
        }

        let icc_profile = if let Some(ref p) = options.icc_profile {
            if p.len() > MAX_ICC_PROFILE_BYTES {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "ICC profile exceeds 16 MiB limit",
                ));
            }
            if p.is_empty() {
                None
            } else {
                Some(p.clone())
            }
        } else {
            None
        };

        let row_bits = (options.width as u64) * (options.bits_per_sample as u64) * (options.samples_per_pixel as u64);
        let row_bytes = ((row_bits + 7) / 8) as usize;
        let rows_per_strip = ((TIFF_STRIP_TARGET / row_bytes.max(1)).max(1) as u32).min(options.height);
        let strip_count = (options.height as u64 + rows_per_strip as u64 - 1) / rows_per_strip as u64;
        let raw_strip_bytes = (rows_per_strip as u64) * (row_bytes as u64);
        let projected_max_strip = match options.compression {
            TiffCompression::Uncompressed | TiffCompression::Group4FallbackUncompressed => raw_strip_bytes,
            TiffCompression::Lzw => raw_strip_bytes + raw_strip_bytes / 2 + 128,
            TiffCompression::Deflate => raw_strip_bytes + (raw_strip_bytes / 65_535 + 1) * 5 + 32,
        };
        let icc_len = icc_profile.as_ref().map_or(0, |p| p.len() as u64);
        let projected_total = projected_max_strip.saturating_mul(strip_count)
            .saturating_add(16 * strip_count)
            .saturating_add(icc_len)
            .saturating_add(4096);
        let bigtiff = options.force_bigtiff || projected_total >= BIGTIFF_THRESHOLD;
        let header_size = if bigtiff { 16u64 } else { 8u64 };

        let target_path = target.as_ref().to_path_buf();
        let temp_path = create_temp_path(&target_path)?;
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temp_path)?;
        file.write_all(&vec![0u8; header_size as usize])?;

        Ok(Self {
            target_path,
            temp_path,
            options,
            file: Some(file),
            row_bytes,
            rows_per_strip,
            bigtiff,
            header_size,
            icc_profile,
            strip_buf: Vec::with_capacity((rows_per_strip as usize) * row_bytes),
            strip_rows: 0,
            rows_written: 0,
            offsets: Vec::with_capacity(strip_count as usize),
            counts: Vec::with_capacity(strip_count as usize),
            pixel_hash: Sha256::new(),
            published: false,
        })
    }

    pub fn write_row(&mut self, row: &[u8]) -> io::Result<()> {
        if self.rows_written >= self.options.height {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "more rows written than TIFF height",
            ));
        }
        if row.len() < self.row_bytes {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("row too short: got {}, need {}", row.len(), self.row_bytes),
            ));
        }
        let slice = &row[..self.row_bytes];
        self.pixel_hash.update(slice);
        self.strip_buf.extend_from_slice(slice);
        self.strip_rows += 1;
        self.rows_written += 1;
        if self.strip_rows == self.rows_per_strip {
            self.flush_strip()?;
        }
        Ok(())
    }

    fn flush_strip(&mut self) -> io::Result<()> {
        if self.strip_buf.is_empty() {
            return Ok(());
        }
        let offset = self.file.as_mut().unwrap().stream_position()?;
        let encoded = match self.options.compression {
            TiffCompression::Uncompressed | TiffCompression::Group4FallbackUncompressed => {
                self.file.as_mut().unwrap().write_all(&self.strip_buf)?;
                self.strip_buf.len() as u64
            }
            TiffCompression::Lzw => {
                let comp = lzw_encode_tiff(&self.strip_buf);
                self.file.as_mut().unwrap().write_all(&comp)?;
                comp.len() as u64
            }
            TiffCompression::Deflate => {
                let comp = zlib_compress(&self.strip_buf);
                self.file.as_mut().unwrap().write_all(&comp)?;
                comp.len() as u64
            }
        };
        self.offsets.push(offset);
        self.counts.push(encoded);
        self.strip_buf.clear();
        self.strip_rows = 0;
        Ok(())
    }

    fn write_extra(&mut self, data: &[u8]) -> io::Result<u64> {
        let file = self.file.as_mut().unwrap();
        let mut pos = file.stream_position()?;
        if (pos & 1) != 0 {
            file.write_all(&[0u8])?;
            pos += 1;
        }
        file.write_all(data)?;
        Ok(pos)
    }

    pub fn finish(mut self) -> io::Result<TiffWriteResult> {
        if self.rows_written != self.options.height {
            return Err(io::Error::new(
                io::ErrorKind::UnexpectedEof,
                format!(
                    "incomplete TIFF: wrote {} of {} rows",
                    self.rows_written, self.options.height
                ),
            ));
        }
        self.flush_strip()?;

        let (xnum, xden) = rational_from_dpi(self.options.dpi_x);
        let (ynum, yden) = rational_from_dpi(self.options.dpi_y);
        let mut xres_bytes = [0u8; 8];
        xres_bytes[0..4].copy_from_slice(&xnum.to_le_bytes());
        xres_bytes[4..8].copy_from_slice(&xden.to_le_bytes());
        let mut yres_bytes = [0u8; 8];
        yres_bytes[0..4].copy_from_slice(&ynum.to_le_bytes());
        yres_bytes[4..8].copy_from_slice(&yden.to_le_bytes());

        let xres_off = self.write_extra(&xres_bytes)?;
        let yres_off = self.write_extra(&yres_bytes)?;

        let bps_val_or_off = if self.options.samples_per_pixel == 3 {
            let mut bps = [0u8; 6];
            for i in 0..3 {
                bps[i * 2..i * 2 + 2].copy_from_slice(&self.options.bits_per_sample.to_le_bytes());
            }
            self.write_extra(&bps)?
        } else {
            self.options.bits_per_sample as u64
        };

        let offset_tag_type: u16 = if self.bigtiff { 16 } else { 4 }; // LONG8 vs LONG
        let (offsets_inline, offsets_val_or_off) = if self.offsets.len() == 1 {
            (true, self.offsets[0])
        } else {
            let mut buf = Vec::with_capacity(self.offsets.len() * if self.bigtiff { 8 } else { 4 });
            for &o in &self.offsets {
                if self.bigtiff {
                    buf.extend_from_slice(&o.to_le_bytes());
                } else {
                    buf.extend_from_slice(&(o as u32).to_le_bytes());
                }
            }
            (false, self.write_extra(&buf)?)
        };

        let (counts_inline, counts_val_or_off) = if self.counts.len() == 1 {
            (true, self.counts[0])
        } else {
            let mut buf = Vec::with_capacity(self.counts.len() * if self.bigtiff { 8 } else { 4 });
            for &c in &self.counts {
                if self.bigtiff {
                    buf.extend_from_slice(&c.to_le_bytes());
                } else {
                    buf.extend_from_slice(&(c as u32).to_le_bytes());
                }
            }
            (false, self.write_extra(&buf)?)
        };

        let icc_info = if let Some(ref icc) = self.icc_profile.clone() {
            let off = self.write_extra(icc)?;
            Some((icc.len() as u64, off))
        } else {
            None
        };

        let photometric: u16 = if self.options.samples_per_pixel == 3 {
            2 // RGB
        } else {
            1 // BlackIsZero
        };
        let comp_tag = self.options.compression.tag_value();

        // Tags MUST be sorted in strictly ascending order by tag ID.
        struct Tag {
            id: u16,
            field_type: u16,
            count: u64,
            inline_bytes: [u8; 8],
        }
        let make_tag = |id: u16, field_type: u16, count: u64, value: u64| -> Tag {
            Tag {
                id,
                field_type,
                count,
                inline_bytes: value.to_le_bytes(),
            }
        };
        let mut tags = vec![
            make_tag(256, 4, 1, self.options.width as u64),
            make_tag(257, 4, 1, self.options.height as u64),
            if self.options.samples_per_pixel == 3 {
                make_tag(258, 3, 3, bps_val_or_off)
            } else {
                make_tag(258, 3, 1, self.options.bits_per_sample as u64)
            },
            make_tag(259, 3, 1, comp_tag as u64),
            make_tag(262, 3, 1, photometric as u64),
            make_tag(
                273,
                offset_tag_type,
                self.offsets.len() as u64,
                if offsets_inline {
                    self.offsets[0]
                } else {
                    offsets_val_or_off
                },
            ),
            make_tag(274, 3, 1, 1), // Orientation: TopLeft
            make_tag(277, 3, 1, self.options.samples_per_pixel as u64),
            make_tag(278, 4, 1, self.rows_per_strip as u64),
            make_tag(
                279,
                offset_tag_type,
                self.counts.len() as u64,
                if counts_inline {
                    self.counts[0]
                } else {
                    counts_val_or_off
                },
            ),
            make_tag(282, 5, 1, xres_off),
            make_tag(283, 5, 1, yres_off),
            make_tag(284, 3, 1, 1), // PlanarConfiguration: Chunky
            make_tag(296, 3, 1, 2), // ResolutionUnit: Inch
        ];
        if let Some((icc_len, icc_off)) = icc_info {
            tags.push(make_tag(34675, 7, icc_len, icc_off));
        }

        let mut file = self
            .file
            .take()
            .ok_or_else(|| io::Error::new(io::ErrorKind::Other, "TIFF writer closed"))?;
        // Align IFD on even boundary.
        let mut ifd_offset = file.stream_position()?;
        if (ifd_offset & 1) != 0 {
            file.write_all(&[0u8])?;
            ifd_offset += 1;
        }

        if self.bigtiff {
            file.write_all(&(tags.len() as u64).to_le_bytes())?;
            for t in &tags {
                file.write_all(&t.id.to_le_bytes())?;
                file.write_all(&t.field_type.to_le_bytes())?;
                file.write_all(&t.count.to_le_bytes())?;
                file.write_all(&t.inline_bytes)?;
            }
            file.write_all(&0u64.to_le_bytes())?; // next IFD = 0
            file.seek(SeekFrom::Start(0))?;
            let mut header = [0u8; 16];
            header[0..2].copy_from_slice(b"II");
            header[2..4].copy_from_slice(&43u16.to_le_bytes());
            header[4..6].copy_from_slice(&8u16.to_le_bytes());
            header[6..8].copy_from_slice(&0u16.to_le_bytes());
            header[8..16].copy_from_slice(&ifd_offset.to_le_bytes());
            file.write_all(&header)?;
        } else {
            file.write_all(&(tags.len() as u16).to_le_bytes())?;
            for t in &tags {
                file.write_all(&t.id.to_le_bytes())?;
                file.write_all(&t.field_type.to_le_bytes())?;
                file.write_all(&(t.count as u32).to_le_bytes())?;
                file.write_all(&t.inline_bytes[0..4])?;
            }
            file.write_all(&0u32.to_le_bytes())?; // next IFD = 0
            file.seek(SeekFrom::Start(0))?;
            let mut header = [0u8; 8];
            header[0..2].copy_from_slice(b"II");
            header[2..4].copy_from_slice(&42u16.to_le_bytes());
            header[4..8].copy_from_slice(&(ifd_offset as u32).to_le_bytes());
            file.write_all(&header)?;
        }

        debug_assert!(self.header_size == if self.bigtiff { 16 } else { 8 });
        file.flush()?;
        file.sync_all()?;
        let bytes_written = file.metadata()?.len();
        drop(file);
        let pixel_sha256 = self.pixel_hash.clone().finalize_hex();
        let icc_embedded = icc_info.is_some();

        publish_atomic_file(&self.temp_path, &self.target_path, self.options.overwrite)?;
        self.published = true;

        Ok(TiffWriteResult {
            path: self.target_path.clone(),
            width: self.options.width,
            height: self.options.height,
            strips: self.offsets.len(),
            rows_per_strip: self.rows_per_strip,
            bigtiff: self.bigtiff,
            compression: comp_tag,
            icc_embedded,
            pixel_sha256,
            bytes_written,
        })
    }

    pub fn cancel(mut self) {
        self.file.take();
        self.published = true;
        let _ = fs::remove_file(&self.temp_path);
    }
}

fn publish_atomic_file(temp: &Path, target: &Path, overwrite: bool) -> io::Result<()> {
    publish_atomic(temp, target, overwrite)
}

impl Drop for StreamingTiffWriter {
    fn drop(&mut self) {
        self.file.take();
        if !self.published {
            let _ = fs::remove_file(&self.temp_path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tiff_classic_and_bigtiff_headers() {
        let dir = std::env::temp_dir().join(format!("misaka-tiff-test-{}", std::process::id()));
        let _ = fs::create_dir_all(&dir);

        for (name, comp, big) in [
            ("uncomp.tif", TiffCompression::Uncompressed, false),
            ("lzw.tif", TiffCompression::Lzw, false),
            ("deflate.tif", TiffCompression::Deflate, false),
            ("big.tif", TiffCompression::Uncompressed, true),
        ] {
            let p = dir.join(name);
            let mut w = StreamingTiffWriter::create(
                &p,
                TiffOptions {
                    width: 16,
                    height: 8,
                    dpi_x: 300.0,
                    dpi_y: 300.0,
                    bits_per_sample: 8,
                    samples_per_pixel: 3,
                    compression: comp,
                    icc_profile: None,
                    force_bigtiff: big,
                    overwrite: true,
                },
            )
            .unwrap();
            for y in 0..8u8 {
                let row: Vec<u8> = (0..16u8).flat_map(|x| [x * 16, y * 32, x ^ y]).collect();
                w.write_row(&row).unwrap();
            }
            let res = w.finish().unwrap();
            assert_eq!(res.bigtiff, big);
            let raw = fs::read(&p).unwrap();
            assert_eq!(&raw[0..2], b"II");
            let magic = u16::from_le_bytes([raw[2], raw[3]]);
            assert_eq!(magic, if big { 43 } else { 42 });
        }
        let _ = fs::remove_dir_all(&dir);
    }
}
