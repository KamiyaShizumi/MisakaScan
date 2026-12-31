"""Build a branded standalone installer that shares cabinets between install and upgrade."""

import argparse
from hashlib import sha256
from io import BytesIO
import json
import os
from pathlib import Path
import re
import shutil
import runpy
import struct
import subprocess
from tempfile import TemporaryDirectory
from uuid import uuid4
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

from PIL import Image, ImageOps


PROJECT = Path(__file__).resolve().parents[1]
RELEASES = PROJECT / "releases"
BUILDS = PROJECT / ".agent-work" / "output"
ICON = PROJECT / "assets" / "misaka-scan-setup-icon.png"
MAINTAINER = "KamiyaShizumi (aka MisakaChey)"
VERIFY = runpy.run_path(str(Path(__file__).with_name("publish-release.py")))["checked_manifest"]
VERSION = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[0-9A-Za-z.-]+)?"
RELEASE_DIR_NAME = r"[A-Za-z0-9][A-Za-z0-9.-]*"
CORE_PATHS = {"escndv.exe": "", "esui.dll": "es00eb/", "escires.dll": "es00eb/"}
RESOURCE_PATHS = {"esres.dll": "es00eb/local", "eptifres.dll": "es00eb/ffmt/local",
                  "escndvrs.dll": "local", "escfgres.dll": "local"}
ICON_SIZES = (16, 20, 24, 32, 40, 48, 64, 96, 128, 256)


def numeric_assembly_version(version):
    match = re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z.-]+))?", version)
    if not match:
        raise ValueError(f"Invalid version string: {version}")
    major, minor, patch, pre = match.groups()
    build = "0"
    if pre:
        tail = pre.split(".")[-1]
        if tail.isdigit() and int(tail) <= 65535:
            build = str(int(tail))
    return f"{major}.{minor}.{patch}.{build}"


def write_sha256sums(folder):
    entries = []
    for item in sorted(folder.iterdir(), key=lambda p: p.name):
        if item.is_file() and item.name != "SHA256SUMS.txt":
            entries.append(f"{sha256(item.read_bytes()).hexdigest()}  {item.name}")
    out = folder / "SHA256SUMS.txt"
    out.write_text("\n".join(entries) + "\n", encoding="utf-8", newline="\n")
    return out


def current_source_commit():
    repo = str(PROJECT).replace("\\", "/")
    try:
        return subprocess.run(
            ["git", "-c", f"safe.directory={repo}", "-C", repo, "rev-parse", "--short", "HEAD"],
            check=True, capture_output=True, text=True,
        ).stdout.strip()
    except Exception:
        return "unknown"


def known_bases(manifest):
    histories = (RELEASES / "0.2.0/manifest.json", *(BUILDS / folder / "manifest.json" for folder in (
        "Misaka-Scan-3.9.2.4-audit-r2", "Misaka-Scan-3.9.2.4-professional-r2",
        "Misaka-Scan-3.9.2.4-unified-preview-final", "Misaka-Scan-3.9.2.4-audit-handoff",
        "Misaka-Scan-3.9.2.4-native-marquees",
    )))
    rows = [manifest]
    for file in histories:
        try:
            if file.is_file():
                rows.append(json.loads(file.read_text(encoding="utf-8")))
        except OSError:
            continue
    hashes = {row["repacked"]["EsCore.cab"]["Esui.dll"][key]
              for row in rows for key in ("source_sha256", "output_sha256")}
    # Ensure strict superset of 0.8.6's embedded upgrade-bases.txt even if historical scratch dirs are inaccessible.
    prev_setup = RELEASES / "0.8.6" / "MISAKA-Scan-0.8.6-Setup.exe"
    if prev_setup.is_file():
        try:
            with ZipFile(embedded_payload(prev_setup)) as archive:
                for line in archive.read("upgrade-bases.txt").decode("ascii").splitlines():
                    line = line.strip()
                    if re.fullmatch(r"[a-f0-9]{64}", line):
                        hashes.add(line)
        except Exception:
            pass
    for file in RELEASES.glob("*/manifest.json"):
        if not re.fullmatch(RELEASE_DIR_NAME, file.parent.name):
            continue
        metadata = json.loads(file.read_text(encoding="utf-8"))
        value = metadata.get("esui_sha256") or metadata.get("payload_files", {}).get("upgrade/es00eb/esui.dll")
        if value:
            if not re.fullmatch(r"[a-f0-9]{64}", value):
                raise ValueError(f"Invalid Esui SHA-256 in release {file.parent.name}")
            hashes.add(value)
    return "".join(f"{value}\n" for value in sorted(hashes)).encode("ascii")


def upgrade_plan(base, work, manifest):
    expand = Path(os.environ["WINDIR"]) / "System32/expand.exe"
    extra_encoders = (*manifest["save_encoders"], "PDFFile.dll", "PDFLib.dll") if "save_encoders" in manifest else ()
    required = {}
    upgrade = []
    retired = []
    paths = set()
    for index, (cabinet, members) in enumerate(manifest["repacked"].items()):
        folder = work / f"cabinet-{index}"
        folder.mkdir()
        subprocess.run([str(expand), "-F:*", str(base / "setup" / cabinet), str(folder)],
                       check=True, capture_output=True)
        language = Path(cabinet).parent.name
        chosen = dict(members)
        if cabinet == "EsCore.cab":
            for member in extra_encoders:
                if member not in chosen:
                    chosen[member] = {"output_sha256": sha256((folder / member).read_bytes()).hexdigest()}
        for member, record in chosen.items():
            name = member.lower()
            if cabinet == "EsCore.cab":
                target = CORE_PATHS.get(name, "es00eb/ffmt/") + name
                required[target] = record["output_sha256"]
            else:
                prefix = RESOURCE_PATHS.get(name)
                if prefix is None:
                    raise ValueError(f"Unmapped localized resource: {member}")
                target = "/".join(part for part in (prefix, language, name) if part)
            checksum = record["output_sha256"]
            if target in paths or sha256((folder / member).read_bytes()).hexdigest() != checksum:
                raise ValueError(f"Invalid upgrade file: {target}")
            paths.add(target)
            upgrade.append(f"{checksum}\tsetup/{cabinet}\t{member}\t{target}\n")

        for member, checksum in manifest.get("retired", {}).get(cabinet, {}).items():
            name = member.lower()
            if (folder / member).exists() or not re.fullmatch(r"[a-f0-9]{64}", checksum):
                raise ValueError(f"Unexpected retired file: {member}")
            prefix = "es00eb/ffmt" if cabinet == "EsCore.cab" else "es00eb/ffmt/local"
            target = "/".join(part for part in (prefix, language, name) if part)
            if target in paths:
                raise ValueError(f"Upgrade path is used twice: {target}")
            paths.add(target)
            retired.append(f"{checksum} {target}\n")
    return {
        "upgrade.tsv": "".join(upgrade).encode("ascii"),
        "retired.sha256": "".join(retired).encode("ascii"),
        "installed.sha256": "".join(f"{digest} {file}\n" for file, digest in required.items()).encode("ascii"),
        "upgrade-bases.txt": known_bases(manifest),
    }


def make_icon(path):
    with Image.open(ICON) as original:
        art = original.convert("RGBA")
    bounds = art.getchannel("A").getbbox()
    if bounds is None or bounds == (0, 0, art.width, art.height):
        raise ValueError("Expected a transparent installer icon")
    fitted = ImageOps.contain(art.crop(bounds), (230, 230), Image.Resampling.LANCZOS)
    icon = Image.new("RGBA", (256, 256))
    icon.paste(fitted, ((256 - fitted.width) // 2, (256 - fitted.height) // 2))
    icon.save(path, sizes=[(size, size) for size in ICON_SIZES])
    with Image.open(path) as written:
        if written.ico.sizes() != {(size, size) for size in ICON_SIZES}:
            raise ValueError("Installer icon size table changed")


def embedded_payload(executable):
    """Read the sole managed resource from the compiled PE without starting it."""
    data = executable.read_bytes()
    pe, = struct.unpack_from("<I", data, 0x3C)
    if data[pe:pe + 4] != b"PE\0\0":
        raise ValueError("Invalid compiled setup image")
    sections, = struct.unpack_from("<H", data, pe + 6)
    opt_size, = struct.unpack_from("<H", data, pe + 20)
    magic, = struct.unpack_from("<H", data, pe + 24)
    if magic != 0x20B:
        raise ValueError("The setup image must be PE32+")
    optional = pe + 24

    def offset(rva, length):
        for index in range(sections):
            section = optional + opt_size + index * 40
            virtual, raw_size, raw = struct.unpack_from("<III", data, section + 12)
            if virtual <= rva and rva + length <= virtual + raw_size:
                return raw + rva - virtual
        raise ValueError("Installer resource is outside the PE sections")

    clr, clr_size = struct.unpack_from("<II", data, optional + 112 + 14 * 8)
    header = offset(clr, clr_size)
    resources, length = struct.unpack_from("<II", data, header + 24)
    start = offset(resources, length)
    actual, = struct.unpack_from("<I", data, start)
    limit = start + 4 + actual
    padding = start + length - limit
    if not 0 <= padding < 8 or any(data[limit:start + length]) or data[start + 4:start + 8] != b"PK\x03\x04":
        raise ValueError("Unexpected managed resource in the standalone installer")
    return BytesIO(data[start + 4:limit])


def build(version, source, release_dir=None):
    if not re.fullmatch(VERSION, version):
        raise ValueError("Use a version such as 0.8.3 or 0.9.0-alpha.5.")
    target_dir = release_dir if release_dir is not None else version
    if not re.fullmatch(RELEASE_DIR_NAME, target_dir) or target_dir.endswith("."):
        raise ValueError("Invalid release directory name.")
    if re.fullmatch(VERSION, source) and (RELEASES / source).is_dir():
        base, source_key = RELEASES / source, "source_release"
    elif re.fullmatch(r"Misaka-Scan-[A-Za-z0-9.-]+", source) and not source.endswith("."):
        base, source_key = BUILDS / source, "source_build"
    else:
        raise ValueError("Use a local release version or named build.")
    if RELEASES.resolve() != RELEASES or base.resolve() != base:
        raise ValueError("Use project-local build and release paths.")
    release = RELEASES / target_dir
    if release.exists() or release.is_symlink():
        raise FileExistsError(release)
    notes_path = PROJECT / "docs" / f"release-{target_dir}.md"
    if not notes_path.is_file():
        notes_path = PROJECT / "docs" / f"release-{version}.md"
    if not notes_path.is_file():
        raise FileNotFoundError(f"Missing release notes: {notes_path}")
    manifest = VERIFY(base)
    assembly_ver = numeric_assembly_version(version)
    is_prerelease = "-" in version
    setup_title = f"MISAKA Scan Setup ({version})" if is_prerelease else "MISAKA Scan Setup"
    sources = {f"{folder}/{relative}": expected
               for folder, key in (("setup", "files"), ("MisakaScanTools", "scan_tools"))
               for relative, expected in manifest.get(key, {}).items()}
    with TemporaryDirectory(prefix="installer-", dir=RELEASES) as temp:
        work = Path(temp)
        stage = work / target_dir
        stage.mkdir()
        payload = work / "payload.zip"
        metadata = upgrade_plan(base, work, manifest)
        with ZipFile(payload, "w", compression=ZIP_DEFLATED, compresslevel=6) as archive:
            for path in sorted(sources):
                mode = ZIP_STORED if path.lower().endswith(".cab") else ZIP_DEFLATED
                archive.write(base / path, path, compress_type=mode)
            for path, data in metadata.items():
                archive.writestr(path, data)

        exe = stage / (f"MISAKA-Scan-{version}-Setup.exe" if "save_encoders" in manifest else "Setup.exe")
        icon = work / "setup.ico"
        make_icon(icon)
        info = work / "SetupAssemblyInfo.cs"
        info.write_text(
            "using System.Reflection;\n"
            f'[assembly: AssemblyTitle("{setup_title}")]\n'
            '[assembly: AssemblyProduct("MISAKA Scan")]\n'
            f'[assembly: AssemblyCompany("{MAINTAINER}")]\n'
            f'[assembly: AssemblyDescription("MISAKA Scan installer ({version}) for Epson Perfection V550 Photo")]\n'
            f'[assembly: AssemblyCopyright("Packaging edited 2026 by {MAINTAINER}. '
            'Original scanner components by Seiko Epson Corporation.")]\n'
            f'[assembly: AssemblyVersion("{assembly_ver}")]\n'
            f'[assembly: AssemblyFileVersion("{assembly_ver}")]\n'
            f'[assembly: AssemblyInformationalVersion("{version}")]\n',
            encoding="ascii",
        )
        csc = Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
        refs = ["System.Windows.Forms", "System.IO.Compression", "System.IO.Compression.FileSystem"]
        subprocess.run([str(csc), "/nologo", "/platform:x64", "/optimize+", "/target:winexe",
                        f"/out:{exe}", f"/win32icon:{icon}", f"/resource:{payload},MisakaScan.Payload.zip",
                        *[f"/reference:{ref}.dll" for ref in refs],
                        str(Path(__file__).with_name("MisakaSetup.cs")), str(info)], cwd=work, check=True)
        expected = {**sources, **{path: sha256(data).hexdigest() for path, data in metadata.items()}}
        with ZipFile(embedded_payload(exe)) as archive:
            names = archive.namelist()
            actual = {path: sha256(archive.read(path)).hexdigest() for path in names}
        if len(names) != len(expected) or actual != expected:
            raise ValueError("Standalone installer did not round-trip its payload.")
        (stage / "manifest.json").write_text(json.dumps({
            "release_version": version,
            "release_dir": target_dir,
            "prerelease": is_prerelease,
            "assembly_version": assembly_ver,
            "source_commit": current_source_commit(),
            source_key: source, "setup_filename": exe.name,
            "setup_sha256": sha256(exe.read_bytes()).hexdigest(),
            "setup_bytes": exe.stat().st_size, "payload_files": actual,
            "esui_sha256": manifest["repacked"]["EsCore.cab"]["Esui.dll"]["output_sha256"],
            "save_encoders": manifest.get("save_encoders", []),
            "flower_art": manifest.get("flower_art", []),
            "setup_icon_sha256": sha256(ICON.read_bytes()).hexdigest(),
        }, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        (stage / "README.md").write_bytes(notes_path.read_bytes())
        write_sha256sums(stage)
        # Publish with the release directory's ACL. Windows gives
        # TemporaryDirectory a private, owner-only ACL that a rename retains.
        published = RELEASES / f".{target_dir}-{uuid4().hex}"
        published.mkdir()
        try:
            for file in stage.iterdir():
                shutil.copyfile(file, published / file.name)
            published.rename(release)
        finally:
            if published.exists():
                for file in stage.iterdir():
                    (published / file.name).unlink(missing_ok=True)
                published.rmdir()
    print(f"{len(actual)} payload files verified from {release / exe.name}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", nargs="?", default="0.3.0")
    parser.add_argument("source", nargs="?", default="0.2.0")
    parser.add_argument("--release-dir", default=None, help="Optional directory name under releases/ (defaults to version)")
    args = parser.parse_args()
    build(args.version, args.source, release_dir=args.release_dir)
