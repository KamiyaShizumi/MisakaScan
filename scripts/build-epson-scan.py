"""Repack the Epson Scan setup tree with the verified preview resource DLLs."""

import argparse
from hashlib import sha256
import json
import os
from pathlib import Path, PurePosixPath
import re
import runpy
import struct
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile


PROJECT = Path(__file__).resolve().parents[1]
PACKAGE = PROJECT / "V550_EScan_3924_AM.exe"
PACKAGE_SHA256 = "63c54d7cc16ea62b159b35c807332c99d93914ce4d6ee6ea394812ffd42cb28d"
OUTPUT_ROOT = PROJECT / ".agent-work" / "output"
OUTPUT = OUTPUT_ROOT / "Misaka-Scan-3.9.2.4-preview-test"
MENU = OUTPUT_ROOT / "preview-resources"
BRAND = runpy.run_path(str(Path(__file__).with_name("misaka-branding.py")))
TIFF = runpy.run_path(str(Path(__file__).with_name("tiff-compression.py")))
WINDOW = runpy.run_path(str(Path(__file__).with_name("preview-window.py")))
REFLECTIVE = runpy.run_path(str(Path(__file__).with_name("reflective-only.py")))
COMPACT = runpy.run_path(str(Path(__file__).with_name("compact-ui.py")))
FLOWERS = runpy.run_path(str(Path(__file__).with_name("flower-art.py")))
SCAN_TOOLS = Path(__file__).with_name("bundle-scan-tools.py")
PNG_PLUGIN = Path(__file__).with_name("build-png-plugin.py")
VARIANTS = {
    "ResLang.cab": "default",
    "LIB/0409/ResLang.cab": "0409",
    "LIB/0804/ResLang.cab": "0804",
    "LIB/0809/ResLang.cab": "0809",
}


def digest(data):
    return sha256(data).hexdigest()


def system_tool(name, *args, cwd):
    executable = Path(os.environ["WINDIR"]) / "System32" / name
    result = subprocess.run([str(executable), *args], cwd=cwd, capture_output=True, timeout=120)
    if result.returncode:
        details = (result.stdout + result.stderr).decode(errors="replace").strip()
        raise RuntimeError(f"{name} returned {result.returncode}: {details}")


def cabinet_index(data, expected_count):
    # The input resource CABs have a single LZX-21 folder and plain ASCII names.
    length, offset = struct.unpack_from("<I4xI", data, 8)
    folders, count, flags = struct.unpack_from("<HHH", data, 26)
    codec = struct.unpack_from("<H", data, 42)[0]
    if data[:4] != b"MSCF" or (length, folders, count, flags, codec) != (len(data), 1, expected_count, 0, 0x1503):
        raise ValueError("Unexpected Epson cabinet header")
    entries = {}
    for _ in range(count):
        end = data.index(0, offset + 16)
        name = data[offset + 16:end].decode("ascii")
        if not name or not name.replace(".", "").isalnum() or name in entries:
            raise ValueError(f"Unexpected cabinet member: {name}")
        entries[name] = offset
        offset = end + 1
    if len({name.casefold() for name in entries}) != count:
        raise ValueError("Unexpected Epson cabinet members")
    return entries


def patch_cabinet(original, scratch, expected_count, edit_members, additions=None, removals=()):
    original_index = cabinet_index(original, expected_count)
    names = list(original_index)
    (scratch / "source").mkdir()
    (scratch / "verified").mkdir()
    (scratch / "original.cab").write_bytes(original)
    system_tool("expand.exe", "-F:*", "original.cab", "source", cwd=scratch)
    source = scratch / "source"
    if sorted(file.name for file in source.iterdir()) != sorted(names):
        raise ValueError("Original cabinet filenames differ from its index")
    original_hashes = {name: digest((source / name).read_bytes()) for name in names}

    members = edit_members(source, original_hashes)
    for name, data in (additions or {}).items():
        if name.casefold() in {item.casefold() for item in names}:
            raise ValueError(f"Cabinet member already exists: {name}")
        (source / name).write_bytes(data)
        members[name] = {"source_sha256": None, "output_sha256": digest(data)}
        names.append(name)
    expected_hashes = {**original_hashes, **{name: row["output_sha256"] for name, row in members.items()}}
    removed = {}
    for name in removals:
        names.remove(name)
        removed[name] = expected_hashes.pop(name)
    directives = [
        ".OPTION EXPLICIT",
        ".Set Cabinet=on",
        ".Set Compress=on",
        ".Set CompressionType=LZX",
        ".Set CompressionMemory=21",
        ".Set MaxDiskSize=0",
        ".Set DiskDirectoryTemplate=.",
        ".Set CabinetNameTemplate=updated.cab",
        ".Set InfFileName=build.inf",
        ".Set RptFileName=build.rpt",
    ]
    directives.extend(f'"source\\{name}" "{name}"' for name in names)
    (scratch / "build.ddf").write_text("\n".join(directives) + "\n", encoding="ascii")
    system_tool("makecab.exe", "/v0", "/f", "build.ddf", cwd=scratch)
    destination = scratch / "updated.cab"
    updated = bytearray(destination.read_bytes())
    updated_index = cabinet_index(updated, len(names))
    if list(updated_index) != names:
        raise ValueError("Cabinet member order changed")
    # MakeCab uses local timestamps and a new set ID. Preserve the original CAB metadata.
    updated[32:36] = original[32:36]
    for name, offset in updated_index.items():
        if name in original_index:
            original_offset = original_index[name]
            updated[offset + 10:offset + 16] = original[original_offset + 10:original_offset + 16]
    destination.write_bytes(updated)
    system_tool("expand.exe", "-F:*", "updated.cab", "verified", cwd=scratch)
    hashes = {file.name: digest(file.read_bytes()) for file in (scratch / "verified").iterdir()}
    if hashes != expected_hashes:
        raise ValueError("Cabinet round trip changed unexpected files")
    return bytes(updated), members, removed


def edit_language(source, original_hashes, patch=None, include_scan_tools=False, basic=False,
                  reflective_only=False):
    target = source / next(name for name in original_hashes if name.casefold() == "esres.dll")
    tiff = source / "Eptifres.dll"
    selector = source / "Escndvrs.dll"
    BRAND["update_brand_resources"](selector, BRAND["dialog_language"](selector, "UI_SELECT_DS"))
    changed = [tiff, selector]
    if patch is not None:
        patched = (MENU / patch["variant"] / target.name).read_bytes()
        if original_hashes[target.name] != patch["source_sha256"] or digest(patched) != patch["output_sha256"]:
            raise ValueError("Preview DLL hashes differ from the patch manifest")
        target.write_bytes(patched)
    ui_language = BRAND["dialog_language"](target, "UI_ADVANCE_MAIN")
    BRAND["update_brand_resources"](target, ui_language)
    changed.append(target)
    if include_scan_tools or basic:
        resources = BRAND["RESOURCES"]
        api = resources["resource_api"]()
        language = ui_language
        updates = [
            (BRAND["ordinal"](2), BRAND["ordinal"](30190),
             (PROJECT / "assets" / "digital-ice-original-badge.bmp").read_bytes()[14:]),
        ]
        if include_scan_tools:
            page = resources["CONFIG_NAME"]
            kind = resources["RT_DIALOG"]
            dialog = resources["read_resource"](api, target, language, kind, page)
            updates.append((kind, page, resources["add_scan_tools_buttons"](dialog, language)))
        for name in ("UI_ADVANCE_MAIN", "UI_ADVANCE_SETTINGS"):
            kind = resources["RT_DIALOG"]
            original = resources["read_resource"](api, target, language, kind, name)
            updates.append((kind, name, resources["hide_professional_legacy_controls"](original, name)))
        name = "UI_ADVANCE_ADJ_COLOR"
        kind = resources["RT_DIALOG"]
        original = resources["read_resource"](api, target, language, kind, name)
        updates.append((kind, name, resources["professional_adjustments"](original)))
        strings = BRAND["ordinal"](6), BRAND["ordinal"](198)
        original = resources["read_resource"](api, target, language, *strings)
        updates.append((*strings, resources["rename_bilevel"](original, language)))
        if reflective_only:
            name = "UI_ADVANCE_ORIGINAL"
            original = resources["read_resource"](api, target, language, kind, name)
            updates.append((kind, name, REFLECTIVE["patch_dialog"](original, resources["dialog_field"])))
            film_tab = "UI_CONFIG_FILMSIZE"
            resources["read_resource"](api, target, language, kind, film_tab)
            updates.append((kind, film_tab, None))
        if include_scan_tools and patch is not None:
            kind = BRAND["ordinal"](6)
            for block in ((282, 283) if language == 0x0804 else (282,)):
                name = BRAND["ordinal"](block)
                original = resources["read_resource"](api, target, language, kind, name)
                updates.append((kind, name, resources["rename_preview_tooltips"](original, language, block)))
        BRAND["write_checked"](api, target, language, updates)
        if target not in changed:
            changed.append(target)
    TIFF["patch_options"](tiff, BRAND)
    return {file.name: {"source_sha256": original_hashes[file.name],
                        "output_sha256": digest(file.read_bytes())} for file in changed}


def edit_settings(source, original_hashes):
    target = source / "escfgres.dll"
    BRAND["update_brand_resources"](target, BRAND["dialog_language"](target, "SETTINGUTL_MAIN"))
    return {target.name: {"source_sha256": original_hashes[target.name],
                          "output_sha256": digest(target.read_bytes())}}


def edit_core(source, original_hashes, include_scan_tools=False, basic=False, reflective_only=False,
              compact=False, startup_fixes=False, compact_resources=False):
    members = {}
    for name in BRAND["CORE_HASHES"]:
        target = source / name
        BRAND["patch_core"](target)
        if name == "EsciRes.dll" and compact:
            FLOWERS["patch_resources"](target, BRAND, restore_ice=startup_fixes)
            if compact_resources:
                runpy.run_path(str(Path(__file__).with_name("compact-resources.py")))["compact"](target)
        if name == "Esui.dll":
            if basic:
                source_patch = REFLECTIVE["patch_code"] if reflective_only else None
                compact_patches = ()
                if compact:
                    compact_patches = (lambda data, start, entry: COMPACT["patch_code"](
                        data, start, entry, FLOWERS, startup_fixes=startup_fixes),)
                WINDOW["patch_basic_window"](target, source_patch, compact_patches)
            else:
                WINDOW["patch_window"](target, include_scan_tools=include_scan_tools)
        members[name] = {"source_sha256": original_hashes[name],
                         "output_sha256": digest(target.read_bytes())}
    tiff = source / "Eptif.dll"
    TIFF["patch_encoder"](tiff)
    members[tiff.name] = {"source_sha256": original_hashes[tiff.name],
                          "output_sha256": digest(tiff.read_bytes())}
    return members


def add_png_install_files(data, names):
    section = "[ALL_FFMT_ESCORE]\r\n".encode("utf-16le")
    if data.count(section) != 1:
        raise ValueError("The Epson file-format install section was not found.")
    entries = "".join(name.lower() + "\r\n" for name in names).encode("utf-16le")
    return data.replace(section, section + entries, 1)


def build(output_name=OUTPUT.name, include_scan_tools=False, basic=False, native_png=False,
          reflective_only=False, compact=False, startup_fixes=False, compact_resources=False):
    if basic and include_scan_tools:
        raise ValueError("The basic build excludes the experimental scan tools.")
    if native_png and not basic:
        raise ValueError("Use --basic for the native PNG build.")
    if reflective_only and not basic:
        raise ValueError("Use --basic for the reflective-only build.")
    if compact and not (basic and native_png and reflective_only):
        raise ValueError("Use --basic --native-png --reflective-only for the compact build.")
    if startup_fixes and not compact:
        raise ValueError("Use --compact for the V550 startup fixes.")
    if compact_resources and not startup_fixes:
        raise ValueError("Use --startup-fixes for resource deduplication.")
    if not re.fullmatch(r"Misaka-Scan-[A-Za-z0-9.-]+", output_name) or output_name.endswith("."):
        raise ValueError("Choose a Misaka-Scan build folder name")
    output = OUTPUT_ROOT / output_name
    if OUTPUT_ROOT.resolve() != OUTPUT_ROOT or PACKAGE.resolve() != PACKAGE:
        raise ValueError("The source and output must be direct project paths")
    if output.exists() or output.is_symlink():
        raise FileExistsError(f"Output already exists: {output}")
    if digest(PACKAGE.read_bytes()) != PACKAGE_SHA256:
        raise ValueError("Epson installer SHA-256 does not match the supported build")
    patches = {}
    if not basic:
        for row in json.loads((MENU / "manifest.json").read_text(encoding="utf-8")):
            variant = PurePosixPath(row["output"]).parent.name
            if variant in patches or variant not in VARIANTS.values():
                raise ValueError("Unexpected preview-menu manifest variant")
            patches[variant] = {**row, "variant": variant}
        if set(patches) != set(VARIANTS.values()):
            raise ValueError("Missing preview-menu patches")

    with TemporaryDirectory(prefix="epson-scan-", dir=OUTPUT_ROOT) as temporary:
        work = Path(temporary)
        additions = runpy.run_path(str(PNG_PLUGIN))["build"](work / "png-plugin") if native_png else {}
        stage = work / "stage"
        setup = stage / "setup"
        setup.mkdir(parents=True)
        manifest = {"original_sha256": PACKAGE_SHA256, "files": {}, "repacked": {}, "modified_setup": {}}
        if basic:
            manifest["profile"] = "basic"
        if reflective_only:
            manifest["reflective_only"] = True
        if compact:
            manifest["save_encoders"] = list(COMPACT["ENCODERS"])
            manifest["flower_art"] = list(FLOWERS["THEMES"])
            manifest["retired"] = {}
        if startup_fixes:
            manifest["startup"] = {"splash_ms": COMPACT["STARTUP_SPLASH_MS"],
                                   "digital_ice_restored": list(FLOWERS["ICE_BADGES"])}
        names_seen = set()
        with ZipFile(PACKAGE) as archive:
            for member in archive.infolist():
                if member.is_dir():
                    continue
                relative = PurePosixPath(member.filename)
                if relative.is_absolute() or any(
                    item in ("", "..") or not item.replace(".", "").replace("_", "").isalnum()
                    for item in relative.parts
                ) or member.filename.casefold() in names_seen:
                    raise ValueError(f"Unexpected installer entry: {member.filename}")
                names_seen.add(member.filename.casefold())
                data = archive.read(member)
                if relative.name == "ResLang.cab":
                    patch = patches.get(VARIANTS.get(member.filename))
                    scratch = work / ("root-language" if len(relative.parts) == 1 else relative.parent.name)
                    scratch.mkdir()
                    data, updates, removed = patch_cabinet(
                        data, scratch, 12, lambda source, hashes: edit_language(
                            source, hashes, patch, include_scan_tools, basic, reflective_only),
                        removals=COMPACT["RETIRED_LANGUAGE"] if compact else ())
                    manifest["repacked"][member.filename] = updates
                    if removed:
                        manifest["retired"][member.filename] = removed
                elif relative.name == "ResNet.cab":
                    scratch = work / ("settings-" + relative.parent.name)
                    scratch.mkdir()
                    data, updates, _ = patch_cabinet(data, scratch, 2, edit_settings)
                    manifest["repacked"][member.filename] = updates
                elif member.filename == "EsCore.cab":
                    scratch = work / "core"
                    scratch.mkdir()
                    data, updates, removed = patch_cabinet(
                        data, scratch, 37, lambda source, hashes: edit_core(
                            source, hashes, include_scan_tools, basic, reflective_only, compact,
                                startup_fixes, compact_resources),
                        additions, COMPACT["RETIRED_CORE"] if compact else ())
                    manifest["repacked"][member.filename] = updates
                    if removed:
                        manifest["retired"][member.filename] = removed
                else:
                    modified = BRAND["patch_setup_text"](member.filename, data)
                    if relative.name.casefold() == "es00eb.sif":
                        if additions:
                            modified = add_png_install_files(modified, additions)
                        if reflective_only:
                            modified = REFLECTIVE["remove_film_install_entries"](modified)
                        if compact:
                            modified = COMPACT["filter_install_lists"](modified)
                    if reflective_only and member.filename == "PerV550.cab":
                        scratch = work / "device"
                        scratch.mkdir()
                        modified, _, _ = patch_cabinet(data, scratch, 6, lambda source, hashes: {},
                                                        removals=(REFLECTIVE["FILM_PROFILE"],))
                    if modified != data:
                        manifest["modified_setup"][member.filename] = {
                            "source_sha256": digest(data), "output_sha256": digest(modified),
                        }
                        data = modified
                destination = setup.joinpath(*relative.parts)
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes(data)
                if destination.read_bytes() != data:
                    raise ValueError(f"Written installer entry differs: {member.filename}")
                manifest["files"][member.filename] = digest(data)
        expected = {name for name in manifest["files"] if PurePosixPath(name).name in ("ResLang.cab", "ResNet.cab")}
        if len(names_seen) != 158 or len(expected) != 60 or set(manifest["repacked"]) != expected | {"EsCore.cab"}:
            raise ValueError("Unexpected installer file set")
        if include_scan_tools:
            companion = stage / "MisakaScanTools"
            runpy.run_path(str(SCAN_TOOLS))["build"](companion)
            manifest["scan_tools"] = {file.relative_to(companion).as_posix(): digest(file.read_bytes())
                                      for file in companion.rglob("*") if file.is_file()}
        (stage / "manifest.json").write_text(
            json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8",
        )
        stage.rename(output)
    print(f"Built {len(names_seen)} setup files with {len(manifest['repacked'])} repacked cabinets at {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-name", default=OUTPUT.name)
    edition = parser.add_mutually_exclusive_group()
    edition.add_argument("--scan-tools", action="store_true")
    edition.add_argument("--basic", action="store_true", help="Build only the approved basic changes.")
    parser.add_argument("--native-png", action="store_true")
    parser.add_argument("--reflective-only", action="store_true")
    parser.add_argument("--compact", action="store_true", help="Keep five encoders and include the approved flower art.")
    parser.add_argument("--startup-fixes", action="store_true", help="Restore the Digital ICE badge and shorten the startup wait.")
    parser.add_argument("--compact-resources", action="store_true", help="Share byte-identical V550 resource payloads.")
    args = parser.parse_args()
    build(args.output_name, include_scan_tools=args.scan_tools, basic=args.basic, native_png=args.native_png,
          reflective_only=args.reflective_only, compact=args.compact, startup_fixes=args.startup_fixes,
          compact_resources=args.compact_resources)
