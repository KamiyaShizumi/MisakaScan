"""Remove transmission from the Epson Scan 3.9.2.4 V550 application."""

import struct


HIDDEN_CONTROLS = {0x626, 0x44F, 0x627, 0x450, 0x62B, 0x453}
EXPOSURE_ROWS = {0x616: (60, 24), 0x44C: (58, 20)}
FILM_PROFILE = "PERV550F.ICC"


def patch_dialog(data, dialog_field):
    extended = data.startswith(b"\x01\x00\xff\xff")
    header_offset = 16 if extended else 8
    style_offset = 12 if extended else 0
    style, = struct.unpack_from("<I", data, style_offset)
    count, x, y, width, height = struct.unpack_from("<Hhhhh", data, header_offset)
    if (count, x, y, width, height) != (10, 0, 0, 245, 76):
        raise ValueError("Unexpected Professional document dialog")
    position = 26 if extended else 18
    for _ in range(3):
        _, position = dialog_field(data, position)
    if style & 0x40:
        _, position = dialog_field(data, position + (6 if extended else 2))
    output = bytearray(data)
    changed = set()
    for _ in range(count):
        start = (position + 3) & ~3
        control = struct.unpack_from("<IIIhhhhI" if extended else "<IIhhhhH", data, start)
        identifier = control[-1]
        bounds = start + (12 if extended else 8)
        if identifier in HIDDEN_CONTROLS:
            # Native initialization still expects HWNDs with these identifiers.
            control_style_offset = 8 if extended else 0
            control_style = control[2 if extended else 0]
            struct.pack_into("<I", output, start + control_style_offset,
                             (control_style & ~0x10010000) | 0x08000000)
            struct.pack_into("<hhhh", output, bounds, -1000, -1000, 0, 0)
            changed.add(identifier)
        if identifier in EXPOSURE_ROWS:
            old_y, new_y = EXPOSURE_ROWS[identifier]
            if control[-4] != old_y:
                raise ValueError("Unexpected Automatic Exposure position")
            struct.pack_into("<h", output, bounds + 2, new_y)
            changed.add(identifier)
        _, position = dialog_field(data, start + (24 if extended else 18))
        _, position = dialog_field(data, position)
        extra, = struct.unpack_from("<H", data, position)
        position += 2 + extra
    if changed != HIDDEN_CONTROLS | EXPOSURE_ROWS.keys():
        raise ValueError("Missing Professional document controls")
    struct.pack_into("<h", output, header_offset + 8, 42)
    return bytes(output)


def remove_film_install_entries(data):
    entry = (FILM_PROFILE.lower() + "\r\n").encode("utf-16le")
    if data.count(entry) != 4:
        raise ValueError("Unexpected V550 film profile install entries")
    return data.replace(entry, b"")


def patch_code(data, start, patch_entry):
    def replace(address, before, after):
        original, replacement = bytes.fromhex(before), bytes.fromhex(after)
        if len(original) != len(replacement) or data[address:address + len(original)] != original:
            raise ValueError(f"Unexpected reflective-only patch site at {address:#x}")
        data[address:address + len(original)] = replacement

    # Keep the first localized entries: reflective document and flatbed source.
    replace(0x6D120, "e8a3b60300", "b801000000")
    replace(0x6D565, "e85eb20300", "b801000000")
    patch_entry(data, 0x6D5F0, "83c60183c748", 0x6D88A, b"\xe9")

    # Professional layout must not re-show the zero-sized source and film controls.
    for address, push_id in (
        (0x123ED, "682b060000"), (0x12403, "6853040000"),
        (0x124E6, "6827060000"), (0x124FC, "6850040000"),
        (0x12F1A, "6827060000"), (0x12F30, "6850040000"),
    ):
        replace(address, "6a05" + push_id, "6a00" + push_id)
    for address, before, after in (
        (0x12597, "741c", "7414"), (0x125A6, "740d", "7405"),
        (0x12FC7, "741c", "7414"), (0x12FD6, "740d", "7405"),
    ):
        replace(address, before, after)

    # Suppress the optional Film Size tab and skip the film-only fallback probe.
    replace(0x1DA05, "e8561d0500", "5833c09090")
    patch_entry(data, 0x6EDDA, "0f8583010000", 0x6EF63, b"\xe9")

    code = bytearray()

    def divert(address, before, body, continuation):
        entry = start + len(code)
        patch_entry(data, address, before, entry, b"\xe9")
        code.extend(bytes.fromhex(body))
        code.extend(b"\xe9" + struct.pack("<i", continuation - start - len(code) - 5))

    # Skip the four saved source selectors, preserving the following registry reads.
    divert(0x65E41, "b804000000",
           "894c2418 8b7c2428 33c0 8907 894704 894708 89470c bb04000000",
           0x65FC5)
    # Default the preview material and holder to flatbed, with or without saved state.
    divert(0x66C12, "896b0cc7431001000000", "896b0c 66896b20 c7431001000000", 0x66C1C)
    replace(0x66CF5, "89530c", "909090")
    replace(0x66DE1, "66894320", "90909090")

    # CScannerIF source setter uses operation 3. Queries and flatbed requests
    # continue through the original wrapper. Reject non-flatbed requests before
    # they reach the shared scanner driver.
    divert(0x91F30, "32c083790400740a",
           "837c240403 750c 837c240800 7405 33c0 c20800 "
           "32c0 83790400 7503 c20800",
           0x91F38)
    return code
