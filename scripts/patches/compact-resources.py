"""Share byte-identical resources in the V550 EsciRes PE32 after Win32 edits."""

from hashlib import sha256
from struct import pack_into, unpack_from


def align(value, alignment):
    return (value + alignment - 1) & -alignment


def compact(path):
    data = bytearray(path.read_bytes())
    if sha256(data).hexdigest() != "1ee692a853ba446d9f15095661ce18a1c73b458cdceb1113b3c45cf2dd013280":
        raise ValueError("Unexpected branded V550 resource input")
    pe, = unpack_from("<I", data, 0x3C)
    count, = unpack_from("<H", data, pe + 6)
    optional_size, = unpack_from("<H", data, pe + 20)
    optional = pe + 24
    section_table = optional + optional_size
    if (data[pe:pe + 4] != b"PE\0\0" or count != 5 or optional_size != 224
            or unpack_from("<H", data, optional)[0] != 0x10B):
        raise ValueError("Unexpected V550 resource PE layout")
    section = section_table + 3 * 40
    reloc = section + 40
    if (data[section:section + 8] != b".rsrc\0\0\0"
            or data[reloc:reloc + 8] != b".reloc\0\0"):
        raise ValueError("Unexpected V550 resource PE sections")
    virtual_size, address, raw_size, raw = unpack_from("<4I", data, section + 8)
    reloc_size, reloc_raw = unpack_from("<2I", data, reloc + 16)
    alignment, = unpack_from("<I", data, optional + 36)
    resources = optional + 96 + 2 * 8
    if (not alignment or alignment & (alignment - 1)
            or unpack_from("<II", data, resources) != (address, virtual_size)
            or raw + raw_size != reloc_raw or reloc_raw + reloc_size != len(data)):
        raise ValueError("Unexpected V550 resource PE data")

    old = bytes(data[raw:raw + virtual_size])
    entries = []
    metadata_end = 0

    def walk(directory, depth=0):
        nonlocal metadata_end
        named, numbered = unpack_from("<HH", old, directory + 12)
        end = directory + 16 + (named + numbered) * 8
        if end > len(old):
            raise ValueError("Invalid resources directory")
        metadata_end = max(metadata_end, end)
        for index in range(directory + 16, end, 8):
            name, target = unpack_from("<II", old, index)
            if name & 0x80000000:
                name &= 0x7FFFFFFF
                length, = unpack_from("<H", old, name)
                metadata_end = max(metadata_end, name + 2 + length * 2)
            if depth < 2 and target & 0x80000000:
                walk(target & 0x7FFFFFFF, depth + 1)
            elif depth == 2 and not target & 0x80000000:
                start, size = unpack_from("<II", old, target)
                start -= address
                if start < 0 or start + size > len(old):
                    raise ValueError("Resource payload outside its section")
                entries.append((target, start, size))
                metadata_end = max(metadata_end, target + 16)
            else:
                raise ValueError("Unexpected resource directory depth")

    walk(0)
    first_payload = min(start for _, start, _ in entries)
    if metadata_end > first_payload:
        raise ValueError("Resource metadata overlaps payloads")
    packed = bytearray(old[:first_payload])
    shared = {}
    for entry, start, size in sorted(entries, key=lambda row: row[1]):
        payload = old[start:start + size]
        if payload not in shared:
            shared[payload] = len(packed)
            packed.extend(payload)
            packed.extend(bytes(align(len(packed), 8) - len(packed)))
        pack_into("<I", packed, entry, address + shared[payload])
    for entry, start, size in entries:
        new_start, new_size, page, reserved = unpack_from("<4I", packed, entry)
        if (new_size != size or (page, reserved) != unpack_from("<2I", old, entry + 8)
                or packed[new_start - address:new_start - address + size] != old[start:start + size]):
            raise ValueError("Repacked resource changed content")

    new_raw = align(len(packed), alignment)
    if new_raw >= raw_size:
        raise ValueError("No duplicate disk storage removed")
    # Keep the original .rsrc virtual extent adjacent to .reloc. The loader
    # supplies zero-filled pages after the shorter data stored on disk.
    initialized, = unpack_from("<I", data, optional + 8)
    pack_into("<I", data, optional + 8, initialized - raw_size + new_raw)
    # UpdateResource left a stale certificate pointer in the already modified input.
    pack_into("<II", data, optional + 96 + 4 * 8, 0, 0)
    pack_into("<I", data, optional + 64, 0)  # Optional PE checksum of this edited DLL.
    pack_into("<I", data, resources + 4, len(packed))
    pack_into("<I", data, section + 16, new_raw)
    pack_into("<I", data, reloc + 20, raw + new_raw)
    path.write_bytes(data[:raw] + packed + bytes(new_raw - len(packed)) + data[reloc_raw:])
    return raw_size - new_raw
