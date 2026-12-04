"""Run and resume project-local Extra-Exposure jobs, including tile-only retries."""

import argparse
from contextlib import ExitStack
from hashlib import sha256
import json
import msvcrt
from pathlib import Path
from shutil import disk_usage
import subprocess
from tempfile import NamedTemporaryFile, TemporaryDirectory
from threading import Event, Thread

from PIL import Image

from scan_mosaic import DiskRGB, ScanTile, plan_capture_tiles, save_grid_tiff
from scan_tiff import BUNDLED, ROOT, SCRIPT_DIR, drain_errors, publish_scan


def digest(path):
    with path.open("rb") as handle:
        return sha256_file(handle)


def sha256_file(handle):
    state = sha256()
    while data := handle.read(1024 * 1024):
        state.update(data)
    return state.hexdigest()


def save_record(path, record, *, replace=True):
    output = NamedTemporaryFile(mode="w", dir=path.parent, encoding="utf-8", delete=False)
    temporary = Path(output.name)
    try:
        with output:
            json.dump(record, output, ensure_ascii=False, indent=2)
            output.write("\n")
        if replace:
            temporary.replace(path)
        else:
            path.hardlink_to(temporary)
    finally:
        temporary.unlink(missing_ok=True)


def geometry(tile, capture_mode="wia"):
    dpi, x, y, width, height = (tile[key] for key in ("dpi", "x", "y", "width", "height"))
    if any(type(value) is not int for value in (dpi, x, y, width, height)):
        raise ValueError("DPI and capture coordinates must be whole numbers.")
    if capture_mode not in ("wia", "twain"):
        raise ValueError("Select WIA or native TWAIN capture for each tile.")
    maximum_dpi = 600 if capture_mode == "wia" else 2400
    if not 50 <= dpi <= maximum_dpi or min(x, y) < 0 or min(width, height) <= 0:
        raise ValueError(f"The selected capture option requires 50–{maximum_dpi} DPI and positive dimensions.")
    if (x + width > 8.5 * dpi or y + height > 11.7 * dpi or width * height > 36_000_000):
        raise ValueError("Tile extends beyond the capture bounds.")
    return dpi, x, y, width, height


def stored_image(folder, record, expected, mode):
    path = folder / record["file"]
    if path.parent != folder or not path.is_file() or path.resolve() != path:
        raise ValueError("A recorded capture is missing or linked.")
    if record["geometry"] != list(expected) or record.get("mode", "wia") != mode or digest(path) != record["sha256"]:
        raise ValueError("A saved tile changed. Rescan the tile to replace the recorded capture.")
    return path


class JobCanceled(Exception):
    pass


def check_canceled(cancel):
    if cancel is not None and cancel.is_set():
        raise JobCanceled("Extra-Exposure was canceled. Completed tiles are saved in the job folder.")


def capture_tile(folder, index, expected, cancel=None):
    dpi, x, y, width, height = expected
    with NamedTemporaryFile(prefix=f"tile-{index + 1:02d}-", suffix=".bmp", dir=folder, delete=False) as output:
        target = Path(output.name)
    target.unlink()
    executable = (SCRIPT_DIR if BUNDLED else ROOT) / "CaptureV550.exe"
    job = [str(executable), "banded", str(dpi), str(target), *map(str, (x, y, width, height)), "--stream-stdio"]
    log = target.with_suffix(".ndjson")
    error = bytearray()
    with subprocess.Popen(job, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          creationflags=subprocess.CREATE_NO_WINDOW) as child:
        stderr = Thread(target=drain_errors, args=(child.stderr, error), daemon=True)
        stderr.start()
        finished = Event()

        def cancel_capture():
            while not finished.wait(0.1):
                if cancel.is_set():
                    try:
                        child.stdin.write(b"cancel\n")
                        child.stdin.flush()
                    except (OSError, ValueError):
                        pass
                    break

        watcher = Thread(target=cancel_capture, daemon=True) if cancel is not None else None
        if watcher is not None:
            watcher.start()
        last = b""
        try:
            with log.open("xb") as event_log:
                for line in child.stdout:
                    if b'"bytes":' in line:
                        continue
                    event_log.write(line)
                    last = line
            result = child.wait()
        except (Exception, KeyboardInterrupt):
            child.stdin.close()
            child.stdout.close()
            child.wait()
            raise
        finally:
            finished.set()
            if watcher is not None:
                watcher.join()
            stderr.join()
    if error:
        with log.open("ab") as event_log:
            event_log.write(error)
    if result == 2:
        raise JobCanceled(f"Tile {index + 1} was canceled. Completed tiles are saved in the job folder.")
    if result != 0:
        raise RuntimeError(f"Tile {index + 1} failed. See {log.name}.")
    complete = json.loads(last)
    actual = complete["geometry"]
    if complete["kind"] != "complete" or not complete["properties_restored"] or \
            (actual["dpi_x"], actual["dpi_y"], actual["x"], actual["y"], actual["width"], actual["height"]) != (
                dpi, dpi, x, y, width, height):
        raise ValueError("Capture parameters or driver restoration did not match the job.")
    return {"file": target.name, "geometry": list(expected), "sha256": digest(target),
            "seconds": complete["elapsed_ms"] / 1000, "log": log.name}


def run_job(plan, folder, rescan, reuse_only, output_name, *, cancel=None, progress=None):
    folder = folder.resolve()
    if not folder.is_relative_to(ROOT.resolve()) or folder == ROOT.resolve():
        raise ValueError("Place the capture job in a subfolder of the project output directory.")
    if Path(output_name).name != output_name or Path(output_name).suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Choose a TIFF filename for the job output.")
    folder.mkdir(exist_ok=True)
    lock_path = folder / "capture.lock"
    if lock_path.is_symlink():
        raise ValueError("The capture lock cannot be a linked file.")
    with lock_path.open("a+b") as lock:
        lock.seek(0)
        try:
            msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError as error:
            raise RuntimeError("This Extra-Exposure job is already active.") from error
        return process_job(plan, folder, rescan, reuse_only, output_name, cancel, progress)


def process_job(plan, folder, rescan, reuse_only, output_name, cancel, progress):
    destination = folder / output_name
    report_path = destination.with_suffix(".json")
    for target in (destination, report_path):
        if target.exists() or target.is_symlink():
            raise FileExistsError(target)
    modes = [tile.get("capture", "wia") for tile in plan["tiles"]]
    planned = [geometry(tile, mode) for tile, mode in zip(plan["tiles"], modes)]
    if not 2 <= len(planned) <= 128 or not set(rescan) <= set(range(1, len(planned) + 1)):
        raise ValueError("Choose a grid of 2–128 tiles and valid rescan indices.")
    if reuse_only and rescan:
        raise ValueError("Rescanning requires the capture worker.")
    journal = folder / "captures.json"
    if report_path == journal or journal.is_symlink():
        raise ValueError("Choose an output that keeps the capture journal separate.")
    saved = json.loads(journal.read_text(encoding="utf-8")) if journal.exists() else {}
    output_dpi = plan["output_dpi"]
    if type(output_dpi) is not int or not 1 <= output_dpi <= 6400:
        raise ValueError("Output DPI must be a whole number between 1 and 6400.")
    projected = [width * height * (output_dpi / dpi) ** 2 for dpi, _, _, width, height in planned]
    if any(pixels > 36_000_000 for pixels in projected):
        raise ValueError("The resampled tile exceeds 36 million pixels. Choose smaller tiles or lower output DPI.")
    captures = []
    for index, (expected, mode) in enumerate(zip(planned, modes)):
        check_canceled(cancel)
        key = str(index + 1)
        current = saved.get(key)
        matches_plan = current is not None and current["geometry"] == list(expected) and current.get("mode", "wia") == mode
        if matches_plan and index + 1 not in rescan:
            stored_image(folder, current, expected, mode)
        elif not reuse_only:
            current = capture_tile(folder, index, expected, cancel) if mode == "wia" else \
                capture_twain_tile(folder, index, expected, cancel)
            saved[key] = current
            save_record(journal, saved)
        else:
            raise ValueError(f"No verified capture for tile {index + 1}.")
        captures.append(current)
        if progress:
            progress(len(captures), len(planned))
    check_canceled(cancel)
    if disk_usage(folder).free < sum(projected) * 7 + 16 * 1024 * 1024:
        raise OSError("Insufficient space for the tile cache and TIFF. Captured tiles are saved.")
    with TemporaryDirectory(dir=folder, prefix="tiles-") as scratch, ExitStack() as cleanup:
        tiles = make_disk_tiles(folder, Path(scratch), planned, captures, output_dpi, cancel, cleanup)
        report = save_grid_tiff(tiles, output_dpi, destination, search=plan.get("search", 12),
                                overrides={int(k) - 1: tuple(v) for k, v in plan.get("offsets", {}).items()},
                                bounds=plan.get("bounds"), blend=plan.get("blend", "linear"),
                                strict=plan.get("strict", True), big=plan.get("bigtiff", False),
                                compress=plan.get("deflate", True), cancel=lambda: check_canceled(cancel))
    save_record(report_path, {**report, "captures": captures}, replace=False)
    return report


def make_disk_tiles(folder, scratch, planned, captures, output_dpi, cancel, cleanup):
    tiles = []
    for index, ((dpi, x, y, width, height), current) in enumerate(zip(planned, captures)):
        check_canceled(cancel)
        width, height = current.get("size", (width, height))
        path = scratch / f"{index}.rgb"
        with Image.open(folder / current["file"]) as original:
            picture, (x0, y0, x1, y1) = ScanTile(original, (x, y, width, height), dpi).at_dpi(output_dpi)
            profile = original.info.get("icc_profile")
            path.write_bytes(picture.tobytes())
            if picture is not original:
                picture.close()
        disk = DiskRGB(path, (x1 - x0, y1 - y0), {"icc_profile": profile})
        cleanup.callback(disk.close)
        # Geometry is in output pixels. The original DPI remains available for blend priority.
        tiles.append(RegisteredTile(disk, (x0, y0, x1, y1), dpi))
    return tiles


class RegisteredTile:
    def __init__(self, image, bounds, dpi):
        self.image, self.bounds, self.dpi = image, bounds, dpi

    def at_dpi(self, _):
        return self.image, self.bounds


def capture_twain_tile(folder, index, expected, cancel):
    dpi, x, y, width, height = expected
    with NamedTemporaryFile(prefix=f"tile-{index + 1:02d}-", suffix=".tif", dir=folder, delete=False) as output:
        target = Path(output.name)
    target.unlink()
    try:
        report = publish_scan(target, (dpi, 24, x / dpi, y / dpi, width / dpi, height / dpi),
                              compress=True, big=False, cancel=cancel)
    except InterruptedError as error:
        raise JobCanceled(f"Tile {index + 1} was canceled. Completed tiles are saved in the job folder.") from error
    return {"file": target.name, "geometry": list(expected), "mode": "twain", "sha256": digest(target),
            "size": [report["width"], report["height"]], "seconds": report["seconds"],
            "pixel_sha256": report["pixel_sha256"]}


def planned_grid(dpi, bounds, maximum_size, overlap, *, output_dpi=None, capture_mode="wia"):
    fields = ("x", "y", "width", "height")
    tiles = [{"dpi": dpi, "capture": capture_mode, **dict(zip(fields, item))}
             for item in plan_capture_tiles(bounds, maximum_size, overlap)]
    if not 2 <= len(tiles) <= 128:
        raise ValueError("The selected area and maximum tile size must produce between 2 and 128 tiles.")
    for tile in tiles:
        geometry(tile, capture_mode)
    return {"output_dpi": dpi if output_dpi is None else output_dpi, "tiles": tiles}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plan", type=Path)
    parser.add_argument("work_folder", type=Path)
    parser.add_argument("--rescan", type=int, nargs="+", default=())
    parser.add_argument("--reuse-only", action="store_true")
    parser.add_argument("--output", default="extra-exposure.tif")
    args = parser.parse_args()
    plan = json.loads(args.plan.read_text(encoding="utf-8-sig"))
    print(json.dumps(run_job(plan, args.work_folder, args.rescan, args.reuse_only, args.output)))
