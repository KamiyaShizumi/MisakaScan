//! Zero-dependency core library for MISAKA Scan macOS Apple Silicon rebuild.
//!
//! All modules are clean-room Rust implementations derived from MISAKA Scan's
//! self-authored Windows logic and statically verified V550 protocol facts.
//! No proprietary Epson binaries are bundled or required.

pub mod band_layout;
pub mod bmp_writer;
pub mod branding;
pub mod checksum;
pub mod deflate;
pub mod ffi;
pub mod installer_plan;
pub mod lzw;
pub mod mosaic;
pub mod png_writer;
pub mod preview_bounds;
pub mod simulator;
pub mod tiff_writer;
pub mod v550_protocol;

pub const CORE_VERSION: &str = env!("CARGO_PKG_VERSION");
