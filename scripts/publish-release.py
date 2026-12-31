"""Publish a verified Misaka Scan build to releases/<version> without overwrite."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import shutil
from tempfile import TemporaryDirectory


PROJECT = Path(__file__).resolve().parents[1]


def checked_manifest(build):
    manifest = json.loads((build / "manifest.json").read_text(encoding="utf-8"))
    for name, key, entry in (("setup", "files", "Setup.exe"),
                             ("MisakaScanTools", "scan_tools", "MisakaScanLauncher.exe")):
        folder = build / name
        if key not in manifest:
            if folder.exists() or folder.is_symlink():
                raise ValueError(f"Unlisted build folder: {name}")
            continue
        actual = {}
        for file in folder.rglob("*"):
            if file.is_symlink() or file.is_junction():
                raise ValueError(f"The build contains a linked path: {file}")
            if file.is_file():
                actual[file.relative_to(folder).as_posix()] = sha256(file.read_bytes()).hexdigest()
        if entry not in actual or actual != manifest[key]:
            raise ValueError(f"The build folder does not match its manifest: {name}")
    return manifest


def write_sha256sums(folder: Path) -> Path:
    candidates = sorted(
        p for p in folder.iterdir()
        if p.is_file() and (p.name in ("manifest.json", "README.md") or p.suffix.lower() == ".zip")
    )
    lines = [f"{sha256(p.read_bytes()).hexdigest()}  {p.name}" for p in candidates]
    out = folder / "SHA256SUMS.txt"
    out.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    return out


def publish(version, build_name, notes):
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-[0-9A-Za-z.-]+)?", version):
        raise ValueError("Use a version such as 0.1.0 or 0.9.0-alpha.5.")
    if not re.fullmatch(r"Misaka-Scan-[A-Za-z0-9.-]+", build_name):
        raise ValueError("Choose a named project build.")
    build = PROJECT / ".agent-work" / "output" / build_name
    release = PROJECT / "releases"
    target = release / version
    if build.resolve() != build or release.resolve() != release or notes.resolve().parent != PROJECT / "docs":
        raise ValueError("Use project-local build, release, and version notes paths.")
    if target.exists() or target.is_symlink():
        raise FileExistsError(target)
    manifest = checked_manifest(build)
    release.mkdir(exist_ok=True)
    with TemporaryDirectory(prefix="stage-", dir=release) as workspace:
        stage = Path(workspace) / version
        stage.mkdir()
        shutil.copytree(build / "setup", stage / "setup")
        if "scan_tools" in manifest:
            shutil.copytree(build / "MisakaScanTools", stage / "MisakaScanTools")
        shutil.copyfile(notes, stage / "README.md")
        manifest.update({"release_version": version, "source_build": build_name})
        (stage / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n",
                                             encoding="utf-8")
        checked_manifest(stage)
        write_sha256sums(stage)
        stage.rename(target)
    return target


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    parser.add_argument("build")
    parser.add_argument("notes", type=Path)
    args = parser.parse_args()
    print(publish(args.version, args.build, args.notes))
