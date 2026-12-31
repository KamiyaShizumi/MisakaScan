//! Lossless uncompressed Windows BMP writer (`BM` + `BITMAPINFOHEADER`, bottom-up).
//!
//! Supports 1-bit bilevel (2-entry palette), 8-bit grayscale (256-entry palette),
//! and 24-bit RGB (stored as BGR with 4-byte padded rows).

use std::fs::{self, File, OpenOptions};
use std::io::{self, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use crate::png_writer::publish_atomic;

static BMP_TEMP_COUNTER: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BmpFormat {
    Gray1 { invert: bool },
    Gray8,
    Rgb8,
}

impl BmpFormat {
    pub fn bits_per_pixel(self) -> u16 {
        match self {
            Self::Gray1 { .. } => 1,
            Self::Gray8 => 8,
            Self::Rgb8 => 24,
        }
    }

    pub fn palette_entries(self) -> usize {
        match self {
            Self::Gray1 { .. } => 2,
            Self::Gray8 => 256,
            Self::Rgb8 => 0,
        }
    }

    pub fn input_row_bytes(self, width: u32) -> usize {
        match self {
            Self::Gray1 { .. } => ((width as usize) + 7) / 8,
            Self::Gray8 => width as usize,
            Self::Rgb8 => (width as usize) * 3,
        }
    }

    pub fn bmp_row_stride(self, width: u32) -> usize {
        let raw = self.input_row_bytes(width);
        (raw + 3) & !3
    }
}

#[derive(Clone, Debug)]
pub struct BmpOptions {
    pub width: u32,
    pub height: u32,
    pub dpi_x: f64,
    pub dpi_y: f64,
    pub format: BmpFormat,
    pub overwrite: bool,
}

#[derive(Clone, Debug)]
pub struct BmpWriteResult {
    pub path: PathBuf,
    pub width: u32,
    pub height: u32,
    pub bytes_written: u64,
}

fn create_temp_path(target: &Path) -> io::Result<PathBuf> {
    let parent = target.parent().unwrap_or_else(|| Path::new("."));
    if !parent.as_os_str().is_empty() {
        fs::create_dir_all(parent)?;
    }
    let pid = std::process::id();
    let seq = BMP_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    Ok(parent.join(format!(".misaka-bmp-{pid}-{seq}.tmp")))
}

pub struct StreamingBmpWriter {
    target_path: PathBuf,
    temp_path: PathBuf,
    options: BmpOptions,
    file: Option<File>,
    data_offset: u64,
    in_row_bytes: usize,
    out_stride: usize,
    rows_written: u32,
    published: bool,
}

impl StreamingBmpWriter {
    pub fn create<P: AsRef<Path>>(target: P, options: BmpOptions) -> io::Result<Self> {
        if options.width == 0 || options.height == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "BMP dimensions must be positive",
            ));
        }
        if !options.overwrite && target.as_ref().exists() {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                "destination file already exists",
            ));
        }

        let in_row_bytes = options.format.input_row_bytes(options.width);
        let out_stride = options.format.bmp_row_stride(options.width);
        let image_size = (out_stride as u64)
            .checked_mul(options.height as u64)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "BMP size overflow"))?;
        let palette_bytes = (options.format.palette_entries() as u64) * 4;
        let data_offset = 14u64 + 40u64 + palette_bytes;
        let file_size = data_offset
            .checked_add(image_size)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "BMP file too large"))?;
        if file_size > u32::MAX as u64 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "BMP exceeds 4 GiB format limit; use BigTIFF or PNG",
            ));
        }

        let target_path = target.as_ref().to_path_buf();
        let temp_path = create_temp_path(&target_path)?;
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temp_path)?;

        // BITMAPFILEHEADER (14 bytes)
        file.write_all(b"BM")?;
        file.write_all(&(file_size as u32).to_le_bytes())?;
        file.write_all(&0u32.to_le_bytes())?;
        file.write_all(&(data_offset as u32).to_le_bytes())?;

        // BITMAPINFOHEADER (40 bytes)
        let ppm_x = if options.dpi_x > 0.0 && options.dpi_x.is_finite() {
            (options.dpi_x / 0.0254).round() as i32
        } else {
            0
        };
        let ppm_y = if options.dpi_y > 0.0 && options.dpi_y.is_finite() {
            (options.dpi_y / 0.0254).round() as i32
        } else {
            0
        };
        file.write_all(&40u32.to_le_bytes())?;
        file.write_all(&(options.width as i32).to_le_bytes())?;
        file.write_all(&(options.height as i32).to_le_bytes())?; // positive = bottom-up
        file.write_all(&1u16.to_le_bytes())?; // planes
        file.write_all(&options.format.bits_per_pixel().to_le_bytes())?;
        file.write_all(&0u32.to_le_bytes())?; // BI_RGB uncompressed
        file.write_all(&(image_size as u32).to_le_bytes())?;
        file.write_all(&ppm_x.to_le_bytes())?;
        file.write_all(&ppm_y.to_le_bytes())?;
        file.write_all(&(options.format.palette_entries() as u32).to_le_bytes())?;
        file.write_all(&0u32.to_le_bytes())?;

        // Palette (BGRA)
        match options.format {
            BmpFormat::Gray1 { .. } => {
                file.write_all(&[0, 0, 0, 0, 255, 255, 255, 0])?;
            }
            BmpFormat::Gray8 => {
                for i in 0..=255u8 {
                    file.write_all(&[i, i, i, 0])?;
                }
            }
            BmpFormat::Rgb8 => {}
        }

        // Pre-allocate image data area so rows can be written bottom-up in streaming order.
        file.set_len(file_size)?;

        Ok(Self {
            target_path,
            temp_path,
            options,
            file: Some(file),
            data_offset,
            in_row_bytes,
            out_stride,
            rows_written: 0,
            published: false,
        })
    }

    pub fn write_row(&mut self, row: &[u8]) -> io::Result<()> {
        if self.rows_written >= self.options.height {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "more rows written than BMP height",
            ));
        }
        if row.len() < self.in_row_bytes {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("row too short: got {}, need {}", row.len(), self.in_row_bytes),
            ));
        }
        let mut out = vec![0u8; self.out_stride];
        match self.options.format {
            BmpFormat::Gray1 { invert } => {
                let tail_bits = self.options.width & 7;
                let last_mask = if tail_bits == 0 {
                    0xFFu8
                } else {
                    0xFFu8 << (8 - tail_bits)
                };
                for i in 0..self.in_row_bytes {
                    let mut v = if invert { !row[i] } else { row[i] };
                    if i + 1 == self.in_row_bytes {
                        v &= last_mask;
                    }
                    out[i] = v;
                }
            }
            BmpFormat::Gray8 => {
                out[..self.in_row_bytes].copy_from_slice(&row[..self.in_row_bytes]);
            }
            BmpFormat::Rgb8 => {
                let w = self.options.width as usize;
                for x in 0..w {
                    out[x * 3] = row[x * 3 + 2]; // B
                    out[x * 3 + 1] = row[x * 3 + 1]; // G
                    out[x * 3 + 2] = row[x * 3]; // R
                }
            }
        }

        let target_y = (self.options.height - 1 - self.rows_written) as u64;
        let offset = self.data_offset + target_y * (self.out_stride as u64);
        let file = self
            .file
            .as_mut()
            .ok_or_else(|| io::Error::new(io::ErrorKind::Other, "BMP writer closed"))?;
        file.seek(SeekFrom::Start(offset))?;
        file.write_all(&out)?;
        self.rows_written += 1;
        Ok(())
    }

    pub fn finish(mut self) -> io::Result<BmpWriteResult> {
        if self.rows_written != self.options.height {
            return Err(io::Error::new(
                io::ErrorKind::UnexpectedEof,
                format!(
                    "incomplete BMP: wrote {} of {} rows",
                    self.rows_written, self.options.height
                ),
            ));
        }
        let mut file = self
            .file
            .take()
            .ok_or_else(|| io::Error::new(io::ErrorKind::Other, "BMP writer closed"))?;
        file.flush()?;
        file.sync_all()?;
        let bytes_written = file.metadata()?.len();
        drop(file);

        publish_atomic(&self.temp_path, &self.target_path, self.options.overwrite)?;
        self.published = true;
        Ok(BmpWriteResult {
            path: self.target_path.clone(),
            width: self.options.width,
            height: self.options.height,
            bytes_written,
        })
    }

    pub fn cancel(mut self) {
        self.file.take();
        let _ = fs::remove_file(&self.temp_path);
        self.published = true;
    }
}

impl Drop for StreamingBmpWriter {
    fn drop(&mut self) {
        self.file.take();
        if !self.published {
            let _ = fs::remove_file(&self.temp_path);
        }
    }
}
