//! Statically verified clean-room Epson Perfection V550 Photo (`04B8:013B`) USB protocol
//! and capture state machine.
//!
//! All wire prefixes and status bitfields below are grounded in read-only REA/Ghidra 12.1.4
//! analysis of `.agent-work/extracted/cab/ModUsd.cab/EsxuinEB.dll` (SHA-256
//! `0265cf7790d8d0f9c38fead6071b550c65da0c328f0f5c288295adc7314314ca`) and `esxw2ud.dll`:
//!
//! - `ev_58ba80a410a131ebcbdca30b847296709d3f9dd9c7deac9a289c16dc717c67e6`:
//!   - `FUN_18001fa60` sends ESC prefix `0x1B` + cmd byte (optional ACK `0x06`).
//!   - `FUN_18001fae0` sends RS  prefix `0x1E` + cmd byte (optional ACK `0x06`).
//!   - `FUN_18001fcc0` loops `[0x1B, 0x03]` until `(status[0] & 0x42) == 0`.
//!   - `FUN_180020600` decodes `status[0] & 0x80` (fatal) and `status[1] & 0x03` (option).
//!   - `FUN_1800231e0` maps `status[1] & 0x07`: `1 -> 0`, `2 -> 2`, else `1`.
//!   - `FUN_180020680` soft-resets with `[0x1B, 0x40]` (ACK `0x06`), then polls ready.
//! - `ev_ad5ed6b376a34efca866c47c888ba28b0422f8ca672ea3b6b8463c20855bf1c0`:
//!   - `FUN_180009bf0` (`FS I`) queries `[0x1E, 0x9F]` -> 1 B and `[0x1B, 0x13]` -> 28 B.
//!     Static capabilities report command level `"D2"`, max resolution `6400` DPI (`0x1900`),
//!     min `100` DPI, flatbed max `54,400 x 74,880` (`8.5 x 11.7` in), 16 bits/channel.
//!   - `FUN_180009de0` (`FS S`) queries `[0x1E, 0x53]` -> 42 B parameter/state block.
//!   - `FUN_180009a80` (`FS F`) polls `[0x1E, 0x65]` (1 B fault) and `[0x1E, 0xA1]` (when idle).
//! - `ev_c77e47c1426d81a4937733d9bff5b00c66f15bc2180eaed8cb084d66611f10a4`:
//!   - `FUN_180007bd0` sends `[0x1E, 0x18]` (hardware abort/cancel), waits 2000 ms, reads 1 B.
//! - `ev_f6f972e044acc93e93ac62779754a2b9f024d7d144f64a0c68dd8095fd43ef8a`:
//!   - `FUN_18001fc00` sends `[0x1E, 0xA1]`, reads 1 B, masks `& 0x13`.
//!   - `FUN_18001fbb0` sends `[0x1E, 0x65]`, reads 1 B.
//!   - `FUN_1800201f0` sends `[0x1E, 0x53]`, reads 42 B.
//! - `esxw2ud.dll!0x1800329e0`: volatile RAM firmware download (`[0x1B, 0x06]`, LE32 len,
//!   `0xFFF0` chunks, 1 B additive checksum, `[0x1B, 0x16]`, `[0x80]`).
//! - `EsxuinEB.dll!0x1800230b0`: RTC sync `[0x1E, 0xE1]` (ACK `0x06`) -> 6 B payload -> 1 B reply.
//!
//! IMPORTANT: Low-level motor/lamp/CCD/shading acquisition opcodes inside `FUN_180007fa0`,
//! `FUN_180029ce0..0x180029ed0`, and `FUN_180007a70` are NOT yet live-captured or verified
//! and are deliberately NOT guessed or emitted here.

use std::collections::VecDeque;

use crate::checksum::sha256_hex;

pub const USB_VID_EPSON: u16 = 0x04B8;
pub const USB_PID_V550: u16 = 0x013B;

pub const FIRMWARE_EXPECTED_LEN: usize = 65_793;
pub const FIRMWARE_HEADER_LEN: usize = 256;
pub const FIRMWARE_PAYLOAD_LEN: usize = 65_537;
pub const FIRMWARE_MAGIC: &[u8; 4] = b"EDLA";
pub const FIRMWARE_CHUNK_LEN: usize = 0xFFF0;
pub const FIRMWARE_KNOWN_SHA256: &str =
    "112667671c0c00c1b474901c0c945a5d50c26e817cf356698f8ccb361c32ee31";

pub const ACK: u8 = 0x06;
/// ESC (`0x1B`) commands (`FUN_18001fa60`)
pub const CMD_BOOT_STATUS: [u8; 2] = [0x1B, 0x03];
pub const CMD_FW_BEGIN: [u8; 2] = [0x1B, 0x06];
pub const CMD_FW_COMMIT: [u8; 2] = [0x1B, 0x16];
pub const CMD_FW_ACTIVATE: [u8; 1] = [0x80];
pub const CMD_STATUS_13: [u8; 2] = [0x1B, 0x13];
pub const CMD_SOFT_RESET: [u8; 2] = [0x1B, 0x40];

/// RS (`0x1E`) commands (`FUN_18001fae0`)
/// FIXED in Phase 2: `0x9F` and `0xE1` use RS prefix `0x1E`, NOT ESC `0x1B`.
pub const CMD_ABORT_SCAN_18: [u8; 2] = [0x1E, 0x18];
pub const CMD_PARAM_STATE_53: [u8; 2] = [0x1E, 0x53];
pub const CMD_EXT_FAULT_65: [u8; 2] = [0x1E, 0x65];
pub const CMD_STATUS_9F: [u8; 2] = [0x1E, 0x9F];
pub const CMD_BUTTON_EVENT_A1: [u8; 2] = [0x1E, 0xA1];
pub const CMD_RTC_SYNC: [u8; 2] = [0x1E, 0xE1];

/// Static FS I capabilities confirmed in `EsxuinEB.dll!0x180009bf0`.
pub const FSI_COMMAND_LEVEL: &str = "D2";
pub const FSI_MAX_RESOLUTION_DPI: u32 = 6400;
pub const FSI_MIN_RESOLUTION_DPI: u32 = 100;
pub const FSI_FLATBED_MAX_X_UNITS: u32 = 54_400;
pub const FSI_FLATBED_MAX_Y_UNITS: u32 = 74_880;
pub const FSI_BITS_PER_CHANNEL: u8 = 16;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ProtocolError {
    InvalidFirmware(String),
    UnexpectedAck(u8),
    ShortRead { expected: usize, got: usize },
    BusyTimeout { polls: usize, last_raw: [u8; 2] },
    HardwareFatal { source: &'static str, raw: u8 },
    InvalidState { expected: &'static str, actual: String },
    Io(String),
    RawScanProtocolPendingCapture,
}

impl std::fmt::Display for ProtocolError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidFirmware(s) => write!(f, "invalid firmware: {s}"),
            Self::UnexpectedAck(b) => write!(f, "expected ACK 0x06, got 0x{b:02x}"),
            Self::ShortRead { expected, got } => {
                write!(f, "short read: expected {expected}, got {got}")
            }
            Self::BusyTimeout { polls, last_raw } => write!(
                f,
                "scanner remained busy after {polls} polls (last status: 0x{:02x} 0x{:02x})",
                last_raw[0], last_raw[1]
            ),
            Self::HardwareFatal { source, raw } => {
                write!(f, "hardware fatal flag reported by {source}: 0x{raw:02x}")
            }
            Self::InvalidState { expected, actual } => {
                write!(f, "invalid state transition: expected {expected}, got {actual}")
            }
            Self::Io(s) => write!(f, "USB I/O error: {s}"),
            Self::RawScanProtocolPendingCapture => write!(
                f,
                "raw USB scan acquisition opcodes for V550 (04B8:013B) are pending live protocol capture"
            ),
        }
    }
}

pub trait UsbPipe {
    fn write_bulk(&mut self, data: &[u8], timeout_ms: u32) -> Result<usize, ProtocolError>;
    fn read_bulk(&mut self, buf: &mut [u8], timeout_ms: u32) -> Result<usize, ProtocolError>;
}

/// Decoded 2-byte response to `[0x1B, 0x03]` (`FUN_18001fb60`, `1fcc0`, `20600`, `231e0`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct V550BootStatus {
    pub raw: [u8; 2],
    pub firmware_loaded: bool,
    pub busy: bool,
    pub fatal_error: bool,
    pub cancel_or_cover: bool,
    pub mode_flag_08: bool,
    pub option_attached: bool,
    pub option_unit_code: u8,
}

pub fn decode_boot_status(raw: [u8; 2]) -> V550BootStatus {
    let s0 = raw[0];
    let s1 = raw[1];
    let unit_raw = s1 & 0x07;
    let option_unit_code = if unit_raw == 1 {
        0
    } else if unit_raw == 2 {
        2
    } else {
        1
    };
    V550BootStatus {
        raw,
        firmware_loaded: (s0 & 0x10) != 0,
        busy: (s0 & 0x42) != 0,
        fatal_error: (s0 & 0x80) != 0,
        cancel_or_cover: (s0 & 0x01) != 0,
        mode_flag_08: (s0 & 0x08) != 0,
        option_attached: (s1 & 0x03) != 0,
        option_unit_code,
    }
}

/// Decoded 1-byte response to `[0x1E, 0x65]` (`FUN_18001fbb0`, `FUN_180009a80`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct V550ExtFault {
    pub raw: u8,
    pub fatal_bit_02: bool,
    pub fatal_bit_10: bool,
    pub is_fatal: bool,
}

pub fn decode_ext_fault_65(raw: u8) -> V550ExtFault {
    let fatal_bit_02 = (raw & 0x02) != 0;
    let fatal_bit_10 = (raw & 0x10) != 0;
    V550ExtFault {
        raw,
        fatal_bit_02,
        fatal_bit_10,
        is_fatal: fatal_bit_02 || fatal_bit_10,
    }
}

/// Hardware identity from `[0x1E, 0x9F]` (1 B) and `[0x1B, 0x13]` (28 B).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct V550HardwareIdentity {
    pub status_9f: u8,
    pub raw_13: [u8; 28],
    pub model_ascii: String,
}

pub fn extract_identity_ascii(raw_13: &[u8]) -> String {
    if raw_13.len() <= 8 {
        return String::new();
    }
    let slice = &raw_13[8..raw_13.len().min(28)];
    let mut s = String::new();
    for &b in slice {
        if (0x20..=0x7E).contains(&b) {
            s.push(b as char);
        }
    }
    s.trim().to_string()
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct V550PostBootDiagnostics {
    pub boot_status: V550BootStatus,
    pub identity: V550HardwareIdentity,
    pub param_state_53: [u8; 42],
    pub ext_fault_65: V550ExtFault,
    pub button_event_a1: Option<u8>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FirmwareSummary {
    pub total_len: usize,
    pub payload_len: usize,
    pub magic_ok: bool,
    pub sha256: String,
    pub matches_known_v550_hash: bool,
    pub computed_checksum: u8,
    pub embedded_last_byte: u8,
    pub checksum_matches_file: bool,
}

#[derive(Clone, Debug)]
pub struct ValidatedFirmware {
    pub summary: FirmwareSummary,
    /// Transient 65,537-byte volatile transfer buffer (last byte = computed checksum).
    /// Source file on disk is never modified.
    pub transfer_payload: Vec<u8>,
}

/// Validates a user-supplied local `esfweb.bin` in memory without modifying or bundling it.
pub fn validate_byo_firmware(bytes: &[u8]) -> Result<ValidatedFirmware, ProtocolError> {
    if bytes.len() != FIRMWARE_EXPECTED_LEN {
        return Err(ProtocolError::InvalidFirmware(format!(
            "expected {FIRMWARE_EXPECTED_LEN} bytes, got {}",
            bytes.len()
        )));
    }
    let magic_ok = &bytes[0..4] == FIRMWARE_MAGIC;
    if !magic_ok {
        return Err(ProtocolError::InvalidFirmware(
            "missing EDLA 4-byte firmware header magic".into(),
        ));
    }
    let sha256 = sha256_hex(bytes);
    let mut payload = bytes[FIRMWARE_HEADER_LEN..].to_vec();
    debug_assert_eq!(payload.len(), FIRMWARE_PAYLOAD_LEN);

    let computed_checksum = payload[..FIRMWARE_PAYLOAD_LEN - 1]
        .iter()
        .fold(0u8, |acc, &b| acc.wrapping_add(b));
    let embedded_last_byte = payload[FIRMWARE_PAYLOAD_LEN - 1];
    let checksum_matches_file = computed_checksum == embedded_last_byte;
    payload[FIRMWARE_PAYLOAD_LEN - 1] = computed_checksum;

    Ok(ValidatedFirmware {
        summary: FirmwareSummary {
            total_len: bytes.len(),
            payload_len: payload.len(),
            magic_ok,
            matches_known_v550_hash: sha256 == FIRMWARE_KNOWN_SHA256,
            sha256,
            computed_checksum,
            embedded_last_byte,
            checksum_matches_file,
        },
        transfer_payload: payload,
    })
}

fn read_exact<P: UsbPipe>(
    pipe: &mut P,
    out: &mut [u8],
    timeout_ms: u32,
) -> Result<(), ProtocolError> {
    let n = pipe.read_bulk(out, timeout_ms)?;
    if n < out.len() {
        return Err(ProtocolError::ShortRead {
            expected: out.len(),
            got: n,
        });
    }
    Ok(())
}

fn expect_ack<P: UsbPipe>(pipe: &mut P, timeout_ms: u32) -> Result<(), ProtocolError> {
    let mut ack = [0u8; 1];
    read_exact(pipe, &mut ack, timeout_ms)?;
    if ack[0] != ACK {
        return Err(ProtocolError::UnexpectedAck(ack[0]));
    }
    Ok(())
}

/// Sends `[0x1B, 0x03]` and decodes all statically verified status bits.
pub fn query_boot_status<P: UsbPipe>(
    pipe: &mut P,
    timeout_ms: u32,
) -> Result<V550BootStatus, ProtocolError> {
    pipe.write_bulk(&CMD_BOOT_STATUS, timeout_ms)?;
    let mut raw = [0u8; 2];
    read_exact(pipe, &mut raw, timeout_ms)?;
    Ok(decode_boot_status(raw))
}

/// Uploads volatile RAM firmware following `esxw2ud.dll!0x1800329e0` byte-for-byte.
pub fn upload_volatile_firmware<P: UsbPipe>(
    pipe: &mut P,
    fw: &ValidatedFirmware,
    timeout_ms: u32,
) -> Result<(), ProtocolError> {
    pipe.write_bulk(&CMD_FW_BEGIN, timeout_ms)?;
    expect_ack(pipe, timeout_ms)?;

    let len_le = (fw.transfer_payload.len() as u32).to_le_bytes();
    pipe.write_bulk(&len_le, timeout_ms)?;

    let main_body = &fw.transfer_payload[..fw.transfer_payload.len() - 1];
    for chunk in main_body.chunks(FIRMWARE_CHUNK_LEN) {
        pipe.write_bulk(chunk, timeout_ms)?;
    }
    let checksum_byte = &fw.transfer_payload[fw.transfer_payload.len() - 1..];
    pipe.write_bulk(checksum_byte, timeout_ms)?;
    expect_ack(pipe, timeout_ms)?;

    pipe.write_bulk(&CMD_FW_COMMIT, timeout_ms)?;
    expect_ack(pipe, timeout_ms)?;

    pipe.write_bulk(&CMD_FW_ACTIVATE, timeout_ms)?;
    expect_ack(pipe, timeout_ms)?;
    Ok(())
}

/// Builds the 6-byte RTC sync payload verified from `EsxuinEB.dll!0x1800230b0`.
pub fn build_rtc_sync_payload(unix_seconds: i64) -> [u8; 6] {
    let mut t = unix_seconds;
    if t > 0x03C2_66FF {
        t -= 0x03C2_6700;
    }
    let ticks = ((t.rem_euclid(0x0786_1F80)) / 0x0E10 + 0x18) as u32;
    let le = ticks.to_le_bytes();
    [0x0B, 0x00, le[0], le[1], le[2], le[3]]
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PostBootStatus {
    pub status_9f: u8,
    pub status_13: [u8; 28],
}

/// Safe post-boot identity probe verified from `EsxuinEB.dll!0x180009bf0`.
pub fn probe_post_boot_status<P: UsbPipe>(
    pipe: &mut P,
    timeout_ms: u32,
) -> Result<PostBootStatus, ProtocolError> {
    pipe.write_bulk(&CMD_STATUS_9F, timeout_ms)?;
    let mut s9f = [0u8; 1];
    read_exact(pipe, &mut s9f, timeout_ms)?;

    pipe.write_bulk(&CMD_STATUS_13, timeout_ms)?;
    let mut s13 = [0u8; 28];
    read_exact(pipe, &mut s13, timeout_ms)?;

    Ok(PostBootStatus {
        status_9f: s9f[0],
        status_13: s13,
    })
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum V550SessionState {
    Disconnected,
    Attached,
    BootStatusChecked,
    FirmwareUploading,
    FirmwareReady,
    PostBootProbed,
    Resetting,
    Cancelling,
    AcquisitionGated,
    Faulted,
}

/// Verified V550 USB session state machine. Never emits unverified scan/motor/lamp commands.
#[derive(Clone, Debug)]
pub struct V550SessionStateMachine {
    pub state: V550SessionState,
    pub last_boot_status: Option<V550BootStatus>,
    pub last_ext_fault: Option<V550ExtFault>,
    pub busy_polls_used: usize,
    pub uploaded_firmware_this_session: bool,
}

impl Default for V550SessionStateMachine {
    fn default() -> Self {
        Self::new()
    }
}

impl V550SessionStateMachine {
    pub fn new() -> Self {
        Self {
            state: V550SessionState::Attached,
            last_boot_status: None,
            last_ext_fault: None,
            busy_polls_used: 0,
            uploaded_firmware_this_session: false,
        }
    }

    pub fn check_boot_status<P: UsbPipe>(
        &mut self,
        pipe: &mut P,
        timeout_ms: u32,
    ) -> Result<V550BootStatus, ProtocolError> {
        let st = query_boot_status(pipe, timeout_ms)?;
        self.last_boot_status = Some(st);
        if st.fatal_error {
            self.state = V550SessionState::Faulted;
            return Err(ProtocolError::HardwareFatal {
                source: "ESC 0x03",
                raw: st.raw[0],
            });
        }
        self.state = if st.firmware_loaded {
            V550SessionState::FirmwareReady
        } else {
            V550SessionState::BootStatusChecked
        };
        Ok(st)
    }

    pub fn poll_until_ready<P: UsbPipe>(
        &mut self,
        pipe: &mut P,
        max_polls: usize,
        timeout_ms: u32,
    ) -> Result<V550BootStatus, ProtocolError> {
        let limit = max_polls.max(1);
        let mut last = [0u8; 2];
        for i in 1..=limit {
            self.busy_polls_used += 1;
            let st = query_boot_status(pipe, timeout_ms)?;
            self.last_boot_status = Some(st);
            last = st.raw;
            if st.fatal_error {
                self.state = V550SessionState::Faulted;
                return Err(ProtocolError::HardwareFatal {
                    source: "ESC 0x03",
                    raw: st.raw[0],
                });
            }
            if !st.busy {
                return Ok(st);
            }
            if i == limit {
                break;
            }
        }
        Err(ProtocolError::BusyTimeout {
            polls: limit,
            last_raw: last,
        })
    }

    /// Uploads volatile RAM firmware only if the device has not already loaded it.
    pub fn upload_firmware_if_needed<P: UsbPipe>(
        &mut self,
        pipe: &mut P,
        fw: &ValidatedFirmware,
        timeout_ms: u32,
    ) -> Result<bool, ProtocolError> {
        if self.state == V550SessionState::Faulted {
            return Err(ProtocolError::InvalidState {
                expected: "non-faulted",
                actual: format!("{:?}", self.state),
            });
        }
        let st = match self.last_boot_status {
            Some(s) => s,
            None => self.check_boot_status(pipe, timeout_ms)?,
        };
        if st.firmware_loaded {
            self.state = V550SessionState::FirmwareReady;
            return Ok(false);
        }
        self.state = V550SessionState::FirmwareUploading;
        match upload_volatile_firmware(pipe, fw, timeout_ms) {
            Ok(()) => {
                self.uploaded_firmware_this_session = true;
                self.state = V550SessionState::FirmwareReady;
                Ok(true)
            }
            Err(err) => {
                self.state = V550SessionState::Faulted;
                Err(err)
            }
        }
    }

    /// Sends `[0x1E, 0xE1]` (expects ACK `0x06`), 6-byte RTC payload, and reads 1-byte reply.
    pub fn sync_rtc<P: UsbPipe>(
        &mut self,
        pipe: &mut P,
        unix_seconds: i64,
        timeout_ms: u32,
    ) -> Result<u8, ProtocolError> {
        pipe.write_bulk(&CMD_RTC_SYNC, timeout_ms)?;
        expect_ack(pipe, timeout_ms)?;
        let payload = build_rtc_sync_payload(unix_seconds);
        pipe.write_bulk(&payload, timeout_ms)?;
        let mut reply = [0u8; 1];
        read_exact(pipe, &mut reply, timeout_ms)?;
        Ok(reply[0])
    }

    /// Runs verified read-only post-boot probes: ready poll, `[0x1E, 0x9F]`, `[0x1B, 0x13]`,
    /// `[0x1E, 0x53]` (42 B), `[0x1E, 0x65]` (1 B), and `[0x1E, 0xA1]` (only when idle).
    pub fn run_safe_diagnostics<P: UsbPipe>(
        &mut self,
        pipe: &mut P,
        max_ready_polls: usize,
        timeout_ms: u32,
    ) -> Result<V550PostBootDiagnostics, ProtocolError> {
        let boot_status = self.poll_until_ready(pipe, max_ready_polls, timeout_ms)?;
        let id_raw = probe_post_boot_status(pipe, timeout_ms)?;
        let model_ascii = extract_identity_ascii(&id_raw.status_13);

        pipe.write_bulk(&CMD_PARAM_STATE_53, timeout_ms)?;
        let mut state_53 = [0u8; 42];
        read_exact(pipe, &mut state_53, timeout_ms)?;

        pipe.write_bulk(&CMD_EXT_FAULT_65, timeout_ms)?;
        let mut f65_raw = [0u8; 1];
        read_exact(pipe, &mut f65_raw, timeout_ms)?;
        let ext_fault = decode_ext_fault_65(f65_raw[0]);
        self.last_ext_fault = Some(ext_fault);

        // Per FUN_180009a80, button register [0x1E, 0xA1] is queried only when (s0 & 0xC2) == 0.
        let button_event_a1 = if (boot_status.raw[0] & 0xC2) == 0 {
            pipe.write_bulk(&CMD_BUTTON_EVENT_A1, timeout_ms)?;
            let mut btn = [0u8; 1];
            read_exact(pipe, &mut btn, timeout_ms)?;
            Some(btn[0] & 0x13)
        } else {
            None
        };

        if ext_fault.is_fatal {
            self.state = V550SessionState::Faulted;
            return Err(ProtocolError::HardwareFatal {
                source: "RS 0x65",
                raw: ext_fault.raw,
            });
        }

        self.state = V550SessionState::PostBootProbed;
        Ok(V550PostBootDiagnostics {
            boot_status,
            identity: V550HardwareIdentity {
                status_9f: id_raw.status_9f,
                raw_13: id_raw.status_13,
                model_ascii,
            },
            param_state_53: state_53,
            ext_fault_65: ext_fault,
            button_event_a1,
        })
    }

    /// Sends `[0x1B, 0x40]` soft reset (`FUN_180020680`), expects ACK, then polls ready.
    pub fn soft_reset<P: UsbPipe>(
        &mut self,
        pipe: &mut P,
        max_ready_polls: usize,
        timeout_ms: u32,
    ) -> Result<V550BootStatus, ProtocolError> {
        self.state = V550SessionState::Resetting;
        pipe.write_bulk(&CMD_SOFT_RESET, timeout_ms)?;
        expect_ack(pipe, timeout_ms)?;
        let st = self.poll_until_ready(pipe, max_ready_polls, timeout_ms)?;
        self.state = if st.firmware_loaded {
            V550SessionState::FirmwareReady
        } else {
            V550SessionState::BootStatusChecked
        };
        Ok(st)
    }

    /// Sends `[0x1E, 0x18]` abort (`FUN_180007bd0`), runs injectable wait, reads 1 B, polls ready.
    pub fn abort_active_scan<P: UsbPipe, F: FnOnce(u32)>(
        &mut self,
        pipe: &mut P,
        wait_ms: F,
        max_ready_polls: usize,
        timeout_ms: u32,
    ) -> Result<(u8, V550BootStatus), ProtocolError> {
        self.state = V550SessionState::Cancelling;
        pipe.write_bulk(&CMD_ABORT_SCAN_18, timeout_ms)?;
        wait_ms(2000);
        let mut reply = [0u8; 1];
        read_exact(pipe, &mut reply, timeout_ms)?;
        let st = self.poll_until_ready(pipe, max_ready_polls, timeout_ms)?;
        self.state = if st.firmware_loaded {
            V550SessionState::FirmwareReady
        } else {
            V550SessionState::BootStatusChecked
        };
        Ok((reply[0], st))
    }

    /// Explicit gate preventing emission of unverified motor/lamp/CCD scan opcodes.
    pub fn request_raw_acquisition(&mut self) -> Result<(), ProtocolError> {
        self.state = V550SessionState::AcquisitionGated;
        Err(ProtocolError::RawScanProtocolPendingCapture)
    }
}

/// Host-side band-streaming capture state machine (mirrors TWAIN/Virtual/ICA recovery contract).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CaptureSessionState {
    Idle,
    Preflight,
    Opening,
    Streaming,
    Committing,
    Completed,
    Cancelling,
    Cancelled,
    Failed,
}

#[derive(Clone, Debug)]
pub struct CaptureSessionMachine {
    pub state: CaptureSessionState,
    pub total_height: u32,
    pub rows_received: u32,
    pub bands_received: u32,
    pub first_band_failed: bool,
    pub cancel_count: u32,
    pub last_error: Option<String>,
}

impl CaptureSessionMachine {
    pub fn new(total_height: u32) -> Self {
        Self {
            state: CaptureSessionState::Idle,
            total_height,
            rows_received: 0,
            bands_received: 0,
            first_band_failed: false,
            cancel_count: 0,
            last_error: None,
        }
    }

    pub fn begin_preflight(&mut self) -> Result<(), String> {
        if self.state != CaptureSessionState::Idle {
            return Err(format!("cannot preflight from {:?}", self.state));
        }
        if self.total_height == 0 {
            self.state = CaptureSessionState::Failed;
            self.last_error = Some("total_height must be > 0".into());
            return Err("total_height must be > 0".into());
        }
        self.state = CaptureSessionState::Preflight;
        Ok(())
    }

    pub fn open_stream(&mut self) -> Result<(), String> {
        if self.state != CaptureSessionState::Preflight {
            return Err(format!("cannot open stream from {:?}", self.state));
        }
        self.state = CaptureSessionState::Opening;
        Ok(())
    }

    pub fn accept_band(&mut self, y_start: u32, rows: u32) -> Result<(), String> {
        if !matches!(self.state, CaptureSessionState::Opening | CaptureSessionState::Streaming) {
            return Err(format!("cannot accept band in {:?}", self.state));
        }
        if rows == 0 {
            return self.fail_internal("band rows must be > 0");
        }
        if y_start != self.rows_received {
            return self.fail_internal(format!(
                "discontinuous band: expected y_start {}, got {y_start}",
                self.rows_received
            ));
        }
        if self.rows_received.saturating_add(rows) > self.total_height {
            return self.fail_internal(format!(
                "band overflow: {} + {rows} > {}",
                self.rows_received, self.total_height
            ));
        }
        self.state = CaptureSessionState::Streaming;
        self.rows_received += rows;
        self.bands_received += 1;
        Ok(())
    }

    pub fn record_band_failure(&mut self, reason: &str) {
        if self.bands_received == 0 {
            self.first_band_failed = true;
        }
        self.state = CaptureSessionState::Failed;
        self.last_error = Some(reason.to_string());
    }

    pub fn request_cancel(&mut self) {
        self.cancel_count += 1;
        match self.state {
            CaptureSessionState::Completed
            | CaptureSessionState::Cancelled
            | CaptureSessionState::Failed => {}
            CaptureSessionState::Idle
            | CaptureSessionState::Preflight
            | CaptureSessionState::Opening => {
                self.state = CaptureSessionState::Cancelled;
            }
            CaptureSessionState::Streaming
            | CaptureSessionState::Committing
            | CaptureSessionState::Cancelling => {
                self.state = CaptureSessionState::Cancelling;
            }
        }
    }

    pub fn finish_cancel(&mut self) {
        if self.state == CaptureSessionState::Cancelling {
            self.state = CaptureSessionState::Cancelled;
        }
    }

    pub fn commit(&mut self) -> Result<(), String> {
        if self.state != CaptureSessionState::Streaming {
            return Err(format!("cannot commit from {:?}", self.state));
        }
        if self.rows_received != self.total_height {
            return self.fail_internal(format!(
                "incomplete capture: {} of {} rows",
                self.rows_received, self.total_height
            ));
        }
        self.state = CaptureSessionState::Committing;
        self.state = CaptureSessionState::Completed;
        Ok(())
    }

    pub fn reset_for_retry(&mut self, new_total_height: u32) {
        *self = Self::new(new_total_height);
    }

    fn fail_internal(&mut self, msg: impl Into<String>) -> Result<(), String> {
        let s = msg.into();
        if self.bands_received == 0 {
            self.first_band_failed = true;
        }
        self.state = CaptureSessionState::Failed;
        self.last_error = Some(s.clone());
        Err(s)
    }
}

/// Deterministic mock USB pipe for offline replay testing.
pub struct MockUsbPipe {
    pub writes: Vec<Vec<u8>>,
    pub reads: VecDeque<Vec<u8>>,
}

impl MockUsbPipe {
    pub fn new(reads: Vec<Vec<u8>>) -> Self {
        Self {
            writes: Vec::new(),
            reads: reads.into(),
        }
    }
}

impl UsbPipe for MockUsbPipe {
    fn write_bulk(&mut self, data: &[u8], _timeout_ms: u32) -> Result<usize, ProtocolError> {
        self.writes.push(data.to_vec());
        Ok(data.len())
    }

    fn read_bulk(&mut self, buf: &mut [u8], _timeout_ms: u32) -> Result<usize, ProtocolError> {
        let next = self
            .reads
            .pop_front()
            .ok_or_else(|| ProtocolError::Io("mock read queue exhausted".into()))?;
        let n = buf.len().min(next.len());
        buf[..n].copy_from_slice(&next[..n]);
        Ok(n)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn synthetic_firmware() -> Vec<u8> {
        let mut fw = vec![0u8; FIRMWARE_EXPECTED_LEN];
        fw[0..4].copy_from_slice(FIRMWARE_MAGIC);
        for (i, b) in fw[FIRMWARE_HEADER_LEN..FIRMWARE_EXPECTED_LEN - 1]
            .iter_mut()
            .enumerate()
        {
            *b = (i as u8).wrapping_mul(3).wrapping_add(1);
        }
        let sum = fw[FIRMWARE_HEADER_LEN..FIRMWARE_EXPECTED_LEN - 1]
            .iter()
            .fold(0u8, |a, &b| a.wrapping_add(b));
        fw[FIRMWARE_EXPECTED_LEN - 1] = sum;
        fw
    }

    fn fake_identity_13() -> Vec<u8> {
        let mut v = vec![0u8; 28];
        let name = b"PerfectionV550";
        v[8..8 + name.len()].copy_from_slice(name);
        v
    }

    #[test]
    fn cold_boot_upload_busy_poll_and_full_diagnostics_replay() {
        let fw = validate_byo_firmware(&synthetic_firmware()).unwrap();
        assert!(fw.summary.magic_ok);
        assert!(fw.summary.checksum_matches_file);

        let mut pipe = MockUsbPipe::new(vec![
            vec![0x00, 0x00],       // pre-boot: fw not loaded
            vec![ACK],              // ACK [0x1B, 0x06]
            vec![ACK],              // ACK payload
            vec![ACK],              // ACK [0x1B, 0x16]
            vec![ACK],              // ACK [0x80]
            vec![0x50, 0x01],       // busy (0x40) + fw loaded (0x10)
            vec![0x10, 0x01],       // ready + fw loaded + option unit 1->0
            vec![0x01],             // [0x1E, 0x9F] reply
            fake_identity_13(),     // [0x1B, 0x13] 28B reply
            vec![0x42; 42],         // [0x1E, 0x53] 42B reply
            vec![0x00],             // [0x1E, 0x65] no fatal fault
            vec![0x11],             // [0x1E, 0xA1] button event (masked & 0x13)
        ]);

        let mut sm = V550SessionStateMachine::new();
        let st0 = sm.check_boot_status(&mut pipe, 1000).unwrap();
        assert!(!st0.firmware_loaded);
        assert_eq!(sm.state, V550SessionState::BootStatusChecked);

        let uploaded = sm.upload_firmware_if_needed(&mut pipe, &fw, 1000).unwrap();
        assert!(uploaded);
        assert_eq!(sm.state, V550SessionState::FirmwareReady);

        let diag = sm.run_safe_diagnostics(&mut pipe, 4, 1000).unwrap();
        assert_eq!(sm.state, V550SessionState::PostBootProbed);
        assert_eq!(sm.busy_polls_used, 2);
        assert_eq!(diag.boot_status.option_unit_code, 0);
        assert_eq!(diag.identity.status_9f, 0x01);
        assert_eq!(diag.identity.model_ascii, "PerfectionV550");
        assert_eq!(diag.param_state_53, [0x42; 42]);
        assert!(!diag.ext_fault_65.is_fatal);
        assert_eq!(diag.button_event_a1, Some(0x11));

        // Verify exact wire prefixes (critical ESC vs RS distinction!)
        assert_eq!(pipe.writes[0], vec![0x1B, 0x03]);
        assert_eq!(pipe.writes[1], vec![0x1B, 0x06]);
        assert_eq!(pipe.writes[2], (65_537u32).to_le_bytes().to_vec());
        assert_eq!(pipe.writes[3].len(), 0xFFF0);
        assert_eq!(pipe.writes[4].len(), 65_536 - 0xFFF0);
        assert_eq!(pipe.writes[5], vec![fw.summary.computed_checksum]);
        assert_eq!(pipe.writes[6], vec![0x1B, 0x16]);
        assert_eq!(pipe.writes[7], vec![0x80]);
        assert_eq!(pipe.writes[8], vec![0x1B, 0x03]); // busy
        assert_eq!(pipe.writes[9], vec![0x1B, 0x03]); // ready
        assert_eq!(pipe.writes[10], vec![0x1E, 0x9F]); // RS 0x9F
        assert_eq!(pipe.writes[11], vec![0x1B, 0x13]); // ESC 0x13
        assert_eq!(pipe.writes[12], vec![0x1E, 0x53]); // RS 0x53
        assert_eq!(pipe.writes[13], vec![0x1E, 0x65]); // RS 0x65
        assert_eq!(pipe.writes[14], vec![0x1E, 0xA1]); // RS 0xA1

        // Raw acquisition must remain gated.
        assert_eq!(
            sm.request_raw_acquisition(),
            Err(ProtocolError::RawScanProtocolPendingCapture)
        );
        assert_eq!(sm.state, V550SessionState::AcquisitionGated);
    }

    #[test]
    fn warm_boot_skips_firmware_upload() {
        let fw = validate_byo_firmware(&synthetic_firmware()).unwrap();
        let mut pipe = MockUsbPipe::new(vec![vec![0x10, 0x02]]);
        let mut sm = V550SessionStateMachine::new();
        let uploaded = sm.upload_firmware_if_needed(&mut pipe, &fw, 1000).unwrap();
        assert!(!uploaded);
        assert_eq!(sm.last_boot_status.unwrap().option_unit_code, 2);
        assert_eq!(pipe.writes, vec![vec![0x1B, 0x03]]);
    }

    #[test]
    fn busy_timeout_and_fatal_faults() {
        let mut busy_pipe = MockUsbPipe::new(vec![vec![0x42, 0x00], vec![0x42, 0x00]]);
        let mut sm = V550SessionStateMachine::new();
        let err = sm.poll_until_ready(&mut busy_pipe, 2, 100).unwrap_err();
        assert!(matches!(err, ProtocolError::BusyTimeout { polls: 2, .. }));

        let mut fatal_pipe = MockUsbPipe::new(vec![vec![0x90, 0x00]]);
        let err2 = sm.check_boot_status(&mut fatal_pipe, 100).unwrap_err();
        assert!(matches!(err2, ProtocolError::HardwareFatal { source: "ESC 0x03", raw: 0x90 }));
        assert_eq!(sm.state, V550SessionState::Faulted);

        let mut f65_pipe = MockUsbPipe::new(vec![
            vec![0x10, 0x00],
            vec![0x00],
            fake_identity_13(),
            vec![0u8; 42],
            vec![0x02], // fatal bit 0x02 in RS 0x65
            vec![0x00], // idle button event
        ]);
        let mut sm2 = V550SessionStateMachine::new();
        let err3 = sm2.run_safe_diagnostics(&mut f65_pipe, 2, 100).unwrap_err();
        assert!(matches!(err3, ProtocolError::HardwareFatal { source: "RS 0x65", raw: 0x02 }));
        assert_eq!(sm2.state, V550SessionState::Faulted);
    }

    #[test]
    fn upload_nak_rejected_at_each_ack_point() {
        let fw = validate_byo_firmware(&synthetic_firmware()).unwrap();
        for fail_idx in 0..4usize {
            let mut reads = vec![vec![ACK]; 4];
            reads[fail_idx] = vec![0x15]; // NAK
            let mut pipe = MockUsbPipe::new(reads);
            let err = upload_volatile_firmware(&mut pipe, &fw, 1000).unwrap_err();
            assert_eq!(err, ProtocolError::UnexpectedAck(0x15), "fail_idx={fail_idx}");
        }
    }

    #[test]
    fn rtc_sync_soft_reset_and_abort_transcripts() {
        let mut pipe = MockUsbPipe::new(vec![
            vec![ACK],        // RTC ACK
            vec![0x00],       // RTC reply
            vec![ACK],        // soft reset ACK
            vec![0x10, 0x00], // post-reset ready
            vec![0x00],       // abort reply
            vec![0x10, 0x00], // post-abort ready
        ]);
        let mut sm = V550SessionStateMachine::new();
        assert_eq!(sm.sync_rtc(&mut pipe, 0x03C2_6700, 1000).unwrap(), 0x00);
        assert_eq!(pipe.writes[0], vec![0x1E, 0xE1]);
        assert_eq!(pipe.writes[1], vec![0x0B, 0x00, 0x18, 0x00, 0x00, 0x00]);

        sm.soft_reset(&mut pipe, 2, 1000).unwrap();
        assert_eq!(pipe.writes[2], vec![0x1B, 0x40]);
        assert_eq!(pipe.writes[3], vec![0x1B, 0x03]);

        let mut waited_ms = 0u32;
        let (abort_reply, post_abort) = sm
            .abort_active_scan(&mut pipe, |ms| waited_ms = ms, 2, 1000)
            .unwrap();
        assert_eq!(waited_ms, 2000);
        assert_eq!(abort_reply, 0x00);
        assert!(post_abort.firmware_loaded);
        assert_eq!(pipe.writes[4], vec![0x1E, 0x18]);
        assert_eq!(pipe.writes[5], vec![0x1B, 0x03]);
    }

    #[test]
    fn capture_session_state_machine_recovery() {
        let mut cap = CaptureSessionMachine::new(100);
        cap.begin_preflight().unwrap();
        cap.open_stream().unwrap();
        cap.accept_band(0, 40).unwrap();
        cap.accept_band(40, 60).unwrap();
        cap.commit().unwrap();
        assert_eq!(cap.state, CaptureSessionState::Completed);

        // First-band failure + retry
        cap.reset_for_retry(50);
        cap.begin_preflight().unwrap();
        cap.open_stream().unwrap();
        cap.record_band_failure("simulated usb stall");
        assert!(cap.first_band_failed);
        assert_eq!(cap.state, CaptureSessionState::Failed);

        // Discontinuous band rejected
        cap.reset_for_retry(50);
        cap.begin_preflight().unwrap();
        cap.open_stream().unwrap();
        cap.accept_band(0, 20).unwrap();
        assert!(cap.accept_band(25, 10).is_err());
        assert!(!cap.first_band_failed);
        assert_eq!(cap.state, CaptureSessionState::Failed);

        // Idempotent mid-stream cancel
        cap.reset_for_retry(50);
        cap.begin_preflight().unwrap();
        cap.open_stream().unwrap();
        cap.accept_band(0, 10).unwrap();
        cap.request_cancel();
        cap.request_cancel();
        assert_eq!(cap.state, CaptureSessionState::Cancelling);
        assert_eq!(cap.cancel_count, 2);
        cap.finish_cancel();
        assert_eq!(cap.state, CaptureSessionState::Cancelled);
    }

    #[test]
    fn rtc_payload_matches_formula() {
        let p = build_rtc_sync_payload(0x03C2_6700);
        assert_eq!(p[0], 0x0B);
        assert_eq!(p[1], 0x00);
        let val = u32::from_le_bytes([p[2], p[3], p[4], p[5]]);
        assert_eq!(val, 0x18);
    }
}
