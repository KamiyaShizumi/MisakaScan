//! TIFF 6.0 MSB-first LZW encoder (Section 13, early-change bit widths).

const CLEAR_CODE: u16 = 256;
const EOI_CODE: u16 = 257;
const FIRST_FREE_CODE: u16 = 258;
const MAX_CODE_LIMIT: u16 = 4094;

struct MsbBitWriter {
    out: Vec<u8>,
    buf: u32,
    bits: u8,
}

impl MsbBitWriter {
    fn with_capacity(cap: usize) -> Self {
        Self {
            out: Vec::with_capacity(cap),
            buf: 0,
            bits: 0,
        }
    }

    #[inline]
    fn write_code(&mut self, code: u16, width: u8) {
        self.buf = (self.buf << width) | (code as u32);
        self.bits += width;
        while self.bits >= 8 {
            self.bits -= 8;
            self.out.push(((self.buf >> self.bits) & 0xFF) as u8);
        }
    }

    fn finish(mut self) -> Vec<u8> {
        if self.bits > 0 {
            self.out.push(((self.buf << (8 - self.bits)) & 0xFF) as u8);
            self.bits = 0;
        }
        self.out
    }
}

/// Encodes raw bytes using TIFF 6.0 MSB-first LZW with early-change bit widths.
///
/// Uses a flat prefix-child dictionary (`[u16; 4096 * 256]` is ~2 MiB; instead
/// we use open-addressed hashing over `(prefix << 8) | byte` for tiny memory footprint).
pub fn lzw_encode_tiff(data: &[u8]) -> Vec<u8> {
    let mut bw = MsbBitWriter::with_capacity(data.len().min(65_536) + 16);
    if data.is_empty() {
        bw.write_code(CLEAR_CODE, 9);
        bw.write_code(EOI_CODE, 9);
        return bw.finish();
    }

    // Open-addressed hash table: keys store `(prefix << 8) | byte | (1 << 24)` (0 = empty).
    const HT_SIZE: usize = 8192;
    const HT_MASK: usize = HT_SIZE - 1;
    let mut keys = vec![0u32; HT_SIZE];
    let mut vals = vec![0u16; HT_SIZE];

    let mut width: u8 = 9;
    let mut next_code: u16 = FIRST_FREE_CODE;
    bw.write_code(CLEAR_CODE, width);

    let mut prefix: u16 = data[0] as u16;
    for &b in &data[1..] {
        let key = ((prefix as u32) << 8) | (b as u32) | (1 << 24);
        let mut slot = ((key.wrapping_mul(0x9E37_79B1)) >> 19) as usize & HT_MASK;
        let mut found = None;
        while keys[slot] != 0 {
            if keys[slot] == key {
                found = Some(vals[slot]);
                break;
            }
            slot = (slot + 1) & HT_MASK;
        }

        if let Some(code) = found {
            prefix = code;
        } else {
            bw.write_code(prefix, width);
            if next_code < MAX_CODE_LIMIT {
                keys[slot] = key;
                vals[slot] = next_code;
                next_code += 1;
                // TIFF early-change: switch width one entry earlier than GIF.
                if next_code == 512 {
                    width = 10;
                } else if next_code == 1024 {
                    width = 11;
                } else if next_code == 2048 {
                    width = 12;
                }
            } else {
                // Table full: emit Clear code with current width (12), then reset.
                bw.write_code(CLEAR_CODE, width);
                keys.fill(0);
                width = 9;
                next_code = FIRST_FREE_CODE;
            }
            prefix = b as u16;
        }
    }

    bw.write_code(prefix, width);
    bw.write_code(EOI_CODE, width);
    bw.finish()
}

#[cfg(test)]
fn lzw_decode_tiff(encoded: &[u8]) -> Result<Vec<u8>, String> {
    let mut bit_pos = 0usize;
    let total_bits = encoded.len() * 8;
    let read_code = |bp: &mut usize, w: u8| -> Result<u16, String> {
        if *bp + w as usize > total_bits {
            return Err("unexpected EOF in LZW stream".into());
        }
        let mut val = 0u32;
        for _ in 0..w {
            let byte = encoded[*bp / 8];
            let bit = (byte >> (7 - (*bp % 8))) & 1;
            val = (val << 1) | bit as u32;
            *bp += 1;
        }
        Ok(val as u16)
    };

    let mut table: Vec<Vec<u8>> = Vec::with_capacity(4096);
    let reset_table = |t: &mut Vec<Vec<u8>>| {
        t.clear();
        for i in 0..=255u8 {
            t.push(vec![i]);
        }
        t.push(Vec::new()); // 256 clear
        t.push(Vec::new()); // 257 eoi
    };
    reset_table(&mut table);
    let mut width: u8 = 9;
    let mut out = Vec::new();
    let mut old_code: Option<usize> = None;

    loop {
        let code = read_code(&mut bit_pos, width)? as usize;
        if code == EOI_CODE as usize {
            break;
        }
        if code == CLEAR_CODE as usize {
            reset_table(&mut table);
            width = 9;
            old_code = None;
            continue;
        }
        if old_code.is_none() {
            if code >= table.len() {
                return Err("first LZW code out of range".into());
            }
            out.extend_from_slice(&table[code]);
            old_code = Some(code);
            continue;
        }
        let prev = old_code.unwrap();
        let entry = if code < table.len() {
            table[code].clone()
        } else if code == table.len() {
            let mut e = table[prev].clone();
            e.push(table[prev][0]);
            e
        } else {
            return Err(format!("invalid LZW code {code} (table len {})", table.len()));
        };
        out.extend_from_slice(&entry);
        let mut new_entry = table[prev].clone();
        new_entry.push(entry[0]);
        table.push(new_entry);
        old_code = Some(code);
        match table.len() {
            511 => width = 10,
            1023 => width = 11,
            2047 => width = 12,
            _ => {}
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_lzw_empty_and_patterns() {
        for sample in [
            b"".as_slice(),
            b"A",
            b"TOBEORNOTTOBEORTOBEORNOT",
            b"0000000000000000000000000000",
        ] {
            let enc = lzw_encode_tiff(sample);
            assert_eq!(lzw_decode_tiff(&enc).unwrap(), sample);
        }
    }

    #[test]
    fn roundtrip_lzw_table_reset_and_entropy() {
        let mut seed = 0xCAFE_BABE_1234_5678u64;
        let mut data = vec![0u8; 40_000];
        for (i, b) in data.iter_mut().enumerate() {
            if (i / 200) % 2 == 0 {
                *b = (i % 19) as u8;
            } else {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
                *b = (seed >> 32) as u8;
            }
        }
        let enc = lzw_encode_tiff(&data);
        assert_eq!(lzw_decode_tiff(&enc).unwrap(), data);
    }
}
