"""Build and check Epson Scan preview resources without running Epson code."""

import ctypes
from ctypes import wintypes
from hashlib import sha256
import json
from pathlib import Path
import re
import struct
import sys
from tempfile import TemporaryDirectory


PROJECT = Path(__file__).resolve().parents[1]
EXTRACTED = PROJECT / ".agent-work" / "extracted" / "cab"
OUTPUT = PROJECT / ".agent-work" / "output" / "preview-resources"
MENU_NAME = "UI_PREVIEW_MENU"
CONFIG_NAME = "UI_CONFIG_PREVIEW"
RT_MENU = ctypes.cast(ctypes.c_void_p(4), wintypes.LPCWSTR)
RT_DIALOG = ctypes.cast(ctypes.c_void_p(5), wintypes.LPCWSTR)
ENGLISH = ("Thumbnail", "Normal"), ("Auto Crop", "Full Preview")
CHINESE = ("缩略图", "普通"), ("自动裁切", "全幅预览")
QUALITY_LABELS = {
    0x0409: ("&Quality Preview", "High-&quality preview (slower)"),
    0x0809: ("&Quality Preview", "High-&quality preview (slower)"),
    0x0804: ("品质预览(&Q)", "高质量预览（较慢）(&Q)"),
}
VARIANTS = (
    ("default", "ResLang.cab/esres.dll", 0x0809,
     "29cd7233f4e3aa520eabc80e8be40dcc59e7ef2d65e885426793561afd53d36e", ENGLISH),
    ("0409", "LIB/0409/ResLang.cab/esres.dll", 0x0409,
     "4786bf2d76ea9b9534e9e6feb87f4c7986d6c20d1db135612ee03a0044b0d8de", ENGLISH),
    ("0809", "LIB/0809/ResLang.cab/esres.dll", 0x0809,
     "3e00883cad7345446483a9eaa9697512957c794285decb42eef7709af0362f2e", ENGLISH),
    ("0804", "LIB/0804/ResLang.cab/esres.dll", 0x0804,
     "5fcee0a4d0c3e8e4d4029c411eb588a7efdea04171a76a8557e73269ab3a6404", CHINESE),
)


def windows_api(dll, name, result, *arguments):
    function = getattr(dll, name)
    function.argtypes = arguments
    function.restype = result
    return function


def check(result):
    if not result:
        raise ctypes.WinError(ctypes.get_last_error())
    return result


def resource_api():
    kernel = ctypes.WinDLL("kernel32.dll", use_last_error=True, winmode=0x800)
    user = ctypes.WinDLL("user32.dll", use_last_error=True, winmode=0x800)
    handle = wintypes.HANDLE
    string = wintypes.LPCWSTR
    flag = wintypes.DWORD
    return {
        "map": windows_api(kernel, "LoadLibraryExW", handle, string, handle, flag),
        "unmap": windows_api(kernel, "FreeLibrary", wintypes.BOOL, handle),
        "find": windows_api(kernel, "FindResourceExW", handle, handle, string, string, wintypes.WORD),
        "size": windows_api(kernel, "SizeofResource", flag, handle, handle),
        "load": windows_api(kernel, "LoadResource", handle, handle, handle),
        "lock": windows_api(kernel, "LockResource", ctypes.c_void_p, handle),
        "begin": windows_api(kernel, "BeginUpdateResourceW", handle, string, wintypes.BOOL),
        "update": windows_api(kernel, "UpdateResourceW", wintypes.BOOL, handle, string,
                              string, wintypes.WORD, ctypes.c_void_p, flag),
        "end": windows_api(kernel, "EndUpdateResourceW", wintypes.BOOL, handle, wintypes.BOOL),
        "menu": windows_api(user, "LoadMenuIndirectW", handle, ctypes.c_void_p),
        "count": windows_api(user, "GetMenuItemCount", ctypes.c_int, handle),
        "submenu": windows_api(user, "GetSubMenu", handle, handle, ctypes.c_int),
        "id": windows_api(user, "GetMenuItemID", wintypes.UINT, handle, ctypes.c_int),
        "text": windows_api(user, "GetMenuStringW", ctypes.c_int, handle, wintypes.UINT,
                            wintypes.LPWSTR, ctypes.c_int, wintypes.UINT),
        "destroy": windows_api(user, "DestroyMenu", wintypes.BOOL, handle),
    }


def read_resource(api, path, language, kind, name):
    # Resource mapping leaves the target's imports and entry point uninitialized.
    module = check(api["map"](str(path), None, 0x40 | 0x20))
    try:
        resource = check(api["find"](module, kind, name, language))
        size = check(api["size"](module, resource))
        return ctypes.string_at(check(api["lock"](check(api["load"](module, resource)))), size)
    finally:
        check(api["unmap"](module))


def menu_items(api, data):
    buffer = ctypes.create_string_buffer(data)
    menu = check(api["menu"](buffer))
    try:
        if api["count"](menu) != 1:
            raise ValueError("Unexpected preview-menu root")
        popup = check(api["submenu"](menu, 0))
        if api["count"](popup) != 2:
            raise ValueError("Unexpected number of preview-menu items")
        items = []
        for position in range(2):
            label = ctypes.create_unicode_buffer(128)
            check(api["text"](popup, position, label, len(label), 0x400))
            items.append((api["id"](popup, position), label.value))
        return tuple(items)
    finally:
        check(api["destroy"](menu))


def write_resources(api, path, language, resources):
    handle = check(api["begin"](str(path), False))
    try:
        for kind, name, data in resources:
            buffer = ctypes.create_string_buffer(data) if data is not None else None
            check(api["update"](handle, kind, name, language, buffer, len(data or b"")))
    except BaseException:
        api["end"](handle, True)
        raise
    check(api["end"](handle, False))


def dialog_field(data, start):
    marker, = struct.unpack_from("<H", data, start)
    if marker == 0xFFFF:
        ordinal, = struct.unpack_from("<H", data, start + 2)
        return ordinal, start + 4
    end = start
    while struct.unpack_from("<H", data, end)[0]:
        end += 2
    return data[start:end].decode("utf-16le"), end + 2


def dialog_items(data, expected_count=14):
    style, _, count, *_ = struct.unpack_from("<IIHhhhh", data)
    if not style & 0x40 or count != expected_count:
        raise ValueError("Unexpected preview dialog header")
    position = 18
    for _ in range(3):
        _, position = dialog_field(data, position)
    _, position = dialog_field(data, position + 2)  # Font after the point size.
    items = []
    for _ in range(count):
        start = (position + 3) & ~3
        control = struct.unpack_from("<IIhhhhH", data, start)
        kind, label_start = dialog_field(data, start + 18)
        label, label_end = dialog_field(data, label_start)
        extra, = struct.unpack_from("<H", data, label_end)
        if extra:
            raise ValueError("Unexpected Epson dialog creation data")
        position = label_end + 2
        items.append((control, kind, label, start, label_start, label_end, position))
    if position != len(data):
        raise ValueError("Unexpected bytes after the preview dialog")
    return items


def patch_quality_label(data, old, new):
    items = dialog_items(data)
    matches = [i for i, item in enumerate(items) if item[0][-1] == 0x58B]
    if len(matches) != 1 or matches[0] == len(items) - 1:
        raise ValueError("Quality preview checkbox is absent from its expected position")
    index = matches[0]
    control, kind, label, _, start, end, tail = items[index]
    if kind != 0x80 or control[0] & 0xF != 3 or label != old:
        raise ValueError("Unexpected quality preview checkbox")
    before = data[:start] + (new + "\0").encode("utf-16le") + data[end:tail]
    padding = b"\0" * (-len(before) % 4)
    modified = before + padding + data[items[index + 1][3]:]
    expected = [item[:3] for item in items]
    expected[index] = (control, kind, new)
    if [item[:3] for item in dialog_items(modified)] != expected:
        raise ValueError("Dialog reconstruction modified another control")
    return modified


def add_scan_tools_buttons(data, language):
    labels = {
        0x0804: ("打开预览(&P)",),
        0x0404: ("開啟預覽(&P)",),
    }.get(language, (
        "Open &Preview",
    ))
    original = dialog_items(data)
    if any(item[0][-1] in (0x1C20, 0x1C00, 0x1C10) for item in original):
        raise ValueError("Preview settings use a Scan Tools control ID")
    result = bytearray(data)
    if struct.unpack_from("<hh", result, 14) != (275, 158):
        raise ValueError("Unexpected preview settings page size")
    struct.pack_into("<H", result, 8, len(original) + len(labels))
    struct.pack_into("<h", result, 16, 180)
    for index, (identifier, label) in enumerate(zip((0x1C20, 0x1C00, 0x1C10), labels)):
        result.extend(b"\0" * (-len(result) % 4))
        result.extend(struct.pack("<IIhhhhHHH", 0x50010000, 0, 4, 160 + 19 * index,
                                  176, 16, identifier, 0xFFFF, 0x0080))
        result.extend((label + "\0\0").encode("utf-16le"))
    controls = dialog_items(result, 14 + len(labels))
    if [item[:3] for item in controls[:14]] != [item[:3] for item in original]:
        raise ValueError("Existing configuration controls changed")
    return bytes(result)


def hide_professional_legacy_controls(data, name):
    # Keep the original HWNDs available to Epson layout and initialization code.
    settings = name == "UI_ADVANCE_SETTINGS"
    expected = {1260, 1591, 1112, 1030, 1007} if settings else {1624, 1121}
    extended = data.startswith(b"\x01\x00\xff\xff")
    count, = struct.unpack_from("<H", data, 16 if extended else 8)
    if count != (5 if settings else 11):
        raise ValueError(f"Unexpected professional dialog {name}")
    output = bytearray(data)
    changed = set()
    style_offset = 12 if extended else 0
    style, = struct.unpack_from("<I", data, style_offset)
    position = 26 if extended else 18
    for _ in range(3):
        _, position = dialog_field(data, position)
    if style & 0x40:
        _, position = dialog_field(data, position + (6 if extended else 2))
    for _ in range(count):
        start = (position + 3) & ~3
        control = struct.unpack_from("<IIIhhhhI" if extended else "<IIhhhhH", data, start)
        identifier = control[-1]
        if identifier in expected:
            style_index = 2 if extended else 0
            struct.pack_into("<I", output, start + style_index * 4,
                             (control[style_index] & ~0x10010000) | 0x08000000)
            struct.pack_into("<hhhh", output, start + (12 if extended else 8), -1000, -1000, 0, 0)
            changed.add(identifier)
        _, position = dialog_field(data, start + (24 if extended else 18))
        _, position = dialog_field(data, position)
        extra, = struct.unpack_from("<H", data, position)
        position += 2 + extra
    if changed != expected:
        raise ValueError(f"Missing controls in {name}")
    if settings:
        struct.pack_into("<h", output, 24 if extended else 16, 0)
        struct.pack_into("<I", output, style_offset, style & ~0x10000000)
    else:
        # Add a passive bitmap with the original Digital ICE artwork.
        struct.pack_into("<H", output, 16 if extended else 8, count + 1)
        output.extend(b"\0" * (-len(output) % 4))
        if extended:
            output.extend(struct.pack("<IIIhhhhI", 0, 0, 0x5000000e, 225, 3, 30, 26, 30190))
        else:
            output.extend(struct.pack("<IIhhhhH", 0x5000000e, 0, 225, 3, 30, 26, 30190))
        output.extend(struct.pack("<HHHHH", 0xffff, 0x82, 0xffff, 30190, 0))
    return bytes(output)


def professional_adjustments(data):
    # Preserve control IDs and dialog navigation between the other groups.
    filters = {0x497, 0x482, 0x49a, 0x4a4, 0x49b, 0x49c}
    details = {0x41a, 0x463, 0x3f1, 0x44e, 0x437, 0x46a, 0x42e, 0x466, 0x432, 0x468}
    extended = data.startswith(b"\x01\x00\xff\xff")
    count, = struct.unpack_from("<H", data, 16 if extended else 8)
    style, = struct.unpack_from("<I", data, 12 if extended else 0)
    position = 26 if extended else 18
    for _ in range(3):
        _, position = dialog_field(data, position)
    if style & 0x40:
        _, position = dialog_field(data, position + (6 if extended else 2))
    output = bytearray(data[:position])
    seen = set()
    for _ in range(count):
        start = (position + 3) & ~3
        header = 24 if extended else 18
        values = struct.unpack_from("<IIIhhhhI" if extended else "<IIhhhhH", data, start)
        identifier = values[-1]
        _, middle = dialog_field(data, start + header)
        title, end_text = dialog_field(data, middle)
        extra, = struct.unpack_from("<H", data, end_text)
        position = end_text + 2 + extra
        item = bytearray(data[start:position])
        style_offset = 8 if extended else 0
        if identifier in filters | details:
            item_style, = struct.unpack_from("<I", item, style_offset)
            struct.pack_into("<I", item, style_offset, item_style & ~0x10000)
            if identifier in filters and isinstance(title, str):
                title = re.sub(r"\s*[（(]&[A-Za-z][)）]", "", title).replace("&", "")
                item = item[:middle-start] + (title+"\0").encode("utf-16le") + item[end_text-start:]
            seen.add(identifier)
        output.extend(b"\0" * (-len(output) % 4))
        output.extend(item)
    if seen != filters | details:
        raise ValueError("Unexpected professional adjustment controls")
    return bytes(output)


def rename_bilevel(data, language):
    replacements = {0x0804: "1-位黑白", 0x0404: "1-位黑白"}
    replacement = replacements.get(language, "1-bit Black & White").encode("utf-16le")
    offset = 0
    for identifier in range(3152, 3168):
        length, = struct.unpack_from("<H", data, offset)
        end = offset + 2 + length * 2
        if identifier == 3157:
            if not length:
                raise ValueError("Missing bilevel image type label")
            return data[:offset] + struct.pack("<H", len(replacement) // 2) + replacement + data[end:]
        offset = end
    raise AssertionError("Bilevel image type outside the string block")


def rename_preview_tooltips(data, language, block):
    labels = {
        0x0804: {4504: ("自动曝光", "自动调整当前图像的曝光"), 4512: ("自动定位图像", "自动查找扫描边框")},
        0x0409: {4504: ("Auto Exposure", "Auto Exposure for Current Image")},
        0x0809: {4504: ("Auto Exposure", "Auto Exposure for Current Image")},
    }[language]
    result = bytearray()
    position = 0
    for identifier in range((block - 1) * 16, block * 16):
        length, = struct.unpack_from("<H", data, position)
        end = position + 2 + length * 2
        if identifier in labels:
            old, new = labels[identifier]
            if data[position + 2:end].decode("utf-16le") != old:
                raise ValueError(f"Unexpected tooltip {identifier}")
            encoded = new.encode("utf-16le")
            result.extend(struct.pack("<H", len(encoded) // 2) + encoded)
        else:
            result.extend(data[position:end])
        position = end
    if position != len(data):
        raise ValueError("Unexpected tooltip resource length")
    return bytes(result)


def project_path(path):
    resolved = path.resolve()
    if not resolved.is_relative_to(PROJECT) or resolved != path:
        raise ValueError(f"Unexpected project path: {path}")
    return resolved


def build():
    api = resource_api()
    output = project_path(OUTPUT)
    if output.exists():
        raise FileExistsError(f"Output already exists: {output}")
    output.parent.mkdir(parents=True, exist_ok=True)
    report = []
    command_ids = (2000, 2001)

    with TemporaryDirectory(prefix="preview-menu-", dir=output.parent) as workspace:
        stage = Path(workspace) / output.name
        stage.mkdir()
        for variant, relative_path, language, expected_hash, labels in VARIANTS:
            source = project_path(EXTRACTED / relative_path)
            original = source.read_bytes()
            if sha256(original).hexdigest() != expected_hash:
                raise ValueError(f"Unexpected source SHA-256: {source}")
            old_labels, new_labels = labels
            original_menu = read_resource(api, source, language, RT_MENU, MENU_NAME)
            # Standard template header and an unnamed last popup.
            new_menu = struct.pack("<HHHH", 0, 0, 0x90, 0)
            expected_menu = new_menu
            for flags, command, old, new in zip((0x08, 0x80 | 0x08), command_ids, old_labels, new_labels):
                item_header = struct.pack("<HH", flags, command)
                expected_menu += item_header + (old + "\0").encode("utf-16le")
                new_menu += item_header + (new + "\0").encode("utf-16le")
            if original_menu != expected_menu or menu_items(api, original_menu) != tuple(zip(command_ids, old_labels)):
                raise ValueError(f"Unexpected original menu structure: {source}")
            quality_old, quality_new = QUALITY_LABELS[language]
            original_dialog = read_resource(api, source, language, RT_DIALOG, CONFIG_NAME)
            new_dialog = patch_quality_label(original_dialog, quality_old, quality_new)

            copy = stage / variant / "esres.dll"
            copy.parent.mkdir()
            copy.write_bytes(original)
            write_resources(api, copy, language, [
                (RT_MENU, MENU_NAME, new_menu),
                (RT_DIALOG, CONFIG_NAME, new_dialog),
            ])
            patched = read_resource(api, copy, language, RT_MENU, MENU_NAME)
            if patched != new_menu or menu_items(api, patched) != tuple(zip(command_ids, new_labels)):
                raise ValueError(f"Patched menu did not pass validation: {copy}")
            if read_resource(api, copy, language, RT_DIALOG, CONFIG_NAME) != new_dialog:
                raise ValueError(f"Patched preview dialog did not pass validation: {copy}")
            if sha256(source.read_bytes()).hexdigest() != expected_hash:
                raise ValueError(f"Source changed during build: {source}")

            report.append({
                "source": source.relative_to(PROJECT).as_posix(),
                "source_sha256": expected_hash,
                "output": (output / variant / copy.name).relative_to(PROJECT).as_posix(),
                "output_sha256": sha256(copy.read_bytes()).hexdigest(),
                "resource": MENU_NAME,
                "language": f"{language:04x}",
                "command_ids": command_ids,
                "before": old_labels,
                "after": new_labels,
                "preview_dialog": {
                    "resource": CONFIG_NAME,
                    "control_id": 0x58B,
                    "before": quality_old,
                    "after": quality_new,
                },
            })

        (stage / "manifest.json").write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8",
        )
        stage.rename(output)
    print(f"Built and checked {len(report)} preview resource DLLs at {output}")


if __name__ == "__main__":
    if sys.platform != "win32":
        raise SystemExit("This script uses the Windows resource APIs.")
    build()
