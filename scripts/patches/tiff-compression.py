"""Enable lossless TIFF compression in the original Eptif plugin."""

from hashlib import sha256
import re
import struct


ORIGINAL = "2601f35810fb1e8e3f312e91e71854e34620ad1a14f4d15a2c9f3396eb595f59"
DISPATCH = 0x6B27
OLD_DISPATCH = bytes.fromhex(
    "83ff07741c8b9684030000bf0100000057680301000052e86d20000083c40ceb7f"
    "66837c24140873118bcee899d2ffff8b44242850e9c10000008b8e840300006a07"
    "680301000051e83c2000008b5424288b868403000052680100010050eb38"
)


def build_dispatch():
    # EDI is the requested compression. ESI+0x384 is the open TIFF.
    # Recognize PackBits and LZW. Legacy JPEG values fall back to uncompressed.
    code = bytearray.fromhex("81ff05800000740a83ff057405bf01000000")
    # TIFFVSetField(tiff, TIFFTAG_COMPRESSION, &compression).
    code.extend(bytes.fromhex("578bc4506803010000ffb684030000"))

    def branch(opcode, target):
        code.extend(opcode)
        code.extend(struct.pack("<i", target - (DISPATCH + len(code) + 4)))

    branch(b"\xe8", 0x81D0)
    code.extend(bytes.fromhex("83c41085c0"))  # Release locals and test the encoder result.
    branch(b"\x0f\x84", 0x6C16)             # Existing cleanup and error result.
    branch(b"\xe9", 0x6BC7)                 # Existing common writer continuation.
    return bytes(code)


def patch_encoder(path):
    data = bytearray(path.read_bytes())
    if sha256(data).hexdigest() != ORIGINAL:
        raise ValueError("Unsupported original TIFF plugin")

    def replace(offset, expected, value):
        if len(expected) != len(value) or data[offset:offset + len(expected)] != expected:
            raise ValueError(f"Unexpected TIFF instruction at file offset {offset:#x}")
        data[offset:offset + len(value)] = value

    # Use ordinary RGB/gray sample depth, strips, and pixel preparation for legacy JPEG values too.
    for offset, expected in ((0x69BB, b"\x75\x1b"), (0x6AA5, b"\x75\x18"),
                             (0x5D18, b"\x75\x0a"), (0x5D86, b"\x75\x0a")):
        replace(offset, expected, b"\xeb" + expected[1:])
    code = build_dispatch()
    replace(DISPATCH, OLD_DISPATCH, code.ljust(len(OLD_DISPATCH), b"\xcc"))

    # The summary reports the lossless compressed category for either codec.
    for b in (0x1194, 0x1459):
        replace(b, b"\x83\xfd\x07\x75\x18", b"\x90" * 5)
    # Unknown or legacy bilevel choices use the existing uncompressed summary.
    for offset, skip in ((0x120A, 0x18), (0x14CF, 0x17)):
        replace(offset, bytes((0x83, 0xF8, 7, 0x75, skip)), b"\x90" * 5)
    for offset in (0x121F, 0x14E3):
        replace(offset, b"\x68\xcf\x09\x00\x00", b"\x68\xcb\x09\x00\x00")
    path.write_bytes(data)


def rewrite_options(data, block, chinese):
    strings = []
    position = 0
    for _ in range(16):
        length, = struct.unpack_from("<H", data, position)
        start = position + 2
        position = start + length * 2
        strings.append(data[start:position].decode("utf-16le"))
    if position != len(data):
        raise ValueError("Unexpected TIFF string-table boundary")
    first = (block - 1) * 16
    uncompressed = "不压缩（无损，最快）" if chinese else "None (lossless$ fastest)"
    lzw = "LZW（无损，快）" if chinese else "LZW (lossless$ fast)"
    group4 = "CCITT Group 4（无损，快）" if chinese else "Group 4 (lossless$ fast)"
    packbits = "PackBits（无损，快）" if chinese else "PackBits (lossless$ fast)"
    changes = {
        2001: "1," + uncompressed,
        2002: "4," + group4,
        2003: "3",
        2004: "1," + uncompressed,
        2005: "5," + lzw,
        2006: "32773," + packbits,
    }
    for target, value in changes.items():
        if first <= target < first + 16:
            old = strings[target - first]
            expected = {2001: "1,", 2002: "4,", 2004: "1,", 2005: "7,"}.get(target)
            if (target == 2003 and old != "2") or (target == 2006 and old) or (expected and not old.startswith(expected)):
                raise ValueError(f"Unexpected original TIFF option {target}")
            strings[target - first] = value
    if first <= 2511 < first + 16:
        index = 2511 - first
        summary = "无损压缩" if chinese else "Lossless compression"
        strings[index], substitutions = re.subn(r"JPEG\s*\(7\)|\(7\)\s*JPEG", summary, strings[index])
        if substitutions != 1:
            raise ValueError("Unexpected original TIFF summary for JPEG")
    if first <= 2512 < first + 16:
        index = 2512 - first
        strings[index] = re.sub(r"(?:None|无)(?=\s*$)", uncompressed.replace("$", ","), strings[index])
    return b"".join(struct.pack("<H", len(value) // 2) + value
                    for value in (string.encode("utf-16le") for string in strings))


def widen_options(data, read_field):
    dialog = struct.Struct("<IIHhhhh")
    item = struct.Struct("<IIhhhhH")
    style, _, count, _, _, width, _ = dialog.unpack_from(data)
    if count != 12 or style & 0x40 == 0:
        raise ValueError("Unexpected original TIFF options dialog")
    offset = dialog.size
    for _ in range(3):
        _, offset = read_field(data, offset)
    _, offset = read_field(data, offset + 2)

    output = bytearray(data)
    extra_width = 72
    struct.pack_into("<h", output, 14, width + extra_width)
    widened = set()
    for _ in range(count):
        start = (offset + 3) & ~3
        _, _, x, y, cx, _, identifier = item.unpack_from(data, start)
        kind, offset = read_field(data, start + item.size)
        _, offset = read_field(data, offset)
        length, = struct.unpack_from("<H", data, offset)
        offset += length or 2
        if identifier in (1, 2, 9):
            struct.pack_into("<h", output, start + 8, x + extra_width)
        if identifier in (1003, 1006) or identifier == 65535 and kind == 128 and y == 56:
            struct.pack_into("<h", output, start + 12, cx + extra_width)
            widened.add(identifier)
    if widened != {1003, 1006, 65535} or offset != len(data):
        raise ValueError("Unexpected TIFF compression dialog controls")
    return bytes(output)


def patch_options(path, brand):
    import ctypes
    from ctypes import wintypes

    resources = brand["RESOURCES"]
    api = resources["resource_api"]()
    kind = brand["ordinal"](6)
    kernel = ctypes.WinDLL("kernel32.dll", use_last_error=True, winmode=0x800)
    callback_type = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HMODULE, ctypes.c_void_p,
                                       ctypes.c_void_p, wintypes.WORD, wintypes.LPARAM)
    enumerate_languages = resources["windows_api"](
        kernel, "EnumResourceLanguagesW", wintypes.BOOL, wintypes.HMODULE,
        wintypes.LPCWSTR, wintypes.LPCWSTR, callback_type, wintypes.LPARAM,
    )
    languages = []

    @callback_type
    def read_language(_module, _kind, _name, language, _data):
        languages.append(language)
        return True

    module = resources["check"](api["map"](str(path), None, 0x60))
    try:
        resources["check"](enumerate_languages(module, kind, brand["ordinal"](126), read_language, 0))
    finally:
        resources["check"](api["unmap"](module))
    if len(languages) != 1:
        raise ValueError("Expected one TIFF resources language")
    language = languages[0]
    updates = []
    for block in (126, 157, 158):
        key = brand["ordinal"](block)
        original = resources["read_resource"](api, path, language, kind, key)
        rewritten = rewrite_options(original, block, language == 0x0804)
        if original != rewritten:
            updates.append((kind, key, rewritten))
    if len(updates) < 2:
        raise ValueError("Missing TIFF compression option and summary updates")
    dialog = resources["read_resource"](api, path, language, resources["RT_DIALOG"], "DETAILS")
    updates.append((resources["RT_DIALOG"], "DETAILS", widen_options(dialog, resources["dialog_field"])))
    brand["write_checked"](api, path, language, updates)
