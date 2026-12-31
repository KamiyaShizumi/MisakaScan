//! RFC 1951 DEFLATE and RFC 1950 zlib encoder (zero dependencies).
//!
//! Uses a bounded 32 KiB LZ77 hash-chain matcher with Fixed Huffman blocks
//! (`BTYPE=01`), automatically falling back to Stored blocks (`BTYPE=00`) when
//! a chunk does not compress smaller than raw storage.

use std::io::{self, Write};

use crate::checksum::Adler32;

const WINDOW_SIZE: usize = 32_768;
const WINDOW_MASK: usize = WINDOW_SIZE - 1;
const MIN_MATCH: usize = 3;
const MAX_MATCH: usize = 258;
const HASH_BITS: usize = 15;
const HASH_SIZE: usize = 1 << HASH_BITS;
const HASH_MASK: usize = HASH_SIZE - 1;
const MAX_CHAIN: usize = 24;
const BLOCK_SIZE: usize = 65_535;
const NO_POS: u32 = u32::MAX;

/// RFC 1951 length base table (codes 257..=285).
const LEN_BASE: [u16; 29] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131,
    163, 195, 227, 258,
];
const LEN_EXTRA: [u8; 29] = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
];

/// RFC 1951 distance base table (codes 0..=29).
const DIST_BASE: [u16; 30] = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
    2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
];
const DIST_EXTRA: [u8; 30] = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13,
    13,
];

#[inline]
const fn reverse_bits_const(mut code: u16, len: u8) -> u16 {
    let mut rev = 0u16;
    let mut i = 0u8;
    while i < len {
        rev = (rev << 1) | (code & 1);
        code >>= 1;
        i += 1;
    }
    rev
}

const fn build_fixed_lit_len_lut() -> [(u16, u8); 288] {
    let mut lut = [(0u16, 0u8); 288];
    let mut sym = 0usize;
    while sym < 288 {
        let (code, bits) = if sym <= 143 {
            (0x30 + sym as u16, 8u8)
        } else if sym <= 255 {
            (0x190 + (sym - 144) as u16, 9u8)
        } else if sym <= 279 {
            ((sym - 256) as u16, 7u8)
        } else {
            (0xC0 + (sym - 280) as u16, 8u8)
        };
        lut[sym] = (reverse_bits_const(code, bits), bits);
        sym += 1;
    }
    lut
}

const fn build_fixed_dist_lut() -> [u16; 32] {
    let mut lut = [0u16; 32];
    let mut d = 0usize;
    while d < 32 {
        lut[d] = reverse_bits_const(d as u16, 5);
        d += 1;
    }
    lut
}

const FIXED_LIT_LEN_LUT: [(u16, u8); 288] = build_fixed_lit_len_lut();
const FIXED_DIST_LUT: [u16; 32] = build_fixed_dist_lut();

#[inline]
fn fixed_lit_len_code(sym: u16) -> (u16, u8) {
    FIXED_LIT_LEN_LUT[sym as usize]
}

struct Lz77Scratch {
    head: Vec<u32>,
    prev: Vec<u32>,
}

impl Lz77Scratch {
    fn new() -> Self {
        Self {
            head: vec![NO_POS; HASH_SIZE],
            prev: vec![NO_POS; WINDOW_SIZE],
        }
    }

    fn reset(&mut self) {
        self.head.fill(NO_POS);
        self.prev.fill(NO_POS);
    }
}

#[inline]
fn length_code(len: usize) -> (u16, u8, u16) {
    debug_assert!((MIN_MATCH..=MAX_MATCH).contains(&len));
    let l = len as u16;
    if l == 258 {
        return (285, 0, 0);
    }
    for i in (0..28).rev() {
        if l >= LEN_BASE[i] {
            return ((257 + i) as u16, LEN_EXTRA[i], l - LEN_BASE[i]);
        }
    }
    (257, 0, 0)
}

#[inline]
fn distance_code(dist: usize) -> (u8, u8, u16) {
    debug_assert!((1..=WINDOW_SIZE).contains(&dist));
    let d = dist as u16;
    for i in (0..30).rev() {
        if d >= DIST_BASE[i] {
            return (i as u8, DIST_EXTRA[i], d - DIST_BASE[i]);
        }
    }
    (0, 0, 0)
}

struct BitWriter {
    out: Vec<u8>,
    buf: u64,
    bits: u8,
}

impl BitWriter {
    fn with_capacity(cap: usize) -> Self {
        Self {
            out: Vec::with_capacity(cap),
            buf: 0,
            bits: 0,
        }
    }

    #[inline]
    fn write_bits(&mut self, value: u16, count: u8) {
        if count == 0 {
            return;
        }
        self.buf |= (value as u64) << self.bits;
        self.bits += count;
        while self.bits >= 8 {
            self.out.push((self.buf & 0xFF) as u8);
            self.buf >>= 8;
            self.bits -= 8;
        }
    }

    #[inline]
    fn write_fixed_sym(&mut self, sym: u16) {
        let (code, bits) = fixed_lit_len_code(sym);
        self.write_bits(code, bits);
    }

    #[inline]
    fn write_fixed_dist(&mut self, dist_code: u8) {
        self.write_bits(FIXED_DIST_LUT[dist_code as usize], 5);
    }

    /// Appends a complete pre-encoded bit buffer onto `self` without re-running LZ77.
    /// Fast-paths byte-aligned appends and preserves exact LSB-first bit packing when misaligned.
    fn append_from(&mut self, src: &BitWriter) {
        if self.bits == 0 {
            self.out.extend_from_slice(&src.out);
            self.buf = src.buf;
            self.bits = src.bits;
            return;
        }
        for &byte in &src.out {
            self.write_bits(byte as u16, 8);
        }
        if src.bits > 0 {
            self.write_bits((src.buf & ((1u64 << src.bits) - 1)) as u16, src.bits);
        }
    }

    fn align_byte(&mut self) {
        if self.bits > 0 {
            self.out.push((self.buf & 0xFF) as u8);
            self.buf = 0;
            self.bits = 0;
        }
    }

    fn finish(mut self) -> Vec<u8> {
        self.align_byte();
        self.out
    }
}

#[inline]
fn hash3(data: &[u8], pos: usize) -> usize {
    let v = (data[pos] as u32) | ((data[pos + 1] as u32) << 8) | ((data[pos + 2] as u32) << 16);
    ((v.wrapping_mul(0x9E37_79B1)) >> (32 - HASH_BITS)) as usize & HASH_MASK
}

/// Compresses a single chunk into a fixed-Huffman DEFLATE block written directly into `bw`,
/// reusing caller-supplied LZ77 hash-chain buffers to avoid per-block 512 KiB allocations.
fn encode_fixed_huffman_block(
    bw: &mut BitWriter,
    data: &[u8],
    is_final: bool,
    scratch: &mut Lz77Scratch,
) {
    // Block header: BFINAL (1 bit), BTYPE = 01 (fixed Huffman, 2 bits, LSB-first)
    let hdr = if is_final { 0b011u16 } else { 0b010u16 };
    bw.write_bits(hdr, 3);

    let len = data.len();
    if len < MIN_MATCH {
        for &b in data {
            bw.write_fixed_sym(b as u16);
        }
        bw.write_fixed_sym(256);
        return;
    }

    scratch.reset();
    let head = &mut scratch.head;
    let prev = &mut scratch.prev;
    let mut pos = 0usize;

    while pos < len {
        let mut best_len = 0usize;
        let mut best_dist = 0usize;

        if pos + MIN_MATCH <= len {
            let h = hash3(data, pos);
            let mut cur = head[h];
            prev[pos & WINDOW_MASK] = cur;
            head[h] = pos as u32;

            let max_len = (len - pos).min(MAX_MATCH);
            let mut steps = 0usize;
            while cur != NO_POS && steps < MAX_CHAIN {
                let c = cur as usize;
                let dist = pos - c;
                if dist == 0 || dist > WINDOW_SIZE {
                    break;
                }
                if data[c + best_len] == data[pos + best_len] && data[c] == data[pos] {
                    let mut m = 0usize;
                    while m + 8 <= max_len && data[c + m..c + m + 8] == data[pos + m..pos + m + 8] {
                        m += 8;
                    }
                    while m < max_len && data[c + m] == data[pos + m] {
                        m += 1;
                    }
                    if m > best_len {
                        best_len = m;
                        best_dist = dist;
                        if m == max_len {
                            break;
                        }
                    }
                }
                let next = prev[c & WINDOW_MASK];
                if next == NO_POS || next >= cur {
                    break;
                }
                cur = next;
                steps += 1;
            }
        }

        if best_len >= MIN_MATCH {
            let (lcode, lextra, lval) = length_code(best_len);
            bw.write_fixed_sym(lcode);
            bw.write_bits(lval, lextra);

            let (dcode, dextra, dval) = distance_code(best_dist);
            bw.write_fixed_dist(dcode);
            bw.write_bits(dval, dextra);

            let end = (pos + best_len).min(len);
            let mut p = pos + 1;
            while p < end && p + MIN_MATCH <= len {
                let h = hash3(data, p);
                prev[p & WINDOW_MASK] = head[h];
                head[h] = p as u32;
                p += 1;
            }
            pos = end;
        } else {
            bw.write_fixed_sym(data[pos] as u16);
            pos += 1;
        }
    }

    bw.write_fixed_sym(256);
}

fn write_stored_block(bw: &mut BitWriter, data: &[u8], is_final: bool) {
    debug_assert!(data.len() <= BLOCK_SIZE);
    bw.write_bits(if is_final { 0b001 } else { 0b000 }, 3);
    bw.align_byte();
    let len = data.len() as u16;
    let nlen = !len;
    for &b in &len.to_le_bytes() {
        bw.write_bits(b as u16, 8);
    }
    for &b in &nlen.to_le_bytes() {
        bw.write_bits(b as u16, 8);
    }
    for &b in data {
        bw.write_bits(b as u16, 8);
    }
}

/// Compresses bytes using RFC 1950 zlib container (`0x78 0x9C` + DEFLATE + Adler-32).
pub fn zlib_compress(data: &[u8]) -> Vec<u8> {
    let mut bw = BitWriter::with_capacity(data.len().min(65_536) + 16);
    bw.write_bits(0x78, 8);
    bw.write_bits(0x9C, 8);

    if data.is_empty() {
        write_stored_block(&mut bw, &[], true);
    } else {
        let mut scratch = Lz77Scratch::new();
        let mut trial = BitWriter::with_capacity(BLOCK_SIZE.min(data.len()) + 16);
        let chunks: Vec<&[u8]> = data.chunks(BLOCK_SIZE).collect();
        for (idx, chunk) in chunks.iter().enumerate() {
            let is_final = idx + 1 == chunks.len();
            // Single-pass Fixed Huffman encode into reusable trial buffer; append directly if smaller.
            trial.out.clear();
            trial.buf = 0;
            trial.bits = 0;
            encode_fixed_huffman_block(&mut trial, chunk, is_final, &mut scratch);
            let trial_bytes = trial.out.len() + usize::from(trial.bits > 0);
            if trial_bytes < chunk.len() + 5 {
                bw.append_from(&trial);
            } else {
                write_stored_block(&mut bw, chunk, is_final);
            }
        }
    }

    let mut out = bw.finish();
    let mut adler = Adler32::new();
    adler.update(data);
    out.extend_from_slice(&adler.finalize().to_be_bytes());
    out
}

/// Streaming RFC 1950 zlib encoder that packs DEFLATE blocks tightly without stray padding bits.
pub struct ZlibStreamEncoder<W: Write> {
    writer: W,
    adler: Adler32,
    pending: Vec<u8>,
    scratch: Lz77Scratch,
    trial: BitWriter,
    bit_buf: u64,
    bit_count: u8,
    finished: bool,
}

impl<W: Write> ZlibStreamEncoder<W> {
    pub fn new(mut writer: W) -> io::Result<Self> {
        writer.write_all(&[0x78, 0x9C])?;
        Ok(Self {
            writer,
            adler: Adler32::new(),
            pending: Vec::with_capacity(BLOCK_SIZE),
            scratch: Lz77Scratch::new(),
            trial: BitWriter::with_capacity(BLOCK_SIZE + 16),
            bit_buf: 0,
            bit_count: 0,
            finished: false,
        })
    }

    fn flush_block(&mut self, is_final: bool) -> io::Result<()> {
        let mut bw = BitWriter::with_capacity(self.pending.len() + 16);
        // Carry over partial byte bits from the previous block.
        bw.buf = self.bit_buf;
        bw.bits = self.bit_count;

        self.trial.out.clear();
        self.trial.buf = 0;
        self.trial.bits = 0;
        encode_fixed_huffman_block(&mut self.trial, &self.pending, is_final, &mut self.scratch);
        let trial_bytes = self.trial.out.len() + usize::from(self.trial.bits > 0);
        if trial_bytes < self.pending.len() + 5 {
            bw.append_from(&self.trial);
        } else {
            write_stored_block(&mut bw, &self.pending, is_final);
        }

        if is_final {
            let final_bytes = bw.finish();
            self.writer.write_all(&final_bytes)?;
            self.bit_buf = 0;
            self.bit_count = 0;
        } else {
            self.writer.write_all(&bw.out)?;
            self.bit_buf = bw.buf;
            self.bit_count = bw.bits;
        }
        self.pending.clear();
        Ok(())
    }

    pub fn write_data(&mut self, mut data: &[u8]) -> io::Result<()> {
        if self.finished {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "zlib stream already finished",
            ));
        }
        self.adler.update(data);
        while !data.is_empty() {
            let room = BLOCK_SIZE - self.pending.len();
            let take = room.min(data.len());
            self.pending.extend_from_slice(&data[..take]);
            data = &data[take..];
            if self.pending.len() == BLOCK_SIZE && !data.is_empty() {
                self.flush_block(false)?;
            } else if self.pending.len() == BLOCK_SIZE {
                self.flush_block(false)?;
            }
        }
        Ok(())
    }

    pub fn finish(mut self) -> io::Result<W> {
        if !self.finished {
            self.flush_block(true)?;
            self.writer.write_all(&self.adler.finalize().to_be_bytes())?;
            self.finished = true;
        }
        Ok(self.writer)
    }
}

#[cfg(test)]
pub(crate) fn zlib_decompress(input: &[u8]) -> Result<Vec<u8>, String> {
    if input.len() < 6 {
        return Err("zlib input too short".into());
    }
    let cmf = input[0];
    let flg = input[1];
    if (cmf & 0x0F) != 8 {
        return Err("unsupported compression method".into());
    }
    if (((cmf as u16) << 8) | (flg as u16)) % 31 != 0 {
        return Err("invalid zlib header checksum".into());
    }
    if (flg & 0x20) != 0 {
        return Err("preset dictionary unsupported".into());
    }

    struct BitReader<'a> {
        data: &'a [u8],
        pos: usize,
        buf: u64,
        bits: u8,
    }
    impl<'a> BitReader<'a> {
        fn read_bits(&mut self, n: u8) -> Result<u32, String> {
            while self.bits < n {
                if self.pos >= self.data.len() {
                    return Err("unexpected EOF in deflate stream".into());
                }
                self.buf |= (self.data[self.pos] as u64) << self.bits;
                self.pos += 1;
                self.bits += 8;
            }
            let mask = if n == 32 { u32::MAX } else { (1u32 << n) - 1 };
            let v = (self.buf as u32) & mask;
            self.buf >>= n;
            self.bits -= n;
            Ok(v)
        }
        fn align_byte(&mut self) {
            let drop = self.bits % 8;
            self.buf >>= drop;
            self.bits -= drop;
        }
        fn read_byte_aligned(&mut self) -> Result<u8, String> {
            debug_assert_eq!(self.bits % 8, 0);
            if self.bits >= 8 {
                let b = (self.buf & 0xFF) as u8;
                self.buf >>= 8;
                self.bits -= 8;
                return Ok(b);
            }
            if self.pos >= self.data.len() {
                return Err("unexpected EOF".into());
            }
            let b = self.data[self.pos];
            self.pos += 1;
            Ok(b)
        }
        fn read_fixed_lit_len(&mut self) -> Result<u16, String> {
            let mut code = 0u16;
            for bits in 1..=9 {
                let bit = self.read_bits(1)? as u16;
                code = (code << 1) | bit;
                match (bits, code) {
                    (7, 0x00..=0x17) => return Ok(256 + code),
                    (8, 0x30..=0xBF) => return Ok(code - 0x30),
                    (8, 0xC0..=0xC7) => return Ok(280 + (code - 0xC0)),
                    (9, 0x190..=0x1FF) => return Ok(144 + (code - 0x190)),
                    _ => {}
                }
            }
            Err(format!("invalid fixed huffman code: {code:#x}"))
        }
        fn read_fixed_dist(&mut self) -> Result<u8, String> {
            let mut code = 0u8;
            for _ in 0..5 {
                let bit = self.read_bits(1)? as u8;
                code = (code << 1) | bit;
            }
            Ok(code)
        }
    }

    let payload = &input[2..input.len() - 4];
    let mut br = BitReader {
        data: payload,
        pos: 0,
        buf: 0,
        bits: 0,
    };
    let mut out = Vec::new();
    loop {
        let bfinal = br.read_bits(1)?;
        let btype = br.read_bits(2)?;
        match btype {
            0 => {
                br.align_byte();
                let l0 = br.read_byte_aligned()? as u16;
                let l1 = br.read_byte_aligned()? as u16;
                let n0 = br.read_byte_aligned()? as u16;
                let n1 = br.read_byte_aligned()? as u16;
                let len = l0 | (l1 << 8);
                let nlen = n0 | (n1 << 8);
                if len != !nlen {
                    return Err("stored block len/nlen mismatch".into());
                }
                for _ in 0..len {
                    out.push(br.read_byte_aligned()?);
                }
            }
            1 => loop {
                let sym = br.read_fixed_lit_len()?;
                if sym < 256 {
                    out.push(sym as u8);
                } else if sym == 256 {
                    break;
                } else if sym <= 285 {
                    let idx = (sym - 257) as usize;
                    let extra = br.read_bits(LEN_EXTRA[idx])? as usize;
                    let mlen = LEN_BASE[idx] as usize + extra;
                    let dcode = br.read_fixed_dist()? as usize;
                    if dcode >= 30 {
                        return Err("invalid distance code".into());
                    }
                    let dextra = br.read_bits(DIST_EXTRA[dcode])? as usize;
                    let dist = DIST_BASE[dcode] as usize + dextra;
                    if dist == 0 || dist > out.len() {
                        return Err("invalid back-reference distance".into());
                    }
                    for _ in 0..mlen {
                        let b = out[out.len() - dist];
                        out.push(b);
                    }
                } else {
                    return Err("reserved symbol".into());
                }
            },
            _ => return Err(format!("unsupported block type {btype}")),
        }
        if bfinal == 1 {
            break;
        }
    }

    let expected = u32::from_be_bytes([
        input[input.len() - 4],
        input[input.len() - 3],
        input[input.len() - 2],
        input[input.len() - 1],
    ]);
    let actual = crate::checksum::adler32(&out);
    if actual != expected {
        return Err(format!("adler32 mismatch: got {actual:#x}, expected {expected:#x}"));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_empty_and_small() {
        for data in [b"".as_slice(), b"a", b"hello world", b"aaaaaaaaaaaaaaa"] {
            let z = zlib_compress(data);
            assert_eq!(zlib_decompress(&z).unwrap(), data);
        }
    }

    #[test]
    fn roundtrip_repetitive_and_pseudo_random_multiblock() {
        let mut rep = Vec::with_capacity(200_000);
        for i in 0..200_000usize {
            rep.push(((i / 17) ^ (i % 13)) as u8);
        }
        let z = zlib_compress(&rep);
        assert!(z.len() < rep.len());
        assert_eq!(zlib_decompress(&z).unwrap(), rep);

        // Pseudo-random incompressible bytes force Stored block fallback.
        let mut seed = 0x1234_5678_9ABC_DEF0u64;
        let mut rnd = vec![0u8; 80_000];
        for b in &mut rnd {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            *b = (seed >> 33) as u8;
        }
        let zr = zlib_compress(&rnd);
        assert_eq!(zlib_decompress(&zr).unwrap(), rnd);
    }

    #[test]
    fn roundtrip_streaming_encoder() {
        let mut src = Vec::new();
        for row in 0..500u32 {
            for col in 0..400u32 {
                src.push(((row.wrapping_add(col)) & 0xFF) as u8);
            }
        }
        let mut enc = ZlibStreamEncoder::new(Vec::new()).unwrap();
        for chunk in src.chunks(4097) {
            enc.write_data(chunk).unwrap();
        }
        let z = enc.finish().unwrap();
        assert_eq!(zlib_decompress(&z).unwrap(), src);
    }

    #[test]
    fn roundtrip_mixed_multiblock_misaligned_bit_boundaries() {
        // Alternates compressible blocks, pseudo-random stored blocks, and short trailing blocks
        // to stress `BitWriter::append_from` across both aligned and misaligned bit offsets.
        let mut mixed = Vec::with_capacity(220_000);
        mixed.extend(std::iter::repeat(b'M').take(70_000));
        let mut seed = 0xCAFE_BABE_1234_5678u64;
        for _ in 0..70_000 {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            mixed.push((seed >> 33) as u8);
        }
        for i in 0..80_000usize {
            mixed.push(((i / 11) ^ (i % 7)) as u8);
        }
        let z = zlib_compress(&mixed);
        assert_eq!(zlib_decompress(&z).unwrap(), mixed);

        let mut enc = ZlibStreamEncoder::new(Vec::new()).unwrap();
        for chunk in mixed.chunks(5003) {
            enc.write_data(chunk).unwrap();
        }
        let zs = enc.finish().unwrap();
        assert_eq!(zlib_decompress(&zs).unwrap(), mixed);
    }
}
