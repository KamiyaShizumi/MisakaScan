"""Make Esui restore saved preview bounds inside a current monitor's work area."""

import struct


RESTORE = 0x522AF
DEFAULT = 0x522B9
CONTINUE = 0x523D1
STUB = 0xBE8ED
GET_MODULE_HANDLE = 0xBF214
GET_PROC_ADDRESS = 0xBF28C
ROW_CALL = 0x59F3F
ROW_COPY = 0x520D0
GET_DLG_ITEM = 0xBF470
INVALIDATE_RECT = 0xBF46C
PREVIEW_DIALOG = 0x5C2C0
CONFIG_PREVIEW_DIALOG = 0x1C100
GET_WINDOW_LONG = 0xBF45C
FILL_RECT = 0xBF398
GET_STOCK_OBJECT = 0xBF050
SET_STRETCH_MODE = 0xBF060
STRETCH_DIBITS = 0xBF108
GET_CURRENT_THREAD = 0xBF1B4
UPDATE_WINDOW = 0xBF44C
SPLASH_SHOW = 0x89078
FILTER_COMMAND = 0x6770
IMAGE_TYPE_LOAD = 0x6D99D
IMAGE_TYPE_STORE = 0x6D9C9
NORMAL_MARQUEE_LIMIT = 64


def image_type_order_code(offset):
    # Iterate 0, 1, 3, 4, 5, 6, 2. Keep each name with its original type code,
    # including when the device removes unsupported depths from the list.
    code = bytearray.fromhex("89f9 83f902 720d 83f906 7507 b902000000 eb01 41")
    code.extend(bytes.fromhex("81c14f0c0000 58 51 50 e900000000"))
    struct.pack_into("<i", code, len(code)-4, 0x89710 - (offset + len(code)))
    return bytes(code)


def image_type_store_code():
    return bytes.fromhex("52 89fa 83fa02 720d 83fa06 7507 ba02000000 eb01 42 "
                         "89540e04 5a 8b4530 c3")


def confirm_filter_code(offset):
    code = bytearray()
    branches = []
    click = []

    def emit(op):
        code.extend(bytes.fromhex(op))

    def rel(op, refs):
        emit(op)
        refs.append(len(code))
        emit("00000000")

    def bind(refs, target):
        for index in refs:
            struct.pack_into("<i", code, index, target - (offset + index + 4))

    # BS_3STATE is manually toggled by the OEM handler after this hook. A
    # currently unchecked box is therefore an enable request.
    emit("0fb7e8 3bc5")
    rel("0f85", branches)
    for control in (0x497, 0x482, 0x49a, 0x4a4, 0x49b, 0x49c):
        emit("81fd")
        code.extend(struct.pack("<I", control))
        rel("0f84", click)
    rel("e9", branches)
    bind(click, offset + len(code))
    emit("50 53 e800000000 5b 81eb")
    code.extend(struct.pack("<I", offset + len(code) - 3))
    emit("57 ff9328f40b00")     # Move keyboard focus away from the clicked checkbox.
    emit("55 57 ff932cf40b00")  # IsDlgButtonChecked
    emit("85c0")
    unchecked = []
    rel("0f85", unchecked)
    emit("6864010000 8d83")
    title_pos = len(code)
    emit("00000000 50 8d83")
    text_pos = len(code)
    emit("00000000 50 57 ff937cf30b00 83f806")
    rel("0f84", unchecked)
    emit("5b 58")
    skip = []
    rel("e9", skip)
    bind(skip, 0x6C06)
    bind(unchecked, offset + len(code))
    emit("5b 58")
    bind(branches, offset + len(code))
    emit("8d8d12fcffff")
    resume = []
    rel("e9", resume)
    bind(resume, FILTER_COMMAND + 9)
    for pos, value in ((title_pos, b"MISAKA Scan"), (text_pos, b"Enable this scan adjustment?")):
        struct.pack_into("<I", code, pos, offset + len(code))
        code.extend(value + b"\0")
    return bytes(code)


def startup_splash_code(offset, shorten_wait=True):
    # ESI is the splash object. Show, raise and paint its completed HWND before
    # the original startup timer and message loop begin.
    code = bytearray.fromhex("53 e800000000 5b 81eb")
    code.extend(struct.pack("<I", offset + 6))
    code.extend(bytes.fromhex("6a43 6a00 6a00 6a00 6a00 6aff ff760c ff9368f40b00"))
    code.extend(bytes.fromhex("ff760c ff934cf40b00 5b 6a01 8bce e800000000"))
    struct.pack_into("<i", code, len(code) - 4, 0x1030 - (offset + len(code)))
    # The common timer is also used by About. Only the startup caller credits
    # time already spent; the original polling and destruction are unchanged.
    if shorten_wait:
        code.extend(bytes.fromhex("816e240e060000"))  # 2000 - 1550 = 450 ms.
    code.append(0xc3)
    return bytes(code)


def restore_code():
    code = bytearray()
    symbols = {}
    references = []

    def emit(hex_bytes):
        code.extend(bytes.fromhex(hex_bytes))

    def label(name):
        symbols[name] = STUB + len(code)

    def relative(opcode, target):
        emit(opcode)
        references.append((len(code), target, STUB + len(code) + 4))
        emit("00000000")

    def push_string(name):
        emit("8d83")  # lea eax, [ebx + name RVA]
        references.append((len(code), name, 0))
        emit("00000000 50")

    # Original registers on entry are ECX = &{x,y}, EDI = width, EAX = height.
    # Locals hold x, y, width, height, MONITORINFO and the returned HMONITOR.
    emit("53 55 83ec38")
    emit("8b11 891424 8b5104 89542404 897c2408 8944240c")
    emit("e800000000 5b 81eb")  # call/pop gives the image base without a new PE relocation.
    code.extend(struct.pack("<I", STUB + len(code) - 3))
    push_string("user32")
    emit("ff93")
    code.extend(struct.pack("<I", GET_MODULE_HANDLE))
    emit("85c0")
    relative("0f84", "fallback")
    emit("89c5")
    push_string("monitor_from_point")
    emit("55 ff93")
    code.extend(struct.pack("<I", GET_PROC_ADDRESS))
    emit("85c0")
    relative("0f84", "fallback")
    # MonitorFromPoint({x,y}, MONITOR_DEFAULTTONEAREST).
    emit("8b4c2404 8b1424 6a02 51 52 ffd0 85c0")
    relative("0f84", "fallback")
    emit("89442434")
    push_string("get_monitor_info")
    emit("55 ff93")
    code.extend(struct.pack("<I", GET_PROC_ADDRESS))
    emit("85c0")
    relative("0f84", "fallback")
    emit("c744241028000000 8d4c2410 8b542434 51 52 ffd0 85c0")
    relative("0f84", "fallback")

    # Protect the original layout's child controls from zero or negative sizes.
    # Clamp to min(320x260, work area). Clamp the position after the size.
    emit("8b7c2408 ba40010000 39d7 0f4cfa")
    emit("8b44240c ba04010000 39d0 0f4cc2")
    emit("8b54242c 2b542424")
    relative("0f8e", "fallback")
    emit("39d7 0f4ffa")
    emit("8b542430 2b542428")
    relative("0f8e", "fallback")
    emit("39d0 0f4fc2")
    emit("8b2c24 8b542424 39d5 0f4cea 8b54242c 29fa 39d5 0f4fea")
    emit("8b4c2404 8b542428 39d1 0f4cca 8b542430 29c2 39d1 0f4fca")
    emit("83c43c 5b")
    relative("e9", CONTINUE)

    label("fallback")
    emit("83c438 5d 5b")
    relative("e9", DEFAULT)
    for name, value in (("user32", b"USER32.dll"), ("monitor_from_point", b"MonitorFromPoint"),
                        ("get_monitor_info", b"GetMonitorInfoA")):
        label(name)
        code.extend(value + b"\0")
    for position, target, origin in references:
        dest = symbols[target] if isinstance(target, str) else target
        struct.pack_into("<i", code, position, dest - origin)
    return bytes(code)


def preview_row_code(offset):
    code = bytearray.fromhex("56 8bf1 ff74240c ff74240c e800000000")
    struct.pack_into("<i", code, 12, ROW_COPY - offset - len(code))
    # Preserve the callback result. Force a paint only when the acquisition
    # callback runs on the window's thread and could otherwise starve WM_PAINT.
    code.extend(bytes.fromhex("50 e800000000 5a 81ea"))
    code.extend(struct.pack("<I", offset + len(code) - 3))
    branches = []
    for condition in ("84c0 7400", "837e4600 7500"):
        code.extend(bytes.fromhex(condition))
        branches.append(len(code) - 1)
    # Preserve the image base in EDX while asking for the full-preview child HWND.
    code.extend(bytes.fromhex("52 6801040000 ff760c ff92"))
    code.extend(struct.pack("<I", GET_DLG_ITEM))
    code.extend(bytes.fromhex("5a 85c0 7400"))
    branches.append(len(code) - 1)
    # Keep the child HWND and image base across volatile Win32 registers.
    code.extend(bytes.fromhex("52 50 6a00 6a00 50 ff92"))
    code.extend(struct.pack("<I", INVALIDATE_RECT))
    code.extend(bytes.fromhex("8b542404 8d82"))
    user_name = len(code)
    code.extend(b"\0" * 4)
    code.extend(bytes.fromhex("50 ff92"))
    code.extend(struct.pack("<I", GET_MODULE_HANDLE))
    code.extend(bytes.fromhex("85c0 74"))
    no_module = len(code)
    code.append(0)
    code.extend(bytes.fromhex("8b542404 8d8a"))
    thread_name = len(code)
    code.extend(b"\0" * 4)
    code.extend(bytes.fromhex("51 50 ff92"))
    code.extend(struct.pack("<I", GET_PROC_ADDRESS))
    code.extend(bytes.fromhex("85c0 74"))
    no_proc = len(code)
    code.append(0)
    code.extend(bytes.fromhex("8b0c24 6a00 51 ffd0 50 8b542408 ff92"))
    code.extend(struct.pack("<I", GET_CURRENT_THREAD))
    code.extend(bytes.fromhex("59 39c8 75"))
    other_thread = len(code)
    code.append(0)
    code.extend(bytes.fromhex("8b542404 ff3424 ff92"))
    code.extend(struct.pack("<I", UPDATE_WINDOW))
    cleanup = len(code)
    code.extend(bytes.fromhex("83c408"))
    end = len(code)
    code.extend(bytes.fromhex("58 5e c20800"))
    for branch, target in [(branch, end) for branch in branches] + [
        (no_module, cleanup), (no_proc, cleanup), (other_thread, cleanup),
    ]:
        distance = target - branch - 1
        if not -128 <= distance <= 127:
            raise ValueError("Preview callback branch out of range")
        struct.pack_into("<b", code, branch, distance)
    struct.pack_into("<I", code, user_name, offset + len(code))
    code.extend(b"USER32.dll\0")
    struct.pack_into("<I", code, thread_name, offset + len(code))
    code.extend(b"GetWindowThreadProcessId\0")
    return bytes(code)


def preview_paint_code(offset):
    """Draw the live DIB from the dialog's owner-draw callback while acquisition is active."""
    code = bytearray()
    fallback = []

    def emit(value):
        code.extend(bytes.fromhex(value))

    def reject(condition):
        emit(condition)
        fallback.append(len(code))
        emit("00000000")

    def api(rva):
        emit("ff93")
        code.extend(struct.pack("<I", rva))

    emit("55 89e5 53 56 57")
    emit("837d0c2b")  # WM_DRAWITEM
    reject("0f85")
    emit("8b7514 85f6")
    reject("0f84")
    emit("817e0401040000")
    reject("0f85")
    emit("e800000000 5b 81eb")
    code.extend(struct.pack("<I", offset + len(code) - 3))
    emit("ff7508")
    api(0xBF420)  # IsWindowEnabled(parent) is false while the original preview scans.
    emit("85c0")
    reject("0f85")
    emit("6a08 ff7508")
    api(GET_WINDOW_LONG)
    emit("85c0")
    reject("0f84")
    emit("83784600")
    reject("0f85")
    emit("8bb8ae020000 85ff")
    reject("0f84")
    emit("8b90b2020000 85d2")
    reject("0f84")
    emit("66837f0e18")  # Only packed 24-bit preview DIBs.
    reject("0f85")
    emit("52 6a03")  # DKGRAY_BRUSH for uncovered parts of the owner-draw area.
    api(GET_STOCK_OBJECT)
    emit("50 8d461c 50 ff7618")
    api(FILL_RECT)
    emit("6a03 ff7618")  # COLORONCOLOR
    api(SET_STRETCH_MODE)
    emit("5a 68 2000cc00 6a00 57 52 ff7708 ff7704 6a00 6a00")
    emit("8b4628 2b4620 50 8b4624 2b461c 50 ff7620 ff761c ff7618")
    api(STRETCH_DIBITS)
    emit("b801000000 5f 5e 5b 5d c21000")  # DLGPROC uses stdcall and pops its four arguments.
    default = offset + len(code)
    emit("5f 5e 5b 5d 83ec30 53 56 e900000000")
    struct.pack_into("<i", code, len(code) - 4, PREVIEW_DIALOG + 5 - (offset + len(code)))
    for position in fallback:
        struct.pack_into("<i", code, position, default - (offset + position + 4))
    return bytes(code)


def config_launch_code(offset):
    """Handle clicks on the new buttons in the native configuration property page."""
    code = bytearray()
    labels = {}
    fixups = []

    def emit(value):
        code.extend(bytes.fromhex(value))

    def api(rva):
        emit("ff93")
        code.extend(struct.pack("<I", rva))

    def jump(opcode, target):
        emit(opcode)
        fixups.append((len(code), target, True))
        emit("00000000")

    def string(name):
        emit("8d83")
        fixups.append((len(code), name, False))
        emit("00000000 50")

    emit("55 89e5 53 56 57")
    emit("817d0c11010000")  # WM_COMMAND
    jump("0f85", "fallback")
    emit("837d1400")  # Button notifications have a control handle.
    jump("0f84", "fallback")
    emit("8b7510 81fe001c0000")  # BN_CLICKED and identifier 0x1c00.
    jump("0f84", "launch")
    emit("81fe101c0000")
    jump("0f84", "launch")
    emit("81fe201c0000")
    jump("0f85", "fallback")
    labels["launch"] = len(code)
    emit("e800000000 5b 81eb")
    code.extend(struct.pack("<I", offset + len(code) - 3))
    emit("ff7508")
    api(0xBF344)  # GetParent: property page -> modal property sheet.
    emit("85c0")
    jump("0f84", "handled")
    emit("89c7 81fe201c0000")
    jump("0f85", "companion")
    emit("57")
    api(0xBF344)  # Property sheet -> main scan window.
    emit("85c0")
    jump("0f84", "handled")
    emit("89c6 6801040000 56")
    api(GET_DLG_ITEM)
    emit("85c0")
    jump("0f84", "handled")
    # Post Cancel first, then enqueue the same BN_CLICKED as the native Preview button.
    emit("50 6a00 6a05 6871040000 57")
    api(0xBF3B8)  # PostMessageA, PSM_PRESSBUTTON / PSBTN_CANCEL.
    emit("85c0 58")
    jump("0f84", "handled")
    emit("50 6801040000 6811010000 56")
    api(0xBF3B8)
    jump("e9", "handled")
    labels["companion"] = len(code)
    # Use the current executable's directory, then append the bundled launcher path.
    emit("81ec08010000 89e7 6804010000 57 6a00")
    api(0xBF2B0)  # GetModuleFileNameA
    emit("85c0")
    jump("0f84", "error")
    emit("3dd5000000")
    jump("0f87", "error")
    labels["slash"] = len(code)
    emit("85c0")
    jump("0f84", "error")
    emit("48 803c075c")
    jump("0f85", "slash")
    emit("40 8d1407")
    string("launcher")
    emit("52")
    api(0xBF2B4)  # lstrcpyA
    emit("6a01 6a00 81fe001c0000")
    jump("0f85", "single")
    string("extra_arg")
    jump("e9", "invoke")
    labels["single"] = len(code)
    string("single_arg")
    labels["invoke"] = len(code)
    emit("57 6a00 ff7508")
    api(0xBF2D0)  # ShellExecuteA
    emit("83f820")
    jump("0f87", "dismiss")
    labels["error"] = len(code)
    emit("6a30")
    string("title")
    string("error_text")
    emit("ff7508")
    api(0xBF37C)  # MessageBoxA
    labels["done"] = len(code)
    emit("81c408010000")
    jump("e9", "handled")
    labels["dismiss"] = len(code)
    emit("ff7508")
    api(0xBF344)
    emit("6a00 6a05 6871040000 50")
    api(0xBF3B8)
    jump("e9", "done")
    labels["handled"] = len(code)
    emit("b801000000 5f 5e 5b 5d c21000")
    labels["fallback"] = len(code)
    emit("5f 5e 5b 5d 8b442408 83ec10 e900000000")
    struct.pack_into("<i", code, len(code) - 4, CONFIG_PREVIEW_DIALOG + 7 - (offset + len(code)))
    for key, value in (("launcher", b"MisakaScanTools\\MisakaScanLauncher.exe"), ("extra_arg", b"extra"),
                       ("single_arg", b"single"), ("title", b"MISAKA Scan"),
                       ("error_text", b"The bundled scan tools could not be opened.")):
        labels[key] = len(code)
        code.extend(value + b"\0")
    for position, target, relative in fixups:
        value = labels[target] - position - 4 if relative else offset + labels[target]
        struct.pack_into("<i", code, position, value)
    return bytes(code)


def patch_professional_mode(data):
    # Enter Professional and suppress the settings pane while retaining its object.
    patches = (
        (0x890EF, "7506c70740000000", "9090c70710000000"),
        (0x891FF, "83f810740583f8207537", "eb3f9090909090909090"),
        (0x891F4, "7413", "744a"),
        (0x892A7, "0f845cffffff", "0f8493ffffff"),
        (0x131E0, "8b490c83ec", "33c0c39090"),
        (0x11208, "57e882520000", "909090909090"),
    )
    for start, old, new in patches:
        original, replacement = bytes.fromhex(old), bytes.fromhex(new)
        if len(original) != len(replacement) or data[start:start + len(original)] != original:
            raise ValueError(f"Unexpected Professional mode code at {start:#x}")
        data[start:start + len(original)] = replacement


def patch_entry(data, entry, original, stub, opcode):
    old = bytes.fromhex(original)
    if data[entry:entry + len(old)] != old:
        raise ValueError(f"Unexpected scanner UI code at {entry:#x}")
    data[entry:entry + len(old)] = opcode + struct.pack("<i", stub - entry - 5) + b"\x90" * (len(old) - 5)


def append_text(data, code):
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    text = pe + 24 + struct.unpack_from("<H", data, pe + 20)[0]
    name, size, address, raw_size, file_offset = struct.unpack_from("<8sIIII", data, text)
    if (name.rstrip(b"\0"), address + size, address, file_offset) != (b".text", STUB, 0x1000, 0x1000):
        raise ValueError("Unexpected Esui executable section")
    if STUB + len(code) > address + raw_size or any(data[STUB:STUB + len(code)]):
        raise ValueError("Esui executable padding is unavailable")
    struct.pack_into("<I", data, text + 8, size + len(code))
    data[STUB:STUB + len(code)] = code


def patch_basic_window(path, patch_document_source=None, extra_patches=()):
    data = bytearray(path.read_bytes())
    code = bytearray()
    for entry, original, opcode, make_code in (
        (SPLASH_SHOW, "6a018bcee8af7ff7ff", b"\xe8",
         lambda offset: startup_splash_code(offset, shorten_wait=False)),
        (FILTER_COMMAND, "0fb7e88d8d12fcffff", b"\xe9", confirm_filter_code),
        (IMAGE_TYPE_LOAD, "8d8f4f0c000051e867bd0100", b"\xe8", image_type_order_code),
        (IMAGE_TYPE_STORE, "897c0e048b4530", b"\xe8", lambda _: image_type_store_code()),
    ):
        stub = STUB + len(code)
        patch_entry(data, entry, original, stub, opcode)
        code.extend(make_code(stub))
    patch_professional_mode(data)
    if patch_document_source:
        code.extend(patch_document_source(data, STUB + len(code), patch_entry))
    for patch in extra_patches:
        code.extend(patch(data, STUB + len(code), patch_entry))
    append_text(data, code)
    path.write_bytes(data)


def patch_window(path, include_scan_tools=False):
    data = bytearray(path.read_bytes())
    original = bytes.fromhex("8b298b4904e918010000")
    if data[RESTORE:DEFAULT] != original:
        raise ValueError("Unexpected Esui preview restore instructions")
    restore = restore_code()
    row_stub = STUB + len(restore)
    row = preview_row_code(row_stub)
    paint_stub = row_stub + len(row)
    code = restore + row + preview_paint_code(paint_stub)
    if include_scan_tools:
        config_stub = STUB + len(code)
        code += config_launch_code(config_stub)
        splash_stub = STUB + len(code)
        code += startup_splash_code(splash_stub)
        filters_stub = STUB + len(code)
        code += confirm_filter_code(filters_stub)
        types_stub = STUB + len(code)
        code += image_type_order_code(types_stub)
        types_store_stub = STUB + len(code)
        code += image_type_store_code()
        entry = CONFIG_PREVIEW_DIALOG
        if data[entry:entry + 7] != bytes.fromhex("8b44240883ec10"):
            raise ValueError("Unexpected Esui configuration page entry")
        data[entry:entry + 7] = b"\xe9" + struct.pack("<i", config_stub - entry - 5) + b"\x90\x90"
        for entry, original, stub, opcode in (
            (SPLASH_SHOW, "6a018bcee8af7ff7ff", splash_stub, b"\xe8"),
            (FILTER_COMMAND, "0fb7e88d8d12fcffff", filters_stub, b"\xe9"),
            (IMAGE_TYPE_LOAD, "8d8f4f0c000051e867bd0100", types_stub, b"\xe8"),
            (IMAGE_TYPE_STORE, "897c0e048b4530", types_store_stub, b"\xe8"),
        ):
            patch_entry(data, entry, original, stub, opcode)
        patch_professional_mode(data)
        # The native preview and the scan queue share a dynamically allocated
        # region list. These are its normal-preview interaction limits.
        for start, original in (
            (0x49091, "837c2410327c"),  # Hit testing: allow drawing when count < limit.
            (0x491A4, "83f8320f85"),    # Mouse release at the limit preserves selection.
            (0x5082B, "837c244c327d"),  # Copy Marquee button disables at the limit.
        ):
            expected = bytes.fromhex(original)
            if data[start:start + len(expected)] != expected:
                raise ValueError(f"Unexpected marquee limit code at {start:#x}")
            limit = expected.index(0x32)
            data[start + limit] = NORMAL_MARQUEE_LIMIT
    append_text(data, code)
    data[RESTORE:DEFAULT] = b"\xe9" + struct.pack("<i", STUB - RESTORE - 5) + b"\x90" * 5
    if data[ROW_CALL:ROW_CALL + 5] != b"\xe8" + struct.pack("<i", ROW_COPY - ROW_CALL - 5):
        raise ValueError("Unexpected Esui row-copy call")
    data[ROW_CALL:ROW_CALL + 5] = b"\xe8" + struct.pack("<i", row_stub - ROW_CALL - 5)
    if data[PREVIEW_DIALOG:PREVIEW_DIALOG + 5] != bytes.fromhex("83ec305356"):
        raise ValueError("Unexpected Esui preview dialog entry")
    data[PREVIEW_DIALOG:PREVIEW_DIALOG + 5] = b"\xe9" + struct.pack("<i", paint_stub - PREVIEW_DIALOG - 5)
    path.write_bytes(data)
