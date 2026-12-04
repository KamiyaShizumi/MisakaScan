"""Keep five native save encoders and apply the paired flower bitmap inserts."""

import struct


ENCODERS = ("Eptif.dll", "EpBmp.dll", "EpPng.dll", "Epjpg.dll", "EpPdf.dll")
RETIRED_ENCODERS = ("Epmtf.dll", "Eppij.dll", "Eppit.dll")
RETIRED_LANGUAGE = ("Epmtfres.dll", "Eppijres.dll", "Eppitres.dll")
# Save plug-ins originally loaded alongside their private auxiliary libraries.
# The PDF libraries, in contrast, are still required by EpPdf.dll.
RETIRED_AUXILIARY = ("EsExf.dll", "EsPimTif.dll")
RETIRED_CORE = RETIRED_ENCODERS + RETIRED_AUXILIARY

SAVE_FORMAT_PATH = 0x2CA10
STRING_COPY = 0xBF2B4
LOAD_BITMAP = 0xBF484
LOAD_IMAGE = 0xBF3A0
GET_MODULE_HANDLE = 0xBF214
GET_PROC_ADDRESS = 0xBF28C
CLOSE_HANDLE = 0xBF29C
REG_CLOSE = 0xBF000
REG_QUERY = 0xBF004
REG_CREATE = 0xBF020
REG_SET = 0xBF024
CREATE_DC = 0xBF058
SELECT_OBJECT = 0xBF05C
DELETE_OBJECT = 0xBF068
DELETE_DC = 0xBF06C
BIT_BLT = 0xBF0D4
SLEEP = 0xBF144
GET_TICK_COUNT = 0xBF2B8
DISPATCH_MESSAGE = 0xBF388
TRANSLATE_MESSAGE = 0xBF38C
PEEK_MESSAGE = 0xBF390
STARTUP_WAIT_CALL = 0x89083
CLOSE_SPLASH = 0x164C0
STARTUP_SPLASH_MS = 450

# Paint calls for Splash, About and the main header. The header's separate
# LoadBitmap calls only read dimensions, so leave those on the faster path.
BITMAP_CALLS = (0x12A8, 0x1630)
HEADER_CALL = 0x16FD1


def filter_install_lists(data):
    """Remove retired Epson entries from the two file-format copy sections."""
    expected = {
        "[ALL_FFMT_ESCORE]": {name.lower() for name in RETIRED_CORE},
        "[ALL_FFMT_RESLANG]": {name.lower() for name in RETIRED_LANGUAGE},
    }
    if not data.startswith(b"\xff\xfe"):
        raise ValueError("Unexpected V550 SIF encoding")
    section = ""
    kept = []
    for line in data.decode("utf-16").splitlines(keepends=True):
        value = line.strip()
        if value.startswith("["):
            section = value
        if value.lower() in expected.get(section, ()):
            expected[section].remove(value.lower())
        else:
            kept.append(line)
    if any(expected.values()):
        raise ValueError(f"Missing retired V550 SIF entries: {expected}")
    return b"\xff\xfe" + "".join(kept).encode("utf-16le")


class X86:
    """Encode the small version-locked x86 additions to the original code."""

    def __init__(self, start):
        self.start = start
        self.code = bytearray()
        self.labels = {}
        self.fixups = []
        self.addresses = []

    @property
    def address(self):
        return self.start + len(self.code)

    def emit(self, instructions):
        self.code.extend(bytes.fromhex(instructions))

    def dword(self, value):
        self.code.extend(struct.pack("<I", value))

    def label(self, name):
        self.labels[name] = self.address

    def relative(self, opcode, target):
        self.emit(opcode)
        self.fixups.append((len(self.code), target))
        self.dword(0)

    def module_base(self, pop, subtract):
        self.emit("e8 00000000")
        return_address = self.address
        self.emit(pop + " " + subtract)
        self.dword(return_address)

    def address_of(self, opcode, name):
        self.emit(opcode)
        self.addresses.append((len(self.code), name))
        self.dword(0)

    def api(self, rva):
        # CALL [EBX + rva], with EBX holding the mapped Esui image base.
        self.emit("ff93")
        self.dword(rva)

    def finish(self):
        for position, target in self.fixups:
            address = self.labels[target] if isinstance(target, str) else target
            struct.pack_into("<i", self.code, position, address - self.start - position - 4)
        for position, name in self.addresses:
            struct.pack_into("<I", self.code, position, self.labels[name])
        return self.code


def add_format_code(data, native, patch_entry):
    def divert(site, original):
        patch_entry(data, site, original, native.address, b"\xe9")

    # The discovery pass used to LoadLibrary and FreeLibrary on every DLL, even
    # PDF dependencies. Allocate exactly the five approved slots. Later calls
    # read the count of plug-ins the existing initializer actually accepted.
    divert(0x2D8F0, "81ec50020000")
    native.emit("83791000")                   # CMP [ECX + 10h], 0
    native.relative("0f84", "first_count")
    native.emit("8b4118 c3")                  # MOV EAX, [ECX + 18h]; RET
    native.label("first_count")
    native.emit("b8")
    native.dword(len(ENCODERS))
    native.emit("c3")

    # Keep the original loading, EPScanEntry validation, record creation and
    # error handling. Replace only the directory enumeration and filename copy.
    divert(0x2E5BF, "508bd9e849e4ffff")
    native.emit("50 8bd9")                    # PUSH path; MOV EBX, ECX (state)
    native.relative("e8", SAVE_FORMAT_PATH)
    native.emit("89442418 33ed")              # Save filename pointer, zero record stride.
    native.emit("896c2410 896c2414")          # Accepted count and next file index.
    native.relative("e9", 0x2E610)

    site = 0x2E617                           # Original slot-capacity check.
    if data[site:site + 6] != bytes.fromhex("0f8ed3000000"):
        raise ValueError("Unexpected save-format capacity check")
    struct.pack_into("<i", data, site + 2, 0x2E6FB - site - 6)

    divert(0x2E61D, "8b4424188d542448")
    native.emit("8b442414")                  # MOV EAX, file index
    native.emit("8d0440")                    # LEA EAX, [EAX + EAX*2]
    native.module_base("5a", "81ea")         # Map base in EDX.
    native.emit("8bba")                      # MOV EDI, [EDX + lstrcpyA IAT]
    native.dword(STRING_COPY)
    native.emit("8d9482")                    # LEA EDX, [EDX + EAX*4 + filename table]
    table_address = len(native.code)
    native.dword(0)
    native.emit("52 ff74241c ffd7")           # lstrcpyA(path end, ordered filename)
    native.relative("e9", 0x2E629)

    divert(0x2E6D1, "8d4c241c5156")
    native.emit("ff442414")                  # INC file index
    native.emit("837c2414")
    native.emit(f"{len(ENCODERS):02x}")       # CMP file index, number of encoders
    native.relative("0f82", 0x2E610)         # Continue using the original capacity check.
    native.relative("e9", 0x2E6FB)           # No search handle to close.

    struct.pack_into("<I", native.code, table_address, native.address)
    for name in ENCODERS:
        filename = name.encode("ascii")
        if len(filename) >= 12:
            raise ValueError(f"Encoder name does not fit the native table: {name}")
        native.code.extend(filename.ljust(12, b"\0"))


def clear_relocations(data, sites):
    """Deactivate HIGHLOW entries for the replaced resource API calls."""
    pe, = struct.unpack_from("<I", data, 0x3C)
    count, = struct.unpack_from("<H", data, pe + 6)
    opt_size, = struct.unpack_from("<H", data, pe + 20)
    opt = pe + 24
    if struct.unpack_from("<H", data, opt)[0] != 0x10B:
        raise ValueError("Expected a 32-bit Esui DLL")
    rva, length = struct.unpack_from("<II", data, opt + 96 + 5 * 8)
    start = None
    for index in range(count):
        section = opt + opt_size + index * 40
        _, virtual, size, offset = struct.unpack_from("<4I", data, section + 8)
        if virtual <= rva and rva + length <= virtual + size:
            start = offset + rva - virtual
            break
    if start is None:
        raise ValueError("Esui base relocation directory is missing")

    remaining = set(sites)
    end = start + length
    while start < end:
        page, size = struct.unpack_from("<II", data, start)
        if size < 8 or size % 2 or start + size > end:
            raise ValueError("Invalid Esui relocation block")
        for offset in range(start + 8, start + size, 2):
            value, = struct.unpack_from("<H", data, offset)
            within_page = value & 0xFFF
            if page + within_page in remaining:
                if value >> 12 != 3:
                    raise ValueError(f"Unexpected relocation at {page + within_page:#x}")
                struct.pack_into("<H", data, offset, within_page)
                remaining.remove(page + within_page)
        start += size
    if remaining:
        raise ValueError(f"Missing Esui relocations: {remaining}")


def extend_theme_state(data):
    """Reserve one zero-initialized DWORD in Esui's writable virtual section."""
    pe, = struct.unpack_from("<I", data, 0x3C)
    count, = struct.unpack_from("<H", data, pe + 6)
    opt_size, = struct.unpack_from("<H", data, pe + 20)
    sections = pe + 24 + opt_size
    for index in range(count):
        section = sections + index * 40
        name, size, rva, raw_size = struct.unpack_from("<8sIII", data, section)
        if name.rstrip(b"\0") == b".data":
            following, = struct.unpack_from("<I", data, section + 40 + 12)
            if (size, rva, raw_size, following) != (0x4DA24, 0xD1000, 0x4B000, 0x11F000):
                raise ValueError("Unexpected Esui writable virtual section")
            struct.pack_into("<I", data, section + 8, size + 4)
            return rva + size
    raise ValueError("Missing Esui writable virtual section")


def add_theme_sequence(native, state, themes):
    # Stored state is 1 + this process's theme, or zero before first paint.
    native.label("launch_theme")
    native.emit("8b83")
    native.dword(state)
    native.emit("85c0")
    native.relative("0f84", "select_launch_theme")
    native.emit("48 c3")                    # Return the already selected index.
    native.label("select_launch_theme")
    native.emit("55 8bec 56 57 83ec1c 33ff")  # EDI is the default theme.
    native.address_of("8d83", "kernel")
    native.emit("50")
    native.api(GET_MODULE_HANDLE)
    native.emit("8bf0 85f6")
    native.relative("0f84", "commit_theme")
    for api_name, slot in (("release_mutex", "f0"), ("wait_for_mutex", "ec"), ("create_mutex", None)):
        native.address_of("8d83", api_name)
        native.emit("50 56")
        native.api(GET_PROC_ADDRESS)
        native.emit("85c0")
        native.relative("0f84", "commit_theme")
        if slot is not None:
            native.emit("8945" + slot)

    native.address_of("8d93", "mutex_name")
    native.emit("52 6a00 6a00 ffd0")         # CreateMutexA(NULL, FALSE, name).
    native.emit("85c0")
    native.relative("0f84", "commit_theme")
    native.emit("8945f4 68e8030000 50 ff55ec")  # Wait up to one second.
    native.emit("85c0")
    native.relative("0f84", "locked_theme")
    native.emit("3d80000000")                # A process can leave an abandoned mutex.
    native.relative("0f85", "close_mutex")

    native.label("locked_theme")
    native.emit("8b83")                     # Another UI thread may have painted first.
    native.dword(state)
    native.emit("85c0")
    native.relative("0f85", "release_mutex_handle")

    native.address_of("8d93", "registry_path")
    native.emit("8d45e8 6a00 50 6a00 6a03 6a00 6a00 6a00 52 6801000080")
    native.api(REG_CREATE)
    native.emit("85c0")
    native.relative("0f85", "release_mutex_handle")
    native.emit("8b75e8 897de4 897de0 c745dc04000000")
    native.address_of("8d93", "registry_value")
    native.emit("8d45dc 50 8d45e4 50 8d45e0 50 6a00 52 56")
    native.api(REG_QUERY)
    native.emit("85c0")
    native.relative("0f85", "advance_theme")
    native.emit("837de004")
    native.relative("0f85", "advance_theme")
    native.emit("837ddc04")
    native.relative("0f85", "advance_theme")
    native.emit("8b45e4")
    native.emit(f"83f8{themes:02x}")
    native.relative("0f83", "advance_theme")
    native.emit("8bf8")

    native.label("advance_theme")
    native.emit("8d4701")
    native.emit(f"83f8{themes:02x}")
    native.relative("0f82", "save_next_theme")
    native.emit("33c0")
    native.label("save_next_theme")
    native.emit("8945e4 8d45e4")
    native.address_of("8d93", "registry_value")
    native.emit("6a04 50 6a04 6a00 52 56")
    native.api(REG_SET)
    native.emit("56")
    native.api(REG_CLOSE)

    # Publish the theme before releasing the mutex to another paint thread.
    native.emit("33c0 8d5701 f00fb193")
    native.dword(state)
    native.label("release_mutex_handle")
    native.emit("ff75f4 ff55f0")
    native.label("close_mutex")
    native.emit("ff75f4")
    native.api(CLOSE_HANDLE)

    native.label("commit_theme")
    native.emit("33c0 ba01000000 f00fb193")  # Cache rose on lookup or permission failure.
    native.dword(state)
    native.emit("8b83")
    native.dword(state)
    native.emit("48 83c41c 5f 5e 5d c3")

    for label, text in (
        ("kernel", "kernel32.dll"),
        ("create_mutex", "CreateMutexA"),
        ("wait_for_mutex", "WaitForSingleObject"),
        ("release_mutex", "ReleaseMutex"),
        ("mutex_name", r"Local\MISAKA.Scan.FlowerSequence"),
        ("registry_path", r"Software\MisakaChey\MISAKA Scan"),
        ("registry_value", "NextFlower"),
    ):
        native.label(label)
        native.code.extend(text.encode("ascii") + b"\0")



def add_flower_code(data, native, patch_entry, art):
    add_theme_sequence(native, extend_theme_state(data), len(art["THEMES"]))
    clear_relocations(data, [site + 2 for site in (*BITMAP_CALLS, HEADER_CALL)])
    for site in BITMAP_CALLS:
        patch_entry(data, site, "ff1584f40b10", native.address, b"\xe8")
    add_bitmap_loader(native, LOAD_BITMAP, 2)
    patch_entry(data, HEADER_CALL, "ff15a0f30b10", native.address, b"\xe8")
    add_bitmap_loader(native, LOAD_IMAGE, 6)

    # HBITMAP ApplyFlower(HINSTANCE module, LPCSTR resource, HBITMAP base).
    # EBX holds the mapped module base. Preserve the base bitmap on GDI failure.
    native.label("apply_flower")
    native.emit("55 8bec 53 56 57 83ec10")
    native.emit("8b7510 85f6")              # ESI = returned bitmap.
    native.relative("0f84", "bitmap_return")

    native.relative("e8", "launch_theme")
    native.emit("8bd0")
    native.emit("837d0c64")                 # Header bitmap 100
    native.relative("0f84", "header_tile")
    native.emit("81c2")
    native.dword(art["SPLASH_TILE_ID"])
    native.relative("e9", "load_tile")
    native.label("header_tile")
    native.emit("81c2")
    native.dword(art["HEADER_TILE_ID"])
    native.label("load_tile")
    native.emit("52 ff7508")
    native.api(LOAD_BITMAP)
    native.emit("8bf8 85ff")                 # EDI = insert.
    native.relative("0f84", "bitmap_return")

    native.emit("6a00")
    native.api(CREATE_DC)
    native.emit("85c0")
    native.relative("0f84", "delete_tile")
    native.emit("8945f0 6a00")               # EBP-10h = destination DC.
    native.api(CREATE_DC)
    native.emit("85c0")
    native.relative("0f84", "delete_destination")
    native.emit("8945ec 56 ff75f0")          # EBP-14h = source DC. Select destination.
    native.api(SELECT_OBJECT)
    native.emit("85c0")
    native.relative("0f84", "delete_source")
    native.emit("8945e8 57 ff75ec")          # EBP-18h = old destination. Select insert.
    native.api(SELECT_OBJECT)
    native.emit("85c0")
    native.relative("0f84", "restore_destination")
    native.emit("8945e4")                    # EBP-1ch = old source bitmap.
    native.emit("682000cc00 6a00 6a00 ff75ec")
    native.emit("837d0c64")
    native.relative("0f84", "header_rect")
    for label, key in (("splash_rect", "SPLASH_BOX"), ("header_rect", "HEADER_BOX")):
        native.label(label)
        x, y, right, bottom = art[key]
        for value in (bottom - y, right - x, y, x):
            native.emit("68")
            native.dword(value)
        if key == "SPLASH_BOX":
            native.relative("e9", "copy_tile")
    native.label("copy_tile")
    native.emit("ff75f0")
    native.api(BIT_BLT)

    native.emit("ff75e4 ff75ec")            # Restore the stock objects before release.
    native.api(SELECT_OBJECT)
    native.label("restore_destination")
    native.emit("ff75e8 ff75f0")
    native.api(SELECT_OBJECT)
    native.label("delete_source")
    native.emit("ff75ec")
    native.api(DELETE_DC)
    native.label("delete_destination")
    native.emit("ff75f0")
    native.api(DELETE_DC)
    native.label("delete_tile")
    native.emit("57")
    native.api(DELETE_OBJECT)
    native.label("bitmap_return")
    native.emit("8bc6 83c410 5f 5e 5b 5d c20c00")


def add_bitmap_loader(native, api, arguments):
    # Keep each original API's stdcall argument order, return and cleanup.
    native.emit("55 8bec 53")
    native.module_base("5b", "81eb")
    for offset in reversed(range(8, 8 + arguments * 4, 4)):
        native.emit(f"ff75{offset:02x}")
    native.api(api)
    native.emit("50 ff750c ff7508")
    native.relative("e8", "apply_flower")
    native.emit(f"5b 5d c2{arguments * 4:02x}00")


def add_startup_wait(data, native, patch_entry):
    # The startup caller always creates a timed splash. Keep the stock wait
    # function at 0x1050 for its other callers, including the About window.
    patch_entry(data, STARTUP_WAIT_CALL, "e8c87ff7ff", native.address, b"\xe8")
    native.emit("53 56 57 83ec24 8bf1 33ff")  # ESI = splash, EDI = wait function.
    native.module_base("5b", "81eb")
    native.address_of("8d83", "startup_user32")
    native.emit("50")
    native.api(GET_MODULE_HANDLE)
    native.emit("85c0")
    native.relative("0f84", "splash_poll")
    native.address_of("8d93", "startup_message_wait")
    native.emit("52 50")
    native.api(GET_PROC_ADDRESS)
    native.emit("8bf8")

    native.label("splash_poll")
    native.emit("837e2001")
    native.relative("0f84", "splash_done")
    native.api(GET_TICK_COUNT)
    native.emit("2b4624 3d")                 # Unsigned elapsed time, including tick wrap.
    native.dword(STARTUP_SPLASH_MS)
    native.relative("0f83", "splash_done")
    native.emit("ba")
    native.dword(STARTUP_SPLASH_MS)
    native.emit("2bd0 89542420")             # Save remaining milliseconds after MSG.
    native.emit("8bc4 6a01 6a00 6a00 6a00 50")
    native.api(PEEK_MESSAGE)
    native.emit("85c0")
    native.relative("0f85", "splash_dispatch")

    native.emit("85ff")
    native.relative("0f84", "splash_sleep")
    # MsgWaitForMultipleObjectsEx(0, NULL, remaining, QS_ALLINPUT, MWMO_INPUTAVAILABLE).
    native.emit("6a04 68ff040000 ff742428 6a00 6a00 ffd7 83f8ff")
    native.relative("0f85", "splash_poll")
    native.emit("33ff")                      # Fall back if the API returns WAIT_FAILED.
    native.label("splash_sleep")
    native.emit("6a0a")
    native.api(SLEEP)
    native.relative("e9", "splash_poll")

    native.label("splash_dispatch")
    native.emit("8bc4 50")
    native.api(TRANSLATE_MESSAGE)
    native.emit("8bc4 50")
    native.api(DISPATCH_MESSAGE)
    native.relative("e9", "splash_poll")
    native.label("splash_done")
    native.emit("8bce")
    native.relative("e8", CLOSE_SPLASH)
    native.emit("83c424 5f 5e 5b c3")

    native.label("startup_user32")
    native.code.extend(b"user32.dll\0")
    native.label("startup_message_wait")
    native.code.extend(b"MsgWaitForMultipleObjectsEx\0")


def patch_code(data, start, patch_entry, art, startup_fixes=False):
    native = X86(start)
    add_format_code(data, native, patch_entry)
    add_flower_code(data, native, patch_entry, art)
    if startup_fixes:
        add_startup_wait(data, native, patch_entry)
    return native.finish()
