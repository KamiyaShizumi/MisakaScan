"""Patch the Windows resources used by the Misaka Scan installer build."""

import ctypes
from ctypes import wintypes
from hashlib import sha256
from io import BytesIO
from pathlib import Path
import re
import runpy
import struct

from PIL import Image


RESOURCES = runpy.run_path(str(Path(__file__).resolve().parents[1] / "build-preview-menu.py"))
ASSET = RESOURCES["PROJECT"] / "assets" / "misaka-scan-splash-2026.png"
HEADER_ASSET = RESOURCES["PROJECT"] / "assets" / "misaka-scan-header-generated.png"
HEADER_ID = 100
HEADER_LABEL_BOX = (60, 12, 201, 37)
SPLASH_IDS = range(110, 116)
SPLASH_TEXT_BOXES = (
    (380, 7, 474, 32),    # Upper-right wordmark.
    (249, 52, 475, 93),   # Application title and shadow.
    (142, 181, 478, 197), # Footer.
)
CORE_HASHES = {
    "Escndv.exe": "504c02ade7d6e0a89a457eb41f64fc443752ae32a7e840c41baab2a67f8b50fd",
    "Esui.dll": "d7d00b184a2ad895278a8a57b4c21a2d01296a1a9e3d35155197a7635b7cecfa",
    "EsciRes.dll": "55fe12d20463280ac9579452c6e5dfcfbc4174037f9800031c4a79d23bcc8719",
}


def ordinal(value):
    return ctypes.cast(ctypes.c_void_p(value), wintypes.LPCWSTR)


def branded_text(value):
    value = re.sub(r"\bSEIKO EPSON(?:\s+(?:CORPORATION|CORP\.))?",
                   "KamiyaShizumi (aka MisakaChey)", value, flags=re.I)
    value = re.sub(r"\b(?:EPSON|MISAKA) Scan(?!ner)", "MISAKA Scan", value, flags=re.I)
    return value


def resources_of_type(api, path, resource_type, language):
    kernel = ctypes.WinDLL("kernel32.dll", use_last_error=True, winmode=0x800)
    callback_type = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HMODULE,
                                       ctypes.c_void_p, ctypes.c_void_p, wintypes.LPARAM)
    enumerate_names = RESOURCES["windows_api"](
        kernel, "EnumResourceNamesW", wintypes.BOOL, wintypes.HMODULE,
        wintypes.LPCWSTR, callback_type, wintypes.LPARAM,
    )
    names = []

    @callback_type
    def record(_module, _type, value, _parameter):
        names.append(value if value <= 0xFFFF else ctypes.wstring_at(value))
        return True

    kind = ordinal(resource_type)
    module = RESOURCES["check"](api["map"](str(path), None, 0x60))
    try:
        if not enumerate_names(module, kind, record, 0):
            if ctypes.get_last_error() == 1813:
                return
            raise ctypes.WinError(ctypes.get_last_error())
    finally:
        RESOURCES["check"](api["unmap"](module))
    for name in names:
        key = ordinal(name) if isinstance(name, int) else name
        try:
            content = RESOURCES["read_resource"](api, path, language, kind, key)
        except OSError as error:
            if error.winerror in (1814, 1815):
                continue
            raise
        yield kind, key, content


def dialog_language(path, name):
    api = RESOURCES["resource_api"]()
    kernel = ctypes.WinDLL("kernel32.dll", use_last_error=True, winmode=0x800)
    callback_type = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HMODULE, ctypes.c_void_p,
                                       ctypes.c_void_p, wintypes.WORD, wintypes.LPARAM)
    enumerate_languages = RESOURCES["windows_api"](
        kernel, "EnumResourceLanguagesW", wintypes.BOOL, wintypes.HMODULE,
        wintypes.LPCWSTR, wintypes.LPCWSTR, callback_type, wintypes.LPARAM,
    )
    languages = []

    @callback_type
    def record(_module, _kind, _name, language, _parameter):
        languages.append(language)
        return True

    module = RESOURCES["check"](api["map"](str(path), None, 0x60))
    try:
        RESOURCES["check"](enumerate_languages(module, ordinal(5), name, record, 0))
    finally:
        RESOURCES["check"](api["unmap"](module))
    if len(languages) != 1:
        raise ValueError(f"Unexpected dialog languages in {path.name}: {languages}")
    return languages[0]


def rewrite_strings(data):
    position = 0
    output = bytearray()
    for _ in range(16):
        length, = struct.unpack_from("<H", data, position)
        start = position + 2
        position = start + 2 * length
        value = branded_text(data[start:position].decode("utf-16le")).encode("utf-16le")
        output.extend(struct.pack("<H", len(value) // 2) + value)
    if position != len(data):
        raise ValueError("Unexpected string resource boundary")
    return bytes(output)


def rewrite_dialog_title(data):
    extended = data[:4] == b"\x01\x00\xff\xff"
    position = 26 if extended else 18
    for _ in range(2):
        _, position = RESOURCES["dialog_field"](data, position)
    title, end = RESOURCES["dialog_field"](data, position)
    if not isinstance(title, str):
        return data
    replacement = branded_text(title)
    if replacement == title:
        return data
    # Keep control offsets aligned relative to the template.
    style, = struct.unpack_from("<I", data, 12 if extended else 0)
    controls = end
    if style & 0x40:
        _, controls = RESOURCES["dialog_field"](data, end + (6 if extended else 2))
    header = data[:position] + (replacement + "\0").encode("utf-16le") + data[end:controls]
    controls = (controls + 3) & ~3
    if controls < len(data):
        header += b"\0" * (-len(header) % 4)
    return header + data[controls:]


def rewrite_version(data):
    def read(offset, limit):
        length, value_length, kind = struct.unpack_from("<HHH", data, offset)
        end = offset + length
        if not length or end > limit:
            raise ValueError("Invalid version resource")
        name, head = RESOURCES["dialog_field"](data, offset + 6)
        payload_start = (head + 3) & ~3
        count = value_length * (2 if kind else 1)
        value = data[payload_start:payload_start + count]
        if name in {"CompanyName", "FileDescription", "ProductName"} and kind == 1:
            value = branded_text(value.decode("utf-16le")).encode("utf-16le")
        result = bytearray(data[offset:payload_start])
        result.extend(value)
        child = (payload_start + count + 3) & ~3
        while child + 6 <= end:
            next_child, content = read(child, end)
            result.extend(b"\0" * (-len(result) % 4))
            result.extend(content)
            child = (next_child + 3) & ~3
        struct.pack_into("<HHH", result, 0, len(result), len(value) // (2 if kind else 1), kind)
        return end, bytes(result)

    return read(0, len(data))[1]


def update_brand_resources(path, language):
    api = RESOURCES["resource_api"]()
    updates = []
    for resource_type, rewrite in ((6, rewrite_strings), (5, rewrite_dialog_title), (16, rewrite_version)):
        for kind, name, old in resources_of_type(api, path, resource_type, language):
            new = rewrite(old)
            if new != old:
                updates.append((kind, name, new))
    if not updates:
        raise ValueError(f"No application brand strings found in {path.name}")
    write_checked(api, path, language, updates)


def write_checked(api, path, language, updates):
    RESOURCES["write_resources"](api, path, language, updates)
    for kind, name, expected in updates:
        try:
            actual = RESOURCES["read_resource"](api, path, language, kind, name)
        except OSError as error:
            if expected is not None or error.winerror not in (1813, 1814, 1815):
                raise
            continue
        if actual != expected:
            raise ValueError(f"Resource verification failed for {path.name}")


def patch_splash(path):
    api = RESOURCES["resource_api"]()
    kind = ordinal(2)
    updates = []
    with Image.open(ASSET) as generated:
        edited = generated.convert("RGB").resize((480, 200), Image.Resampling.LANCZOS)
    stream = BytesIO()
    edited.save(stream, format="BMP")
    pixels = stream.getvalue()[54:]
    for identifier in SPLASH_IDS:
        name = ordinal(identifier)
        original = RESOURCES["read_resource"](api, path, 0, kind, name)
        if struct.unpack_from("<IiiHHI", original) != (40, 480, 200, 1, 24, 0):
            raise ValueError(f"Unexpected original splash bitmap {identifier}")
        bitmap = bytearray(original)
        # The DIB is stored bottom-up in BGR.
        for xmin, ymin, xmax, ymax in SPLASH_TEXT_BOXES:
            for y in range(ymin, ymax):
                base = (199 - y) * 480 * 3
                begin, end = base + xmin * 3, base + xmax * 3
                bitmap[40 + begin:40 + end] = pixels[begin:end]
        if bitmap == original:
            raise ValueError(f"Splash {identifier} did not change")
        updates.append((kind, name, bytes(bitmap)))
    write_checked(api, path, 0, updates)


def patch_main_header(path):
    api = RESOURCES["resource_api"]()
    kind, name = ordinal(2), ordinal(HEADER_ID)
    original = RESOURCES["read_resource"](api, path, 0, kind, name)
    if sha256(original).hexdigest() != "8c26299c4655a6f5b35c4a59d18cbbaa1cc6508fd94d13b097eb9efd48703274":
        raise ValueError("Unexpected main header bitmap")
    with Image.open(HEADER_ASSET) as generated:
        if generated.size != (2161, 728):
            raise ValueError("Unexpected generated header canvas")
        strip = generated.crop((0, 225, 2161, 502)).convert("RGB").resize((380, 48), Image.Resampling.LANCZOS)
    stream = BytesIO()
    strip.save(stream, format="BMP")
    pixels = stream.getvalue()[54:]
    patched = bytearray(original)
    left, top, right, bottom = HEADER_LABEL_BOX
    for y in range(top, bottom):
        line = (47 - y) * 380 * 3
        start, end = line + left * 3, line + right * 3
        patched[40 + start:40 + end] = pixels[start:end]
    write_checked(api, path, 0, [(kind, name, bytes(patched))])


def patch_core(path):
    if sha256(path.read_bytes()).hexdigest() != CORE_HASHES[path.name]:
        raise ValueError(f"Unexpected original digest for {path.name}")
    if path.name == "EsciRes.dll":
        patch_splash(path)
        patch_main_header(path)
    else:
        update_brand_resources(path, 0)


def patch_setup_text(name, data):
    """Update the visible setup and shortcut labels while retaining device registrations."""
    if name == "Setup.ini":
        return data.replace(b'Setup="EPSON Scan"', b'Setup="MISAKA Scan"', 1)
    if not name.casefold().endswith("/es00eb.sif"):
        return data
    if not data.startswith(b"\xff\xfe"):
        raise ValueError(f"Unexpected SIF encoding: {name}")
    section = ""
    output = []
    for line in data.decode("utf-16").splitlines(keepends=True):
        if line.startswith("["):
            section = line.strip()
        if section in {"[ShortCut]", "[UninstInfo]", "[AU_PRG_ESCAN]", "[EventAppRegistration]"}:
            line = line.replace("EPSON Scan", "MISAKA Scan")
        if section == "[Path]" and line.startswith("19=ALLUSERS_PROGRAM,EPSON\\EPSON Scan"):
            line = line.replace("EPSON\\EPSON Scan", "EPSON\\Misaka Scan")
        output.append(line)
    return b"\xff\xfe" + "".join(output).encode("utf-16le")
