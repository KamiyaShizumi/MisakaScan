//! Metadata-driven band assembly & ICA session lifecycle state machine (pure Rust).
//!
//! Clean-room mirror of the Swift `ICABandAssembler` and `ICASessionCoordinator` invariants so
//! stride stripping, RGBX->RGB normalization, BE16->LE16 swapping, out-of-order band placement,
//! truncation/gap rejection, and Preview -> Formal Scan -> Close / Disconnect / Cancel / Timeout
//! lifecycle transitions can be verified directly via `cargo test --offline` on Windows and macOS.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BandPixelType {
    Bw1,
    Gray,
    Rgb,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NormalizedPixelFormat {
    Gray1,
    Gray8,
    Gray16Le,
    Rgb8,
    Rgb16Le,
}

impl NormalizedPixelFormat {
    pub fn row_bytes(self, width: usize) -> usize {
        match self {
            Self::Gray1 => (width + 7) / 8,
            Self::Gray8 => width,
            Self::Gray16Le => width * 2,
            Self::Rgb8 => width * 3,
            Self::Rgb16Le => width * 6,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct BandDescriptor {
    pub full_width: usize,
    pub full_height: usize,
    pub bytes_per_row: usize,
    pub bits_per_component: usize,
    pub bits_per_pixel: usize,
    pub num_components: usize,
    pub is_big_endian: bool,
    pub pixel_type: BandPixelType,
    pub data_start_row: usize,
    pub data_num_rows: usize,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AssembledImage {
    pub width: usize,
    pub height: usize,
    pub format: NormalizedPixelFormat,
    pub pixels: Vec<u8>,
    pub source_bytes_per_row: usize,
    pub source_bits_per_pixel: usize,
    pub source_big_endian: bool,
    pub bands_received: usize,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum BandError {
    InvalidGeometry(String),
    UnsupportedFormat(String),
    GeometryMismatch(String),
    BufferTooShort { needed: usize, actual: usize },
    DuplicateRow(usize),
    IncompleteImage { received: usize, expected: usize },
    NoBandsReceived,
}

impl std::fmt::Display for BandError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidGeometry(m) => write!(f, "invalid band geometry: {m}"),
            Self::UnsupportedFormat(m) => write!(f, "unsupported band format: {m}"),
            Self::GeometryMismatch(m) => write!(f, "band geometry mismatch: {m}"),
            Self::BufferTooShort { needed, actual } => {
                write!(f, "band buffer too short: need {needed}, got {actual}")
            }
            Self::DuplicateRow(r) => write!(f, "duplicate band row {r}"),
            Self::IncompleteImage { received, expected } => {
                write!(f, "incomplete image: received {received} of {expected} rows")
            }
            Self::NoBandsReceived => write!(f, "no image bands received"),
        }
    }
}

pub struct BandAssembler {
    width: Option<usize>,
    height: Option<usize>,
    format: Option<NormalizedPixelFormat>,
    source_bytes_per_row: usize,
    source_bits_per_pixel: usize,
    source_big_endian: bool,
    source_num_components: usize,
    pixels: Vec<u8>,
    covered: Vec<bool>,
    covered_count: usize,
    bands_received: usize,
}

impl Default for BandAssembler {
    fn default() -> Self {
        Self::new()
    }
}

impl BandAssembler {
    pub fn new() -> Self {
        Self {
            width: None,
            height: None,
            format: None,
            source_bytes_per_row: 0,
            source_bits_per_pixel: 0,
            source_big_endian: false,
            source_num_components: 0,
            pixels: Vec::new(),
            covered: Vec::new(),
            covered_count: 0,
            bands_received: 0,
        }
    }

    fn resolve_format(desc: &BandDescriptor) -> Result<NormalizedPixelFormat, BandError> {
        match (desc.pixel_type, desc.bits_per_component, desc.num_components) {
            (BandPixelType::Bw1, 1, 1) => Ok(NormalizedPixelFormat::Gray1),
            (BandPixelType::Gray, 8, 1) => Ok(NormalizedPixelFormat::Gray8),
            (BandPixelType::Gray, 16, 1) => Ok(NormalizedPixelFormat::Gray16Le),
            (BandPixelType::Rgb, 8, 3 | 4) => Ok(NormalizedPixelFormat::Rgb8),
            (BandPixelType::Rgb, 16, 3 | 4) => Ok(NormalizedPixelFormat::Rgb16Le),
            _ => Err(BandError::UnsupportedFormat(format!(
                "type={:?} bpc={} bpp={} components={}",
                desc.pixel_type, desc.bits_per_component, desc.bits_per_pixel, desc.num_components
            ))),
        }
    }

    fn tight_source_row_bytes(desc: &BandDescriptor) -> Result<usize, BandError> {
        let min_bits_per_pixel = desc
            .bits_per_component
            .checked_mul(desc.num_components)
            .ok_or_else(|| BandError::InvalidGeometry("bpp overflow".into()))?;
        let effective_bpp = desc.bits_per_pixel.max(min_bits_per_pixel);
        let row_bits = desc
            .full_width
            .checked_mul(effective_bpp)
            .ok_or_else(|| BandError::InvalidGeometry("row bits overflow".into()))?;
        Ok((row_bits + 7) / 8)
    }

    pub fn append(&mut self, desc: BandDescriptor, data: &[u8]) -> Result<Vec<u8>, BandError> {
        if desc.full_width == 0 || desc.full_height == 0 || desc.data_num_rows == 0 {
            return Err(BandError::InvalidGeometry(
                "full_width, full_height, and data_num_rows must be > 0".into(),
            ));
        }
        let end_row = desc
            .data_start_row
            .checked_add(desc.data_num_rows)
            .ok_or_else(|| BandError::InvalidGeometry("row range overflow".into()))?;
        if end_row > desc.full_height {
            return Err(BandError::InvalidGeometry(format!(
                "band range {}..{} exceeds full_height {}",
                desc.data_start_row, end_row, desc.full_height
            )));
        }

        let target_fmt = Self::resolve_format(&desc)?;
        let min_src_rb = Self::tight_source_row_bytes(&desc)?;
        if desc.bytes_per_row < min_src_rb {
            return Err(BandError::InvalidGeometry(format!(
                "bytes_per_row {} < minimum {}",
                desc.bytes_per_row, min_src_rb
            )));
        }
        let needed = desc
            .data_num_rows
            .checked_mul(desc.bytes_per_row)
            .ok_or_else(|| BandError::InvalidGeometry("buffer size overflow".into()))?;
        if data.len() < needed {
            return Err(BandError::BufferTooShort {
                needed,
                actual: data.len(),
            });
        }

        let tight_rb = target_fmt.row_bytes(desc.full_width);
        match (self.width, self.height, self.format) {
            (None, None, None) => {
                self.width = Some(desc.full_width);
                self.height = Some(desc.full_height);
                self.format = Some(target_fmt);
                self.source_bytes_per_row = desc.bytes_per_row;
                self.source_bits_per_pixel = desc.bits_per_pixel;
                self.source_big_endian = desc.is_big_endian;
                self.source_num_components = desc.num_components;
                self.pixels = vec![0u8; tight_rb * desc.full_height];
                self.covered = vec![false; desc.full_height];
            }
            (Some(w), Some(h), Some(fmt)) => {
                if w != desc.full_width
                    || h != desc.full_height
                    || fmt != target_fmt
                    || self.source_num_components != desc.num_components
                    || self.source_big_endian != desc.is_big_endian
                {
                    return Err(BandError::GeometryMismatch(format!(
                        "expected {w}x{h} {fmt:?} comp={} be={}, got {}x{} {target_fmt:?} comp={} be={}",
                        self.source_num_components,
                        self.source_big_endian,
                        desc.full_width,
                        desc.full_height,
                        desc.num_components,
                        desc.is_big_endian
                    )));
                }
            }
            _ => unreachable!(),
        }

        let mut band_out = vec![0u8; tight_rb * desc.data_num_rows];
        let src_bytes_per_pixel = desc.bits_per_pixel / 8;

        for r in 0..desc.data_num_rows {
            let dst_row_idx = desc.data_start_row + r;
            if self.covered[dst_row_idx] {
                return Err(BandError::DuplicateRow(dst_row_idx));
            }
            let src_row = &data[r * desc.bytes_per_row..(r + 1) * desc.bytes_per_row];
            let out_slice = &mut band_out[r * tight_rb..(r + 1) * tight_rb];

            match (target_fmt, desc.num_components, desc.is_big_endian) {
                (NormalizedPixelFormat::Gray1, 1, _)
                | (NormalizedPixelFormat::Gray8, 1, _)
                | (NormalizedPixelFormat::Rgb8, 3, _) => {
                    out_slice.copy_from_slice(&src_row[..tight_rb]);
                }
                (NormalizedPixelFormat::Gray16Le, 1, false)
                | (NormalizedPixelFormat::Rgb16Le, 3, false) => {
                    out_slice.copy_from_slice(&src_row[..tight_rb]);
                }
                (NormalizedPixelFormat::Gray16Le, 1, true)
                | (NormalizedPixelFormat::Rgb16Le, 3, true) => {
                    for chunk in (0..tight_rb).step_by(2) {
                        out_slice[chunk] = src_row[chunk + 1];
                        out_slice[chunk + 1] = src_row[chunk];
                    }
                }
                (NormalizedPixelFormat::Rgb8, 4, _) => {
                    let stride = src_bytes_per_pixel.max(4);
                    for x in 0..desc.full_width {
                        let s = x * stride;
                        let d = x * 3;
                        out_slice[d] = src_row[s];
                        out_slice[d + 1] = src_row[s + 1];
                        out_slice[d + 2] = src_row[s + 2];
                    }
                }
                (NormalizedPixelFormat::Rgb16Le, 4, be) => {
                    let stride = src_bytes_per_pixel.max(8);
                    for x in 0..desc.full_width {
                        let s = x * stride;
                        let d = x * 6;
                        for c in 0..3 {
                            let off = s + c * 2;
                            if be {
                                out_slice[d + c * 2] = src_row[off + 1];
                                out_slice[d + c * 2 + 1] = src_row[off];
                            } else {
                                out_slice[d + c * 2] = src_row[off];
                                out_slice[d + c * 2 + 1] = src_row[off + 1];
                            }
                        }
                    }
                }
                _ => {
                    return Err(BandError::UnsupportedFormat("unexpected component layout".into()));
                }
            }

            let dst_off = dst_row_idx * tight_rb;
            self.pixels[dst_off..dst_off + tight_rb].copy_from_slice(out_slice);
            self.covered[dst_row_idx] = true;
            self.covered_count += 1;
        }

        self.bands_received += 1;
        Ok(band_out)
    }

    pub fn finalize(self) -> Result<AssembledImage, BandError> {
        let (Some(width), Some(height), Some(format)) = (self.width, self.height, self.format) else {
            return Err(BandError::NoBandsReceived);
        };
        if self.covered_count != height {
            return Err(BandError::IncompleteImage {
                received: self.covered_count,
                expected: height,
            });
        }
        Ok(AssembledImage {
            width,
            height,
            format,
            pixels: self.pixels,
            source_bytes_per_row: self.source_bytes_per_row,
            source_bits_per_pixel: self.source_bits_per_pixel,
            source_big_endian: self.source_big_endian,
            bands_received: self.bands_received,
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum IcaScanKind {
    Preview,
    FormalScan,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum IcaLifecycleState {
    Idle,
    OpeningSession,
    SelectingFlatbed,
    IdleOpen,
    Scanning(IcaScanKind),
    ClosingSession,
    Disconnected,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum IcaLifecycleError {
    Busy,
    Disconnected,
    TimedOut(String),
    Cancelled,
    InvalidTransition(String),
}

/// Pure-Rust mirror of `ICASessionCoordinator` lifecycle invariants.
#[derive(Clone, Debug)]
pub struct IcaSessionLifecycle {
    pub state: IcaLifecycleState,
    pub open_count: usize,
    pub close_count: usize,
    pub scan_count: usize,
    pub cancel_count: usize,
    pub flatbed_selected: bool,
}

impl Default for IcaSessionLifecycle {
    fn default() -> Self {
        Self::new()
    }
}

impl IcaSessionLifecycle {
    pub fn new() -> Self {
        Self {
            state: IcaLifecycleState::Idle,
            open_count: 0,
            close_count: 0,
            scan_count: 0,
            cancel_count: 0,
            flatbed_selected: false,
        }
    }

    pub fn begin_scan(&mut self, kind: IcaScanKind) -> Result<(), IcaLifecycleError> {
        match self.state {
            IcaLifecycleState::Idle | IcaLifecycleState::Disconnected => {
                self.state = IcaLifecycleState::OpeningSession;
                self.open_count += 1;
                Ok(())
            }
            IcaLifecycleState::IdleOpen => {
                if self.flatbed_selected {
                    self.state = IcaLifecycleState::Scanning(kind);
                    self.scan_count += 1;
                } else {
                    self.state = IcaLifecycleState::SelectingFlatbed;
                }
                Ok(())
            }
            _ => Err(IcaLifecycleError::Busy),
        }
    }

    pub fn on_session_opened(&mut self, next_kind: IcaScanKind) -> Result<(), IcaLifecycleError> {
        if self.state != IcaLifecycleState::OpeningSession {
            return Err(IcaLifecycleError::InvalidTransition("expected OpeningSession".into()));
        }
        if self.flatbed_selected {
            self.state = IcaLifecycleState::Scanning(next_kind);
            self.scan_count += 1;
        } else {
            self.state = IcaLifecycleState::SelectingFlatbed;
        }
        Ok(())
    }

    pub fn on_flatbed_selected(&mut self, next_kind: IcaScanKind) -> Result<(), IcaLifecycleError> {
        if self.state != IcaLifecycleState::SelectingFlatbed {
            return Err(IcaLifecycleError::InvalidTransition("expected SelectingFlatbed".into()));
        }
        self.flatbed_selected = true;
        self.state = IcaLifecycleState::Scanning(next_kind);
        self.scan_count += 1;
        Ok(())
    }

    pub fn on_scan_completed(&mut self) -> Result<(), IcaLifecycleError> {
        match self.state {
            IcaLifecycleState::Scanning(_) => {
                // Keep session open so Preview -> Formal Scan reuses the open session.
                self.state = IcaLifecycleState::IdleOpen;
                Ok(())
            }
            _ => Err(IcaLifecycleError::InvalidTransition("expected Scanning".into())),
        }
    }

    pub fn cancel_active(&mut self) -> Result<(), IcaLifecycleError> {
        self.cancel_count += 1;
        match self.state {
            IcaLifecycleState::Scanning(_) => {
                self.state = IcaLifecycleState::IdleOpen;
                Err(IcaLifecycleError::Cancelled)
            }
            IcaLifecycleState::OpeningSession | IcaLifecycleState::SelectingFlatbed => {
                self.state = IcaLifecycleState::Idle;
                self.flatbed_selected = false;
                Err(IcaLifecycleError::Cancelled)
            }
            _ => Ok(()),
        }
    }

    pub fn on_timeout(&mut self, phase: &str) -> IcaLifecycleError {
        match self.state {
            IcaLifecycleState::Scanning(_) => self.state = IcaLifecycleState::IdleOpen,
            _ => {
                self.state = IcaLifecycleState::Idle;
                self.flatbed_selected = false;
            }
        }
        IcaLifecycleError::TimedOut(phase.to_string())
    }

    pub fn on_device_removed(&mut self) -> Option<IcaLifecycleError> {
        let was_active = matches!(
            self.state,
            IcaLifecycleState::OpeningSession
                | IcaLifecycleState::SelectingFlatbed
                | IcaLifecycleState::Scanning(_)
                | IcaLifecycleState::ClosingSession
        );
        self.state = IcaLifecycleState::Disconnected;
        self.flatbed_selected = false;
        if was_active {
            Some(IcaLifecycleError::Disconnected)
        } else {
            None
        }
    }

    pub fn begin_close(&mut self) {
        if self.state != IcaLifecycleState::Idle && self.state != IcaLifecycleState::Disconnected {
            self.state = IcaLifecycleState::ClosingSession;
            self.close_count += 1;
        }
    }

    pub fn on_session_closed(&mut self) {
        self.state = IcaLifecycleState::Idle;
        self.flatbed_selected = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn padded_out_of_order_rgb8_bands_strip_padding() {
        let mut a = BandAssembler::new();
        let w = 17usize;
        let h = 6usize;
        let bpr = 64usize; // padded beyond 17*3 = 51

        // Band 1 (rows 3..6) arrives first, band 0 (rows 0..3) arrives second.
        let mut b1 = vec![0xEEu8; 3 * bpr];
        for r in 0..3 {
            let y = 3 + r;
            for x in 0..w {
                let i = r * bpr + x * 3;
                b1[i] = y as u8;
                b1[i + 1] = x as u8;
                b1[i + 2] = (y * 10 + x) as u8;
            }
        }
        a.append(
            BandDescriptor {
                full_width: w,
                full_height: h,
                bytes_per_row: bpr,
                bits_per_component: 8,
                bits_per_pixel: 24,
                num_components: 3,
                is_big_endian: false,
                pixel_type: BandPixelType::Rgb,
                data_start_row: 3,
                data_num_rows: 3,
            },
            &b1,
        )
        .unwrap();

        let mut b0 = vec![0xAAu8; 3 * bpr];
        for r in 0..3 {
            let y = r;
            for x in 0..w {
                let i = r * bpr + x * 3;
                b0[i] = y as u8;
                b0[i + 1] = x as u8;
                b0[i + 2] = (y * 10 + x) as u8;
            }
        }
        a.append(
            BandDescriptor {
                full_width: w,
                full_height: h,
                bytes_per_row: bpr,
                bits_per_component: 8,
                bits_per_pixel: 24,
                num_components: 3,
                is_big_endian: false,
                pixel_type: BandPixelType::Rgb,
                data_start_row: 0,
                data_num_rows: 3,
            },
            &b0,
        )
        .unwrap();

        let img = a.finalize().unwrap();
        assert_eq!(img.width, 17);
        assert_eq!(img.height, 6);
        assert_eq!(img.pixels.len(), 17 * 6 * 3);
        assert_eq!(img.source_bytes_per_row, 64);
        for y in 0..h {
            for x in 0..w {
                let i = (y * w + x) * 3;
                assert_eq!(
                    &img.pixels[i..i + 3],
                    &[y as u8, x as u8, (y * 10 + x) as u8]
                );
            }
        }
    }

    #[test]
    fn rgbx_16bit_big_endian_normalizes_to_tight_rgb16_le() {
        let mut a = BandAssembler::new();
        let w = 5usize;
        let h = 2usize;
        let bpr = 48usize; // padded beyond 5*8 = 40
        let mut buf = vec![0xCCu8; h * bpr];
        for y in 0..h {
            for x in 0..w {
                let off = y * bpr + x * 8;
                let r = (0x1000u16 + y as u16 * 0x0100 + x as u16).to_be_bytes();
                let g = (0x2000u16 + x as u16 * 3).to_be_bytes();
                let b = (0x3000u16 + y as u16 * 7).to_be_bytes();
                buf[off..off + 2].copy_from_slice(&r);
                buf[off + 2..off + 4].copy_from_slice(&g);
                buf[off + 4..off + 6].copy_from_slice(&b);
                buf[off + 6..off + 8].copy_from_slice(&[0xFF, 0xFF]); // dummy X
            }
        }
        a.append(
            BandDescriptor {
                full_width: w,
                full_height: h,
                bytes_per_row: bpr,
                bits_per_component: 16,
                bits_per_pixel: 64,
                num_components: 4,
                is_big_endian: true,
                pixel_type: BandPixelType::Rgb,
                data_start_row: 0,
                data_num_rows: h,
            },
            &buf,
        )
        .unwrap();
        let img = a.finalize().unwrap();
        assert_eq!(img.format, NormalizedPixelFormat::Rgb16Le);
        assert_eq!(img.pixels.len(), w * h * 6);
        let p0 = u16::from_le_bytes([img.pixels[0], img.pixels[1]]);
        let p1 = u16::from_le_bytes([img.pixels[2], img.pixels[3]]);
        let p2 = u16::from_le_bytes([img.pixels[4], img.pixels[5]]);
        assert_eq!((p0, p1, p2), (0x1000, 0x2000, 0x3000));
    }

    #[test]
    fn gap_overflow_and_duplicate_rows_are_rejected() {
        let mut a = BandAssembler::new();
        let desc = BandDescriptor {
            full_width: 4,
            full_height: 6,
            bytes_per_row: 12,
            bits_per_component: 8,
            bits_per_pixel: 24,
            num_components: 3,
            is_big_endian: false,
            pixel_type: BandPixelType::Rgb,
            data_start_row: 0,
            data_num_rows: 2,
        };
        a.append(desc, &vec![1u8; 24]).unwrap();
        // Duplicate row 0
        assert!(matches!(a.append(desc, &vec![1u8; 24]), Err(BandError::DuplicateRow(0))));
        // Overflow past height
        let mut ov = desc;
        ov.data_start_row = 5;
        ov.data_num_rows = 2;
        assert!(matches!(a.append(ov, &vec![1u8; 24]), Err(BandError::InvalidGeometry(_))));
        // Truncated finish (only 2 of 6 rows)
        assert!(matches!(
            a.finalize(),
            Err(BandError::IncompleteImage { received: 2, expected: 6 })
        ));
    }

    #[test]
    fn gray1_padded_rows_strip_to_packed_bytes() {
        let mut a = BandAssembler::new();
        let w = 10usize; // tight = 2 bytes/row
        let bpr = 8usize;
        let mut buf = vec![0xFFu8; 2 * bpr];
        buf[0] = 0b1010_1010;
        buf[1] = 0b1100_0000;
        buf[bpr] = 0b0101_0101;
        buf[bpr + 1] = 0b0011_0000;
        a.append(
            BandDescriptor {
                full_width: w,
                full_height: 2,
                bytes_per_row: bpr,
                bits_per_component: 1,
                bits_per_pixel: 1,
                num_components: 1,
                is_big_endian: false,
                pixel_type: BandPixelType::Bw1,
                data_start_row: 0,
                data_num_rows: 2,
            },
            &buf,
        )
        .unwrap();
        let img = a.finalize().unwrap();
        assert_eq!(img.pixels, vec![0b1010_1010, 0b1100_0000, 0b0101_0101, 0b0011_0000]);
    }

    #[test]
    fn ica_lifecycle_preview_scan_close_disconnect_cancel_timeout() {
        let mut lc = IcaSessionLifecycle::new();
        // Preview (opens session & selects flatbed)
        lc.begin_scan(IcaScanKind::Preview).unwrap();
        lc.on_session_opened(IcaScanKind::Preview).unwrap();
        lc.on_flatbed_selected(IcaScanKind::Preview).unwrap();
        lc.on_scan_completed().unwrap();
        assert_eq!(lc.state, IcaLifecycleState::IdleOpen);
        assert_eq!(lc.open_count, 1);

        // Formal scan reuses open session
        lc.begin_scan(IcaScanKind::FormalScan).unwrap();
        assert_eq!(lc.state, IcaLifecycleState::Scanning(IcaScanKind::FormalScan));
        assert_eq!(lc.open_count, 1);
        assert_eq!(lc.scan_count, 2);
        lc.on_scan_completed().unwrap();

        // Explicit close
        lc.begin_close();
        lc.on_session_closed();
        assert_eq!(lc.state, IcaLifecycleState::Idle);
        assert_eq!(lc.close_count, 1);

        // Re-open, cancel idempotently, retry
        lc.begin_scan(IcaScanKind::FormalScan).unwrap();
        lc.on_session_opened(IcaScanKind::FormalScan).unwrap();
        lc.on_flatbed_selected(IcaScanKind::FormalScan).unwrap();
        assert_eq!(lc.cancel_active(), Err(IcaLifecycleError::Cancelled));
        assert!(lc.cancel_active().is_ok()); // idempotent
        assert_eq!(lc.state, IcaLifecycleState::IdleOpen);
        lc.begin_scan(IcaScanKind::FormalScan).unwrap();
        lc.on_scan_completed().unwrap();

        // Mid-scan timeout
        lc.begin_scan(IcaScanKind::FormalScan).unwrap();
        assert_eq!(
            lc.on_timeout("scanInactivity"),
            IcaLifecycleError::TimedOut("scanInactivity".into())
        );

        // Mid-scan disconnect
        lc.begin_scan(IcaScanKind::FormalScan).unwrap();
        assert_eq!(lc.on_device_removed(), Some(IcaLifecycleError::Disconnected));
        assert_eq!(lc.state, IcaLifecycleState::Disconnected);
    }
}
