"""Register adjacent scans using their physical bed coordinates."""

from dataclasses import dataclass
import mmap
from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image

from scan_tiff import write_rgb_strips


def epson_scan_size_limit(bits_per_pixel, rotated=False):
    """Return the two axis limits checked by Esui.dll before saving."""
    limit = (10_500 if bits_per_pixel == 48 else 21_000, 30_000)
    return limit[::-1] if rotated else limit


def capture_intervals(origin, extent, maximum, shared):
    if origin < 0 or extent <= 0 or not 0 <= shared < maximum:
        raise ValueError("Use positive capture dimensions and overlap smaller than the tile limit.")
    if extent <= maximum:
        return ((origin, extent),)
    # Distribute the new coverage evenly so the last tile is not a narrow strip.
    advance = maximum - shared
    coverage = extent - shared
    count = (coverage + advance - 1) // advance
    edges = [origin + i * coverage // count for i in range(count + 1)]
    return tuple((begin, end - begin + shared) for begin, end in zip(edges, edges[1:]))


def plan_capture_tiles(bounds, maximum_size, overlap_size):
    """Return row-major (x, y, width, height) tiles in pixels at the capture DPI."""
    x, y, width, height = bounds
    max_width, max_height = maximum_size
    x_overlap, y_overlap = overlap_size
    columns = capture_intervals(x, width, max_width, x_overlap)
    rows = capture_intervals(y, height, max_height, y_overlap)
    return tuple((left, top, w, h) for top, h in rows for left, w in columns)


@dataclass(frozen=True)
class ScanTile:
    image: Image.Image
    bounds: tuple[int, int, int, int]
    dpi: int

    def at_dpi(self, dpi):
        x, y, width, height = self.bounds
        if self.dpi <= 0 or self.image.size != (width, height):
            raise ValueError("Tile dimensions must match the recorded capture geometry.")
        scale = dpi / self.dpi
        x0, y0, x1, y1 = (round(v * scale) for v in (x, y, x + width, y + height))
        if x0 >= x1 or y0 >= y1:
            raise ValueError("The output DPI rounds a tile to zero size.")
        target_size = (x1 - x0, y1 - y0)
        if target_size[0] * target_size[1] > 36_000_000:
            raise ValueError("The resampled tile exceeds 36 million pixels. Use smaller capture tiles.")
        image = self.image if self.image.mode == "RGB" else self.image.convert("RGB")
        if image.size != target_size:
            image = image.resize(target_size, Image.Resampling.LANCZOS)
        return image, (x0, y0, x1, y1)


class DiskRGB:
    """Slice an RGB tile from disk so blending can keep only its active rows in RAM."""

    mode = "RGB"

    def __init__(self, path, size, info):
        self.size, self.info = size, info
        width, height = size
        with path.open("rb") as handle:
            self.mapping = mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ)
        self.rows = np.ndarray((height, width, 3), dtype=np.uint8, buffer=self.mapping)

    def crop(self, bounds):
        left, top, right, bottom = bounds
        return Image.fromarray(np.array(self.rows[top:bottom, left:right], copy=True))

    def close(self):
        del self.rows
        self.mapping.close()


def overlap(a, b):
    return max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])


def luminance(image):
    return np.array(image.convert("L"), dtype=np.float32)


def aligned_offset(first, a, second, b, search):
    """Return (dx, dy, score) or raise when the overlap cannot locate the patch."""
    x0, y0, x1, y1 = overlap(a, b)
    margin = search + 2
    x0, y0, x1, y1 = x0 + margin, y0 + margin, x1 - margin, y1 - margin
    if min(x1 - x0, y1 - y0) < 24:
        raise ValueError("There is too little overlap for the chosen alignment search.")
    width, height = x1 - x0, y1 - y0
    if (width + 2 * search) * (height + 2 * search) > 2_000_000:
        return sampled_offset(first, a, second, b, (x0, y0, x1, y1), search)
    step = max(1, (max(x1 - x0, y1 - y0) + 127) // 128)
    sample = first.crop((x0 - a[0], y0 - a[1], x1 - a[0], y1 - a[1]))
    reference = luminance(sample)[::step, ::step].copy()
    target = second.crop((x0 - b[0] - search, y0 - b[1] - search, x1 - b[0] + search, y1 - b[1] + search))
    candidate = luminance(target)
    reference -= reference.mean()
    ref_norm = np.sqrt(np.sum(reference * reference))
    if ref_norm < 3 * np.sqrt(reference.size):
        raise ValueError("The overlap has too little detail. Use bed coordinates or a wider overlap.")

    def score(dx, dy):
        y, x = search - dy, search - dx
        pixels = candidate[y:y + y1 - y0:step, x:x + x1 - x0:step].copy()
        pixels -= pixels.mean()
        norm = np.sqrt(np.sum(pixels * pixels))
        return float(np.sum(reference * pixels) / (ref_norm * norm)) if norm else -1.0

    candidates = []
    for dy in range(-search, search + 1):
        for dx in range(-search, search + 1):
            candidates.append((score(dx, dy), dx, dy))
    value, dx, dy = max(candidates)
    runner_up = max((v for v, x, y in candidates if max(abs(x - dx), abs(y - dy)) > 2), default=-1)
    if value < .75 or value - runner_up < .004:
        raise ValueError("The overlap did not produce a reliable alignment.")
    return dx, dy, value


def sampled_offset(first, a, second, b, area, search):
    x0, y0, x1, y1 = area
    width, height = min(x1 - x0, 512), min(y1 - y0, 512)
    scores = []
    last_error = None
    # Test three separated patches so a blank center does not prevent alignment.
    for position in (1, 0, 2):
        x = x0 + (x1 - x0 - width) * position // 2
        y = y0 + (y1 - y0 - height) * position // 2
        margin = search + 2
        box = (x - margin, y - margin, x + width + margin, y + height + margin)
        first_patch = first.crop(tuple(value - a[i % 2] for i, value in enumerate(box)))
        second_patch = second.crop(tuple(value - b[i % 2] for i, value in enumerate(box)))
        try:
            scores.append(aligned_offset(first_patch, box, second_patch, box, search))
        except ValueError as error:
            last_error = error
    if not scores:
        raise ValueError("No sampled overlap gave a reliable alignment.") from last_error
    best = max(scores, key=lambda score: score[2])
    if any(max(abs(dx - best[0]), abs(dy - best[1])) > 2 for dx, dy, _ in scores):
        raise ValueError("Sampled overlap positions disagree.")
    return best


def stitch_pair(first, second, dpi, search=12, manual_offset=None, blend="linear"):
    """Join two horizontal or vertical strips. The output contains covered pixels only."""
    if not 1 <= dpi <= 6400 or not 0 <= search <= 64:
        raise ValueError("Output DPI or alignment search is outside the allowed range.")
    if blend not in ("linear", "midpoint", "higher-dpi"):
        raise ValueError("Choose linear, midpoint, or higher-dpi blending.")
    a_image, a = first.at_dpi(dpi)
    b_image, b = second.at_dpi(dpi)
    a_dpi, b_dpi = first.dpi, second.dpi
    dx, dy, score = 0, 0, None
    if manual_offset is not None:
        dx, dy = manual_offset
    elif search:
        dx, dy, score = aligned_offset(a_image, a, b_image, b, search)
    b = b[0] + dx, b[1] + dy, b[2] + dx, b[3] + dy
    # Trim the perpendicular edges to their shared extent to avoid uncovered corners.
    horizontal = abs((b[0] + b[2]) - (a[0] + a[2])) >= abs((b[1] + b[3]) - (a[1] + a[3]))
    shared = overlap(a, b)
    if min(shared[2] - shared[0], shared[3] - shared[1]) <= 0:
        raise ValueError("The tiles do not overlap.")
    if horizontal:
        bounds = min(a[0], b[0]), shared[1], max(a[2], b[2]), shared[3]
        if a[0] > b[0]:
            a_image, b_image, a, b = b_image, a_image, b, a
            a_dpi, b_dpi = b_dpi, a_dpi
    else:
        bounds = shared[0], min(a[1], b[1]), shared[2], max(a[3], b[3])
        if a[1] > b[1]:
            a_image, b_image, a, b = b_image, a_image, b, a
            a_dpi, b_dpi = b_dpi, a_dpi
    left, top, right, bottom = bounds
    if (right - left) * (bottom - top) > 36_000_000:
        raise ValueError("This in-memory stitch exceeds 36 million output pixels.")
    if (horizontal and a[2] > b[2]) or (not horizontal and a[3] > b[3]):
        raise ValueError("One tile is contained in the other along the joining direction.")

    result = Image.new("RGB", (right - left, bottom - top))
    for image, tile in ((a_image, a), (b_image, b)):
        x0, y0, x1, y1 = overlap(tile, bounds)
        result.paste(image.crop((x0 - tile[0], y0 - tile[1], x1 - tile[0], y1 - tile[1])),
                     (x0 - left, y0 - top))
    x0, y0, x1, y1 = shared
    blend_size = (x1 - x0, y1 - y0)
    steps = blend_size[0 if horizontal else 1]
    if blend == "midpoint":
        ramp = (np.arange(steps) >= steps // 2).astype(np.uint8) * 255
    elif blend == "higher-dpi" and a_dpi != b_dpi:
        ramp = np.full(steps, 255 if b_dpi > a_dpi else 0, dtype=np.uint8)
    else:
        ramp = np.rint(np.linspace(0, 255, steps)).astype(np.uint8)
    ramp = np.broadcast_to(ramp if horizontal else ramp[:, None], (blend_size[1], blend_size[0]))
    mask = Image.fromarray(ramp.copy())
    a_crop = a_image.crop((x0 - a[0], y0 - a[1], x1 - a[0], y1 - a[1]))
    b_crop = b_image.crop((x0 - b[0], y0 - b[1], x1 - b[0], y1 - b[1]))
    result.paste(Image.composite(b_crop, a_crop, mask), (x0 - left, y0 - top))
    result.info["dpi"] = (dpi, dpi)
    return result, {"bounds": bounds, "offset": (dx, dy), "score": score, "dpi": dpi, "blend": blend}


def stitch_grid(tiles, dpi, *, search=12, overrides=None, blend="linear", bounds=None, strict=False):
    """Register a grid with local pairwise evidence and blend only fully covered output."""
    pictures, adjusted, source_dpi, profile, report = register_grid(
        tiles, dpi, search=search, overrides=overrides, blend=blend, bounds=bounds, strict=strict)
    left, top, right, bottom = report["bounds"]
    width, height = right - left, bottom - top
    if width * height > 36_000_000:
        raise ValueError("The RGB preview exceeds the in-memory grid dimensions.")
    result = Image.new("RGB", (width, height))
    for y, pixels in grid_bands(pictures, adjusted, source_dpi, report["bounds"], blend):
        result.paste(Image.fromarray(pixels), (0, y))
    result.info["dpi"] = (dpi, dpi)
    if profile:
        result.info["icc_profile"] = profile
    return result, report


def register_grid(tiles, dpi, *, search=12, overrides=None, blend="linear", bounds=None, strict=False):
    if not 1 <= dpi <= 6400 or not 0 <= search <= 64 or len(tiles) < 2 or len(tiles) > 128:
        raise ValueError("Unsupported grid size, DPI or alignment search.")
    if blend not in ("linear", "midpoint", "higher-dpi"):
        raise ValueError("Choose linear, midpoint, or higher-dpi blending.")
    overrides = {0: (0, 0), **(overrides or {})}
    for index, (dx, dy) in overrides.items():
        if not 0 <= index < len(tiles) or not isinstance(dx, int) or not isinstance(dy, int):
            raise ValueError("Manual offsets must select a valid tile and use whole output pixels.")
    prepared = [tile.at_dpi(dpi) for tile in tiles]
    pictures, nominal = zip(*prepared)
    edges = []
    mismatches = []
    for first, a in enumerate(nominal):
        for second in range(first + 1, len(tiles)):
            b = nominal[second]
            x0, y0, x1, y1 = overlap(a, b)
            if min(x1 - x0, y1 - y0) <= 0:
                continue
            if search:
                try:
                    dx, dy, score = aligned_offset(pictures[first], a, pictures[second], b, search)
                except ValueError as error:
                    mismatches.append({"tiles": (first, second), "reason": str(error)})
                else:
                    edges.append((score, first, second, dx, dy))
    # Anchor manual placements, then propagate strongest matches to adjacent tiles.
    positions = dict(overrides)
    placement = {index: "manual" if index else "anchor" for index in positions}
    edges.sort(reverse=True)
    while len(positions) < len(tiles):
        for score, a, b, dx, dy in edges:
            if a in positions and b not in positions:
                x, y = positions[a]
                positions[b], placement[b] = (x + dx, y + dy), "matched"
                break
            if b in positions and a not in positions:
                x, y = positions[b]
                positions[a], placement[a] = (x - dx, y - dy), "matched"
                break
        else:
            index = next(i for i in range(len(tiles)) if i not in positions)
            if strict and search:
                raise ValueError(f"Tile {index + 1} needs a manual offset or a clearer overlap.")
            positions[index], placement[index] = (0, 0), "bed"
    adjusted = []
    for index, (x0, y0, x1, y1) in enumerate(nominal):
        dx, dy = positions[index]
        adjusted.append((x0 + dx, y0 + dy, x1 + dx, y1 + dy))
    residual = []
    for score, a, b, dx, dy in edges:
        error = (positions[b][0] - positions[a][0] - dx, positions[b][1] - positions[a][1] - dy)
        if max(map(abs, error)) > 2:
            residual.append({"tiles": (a, b), "error": error, "score": score})
    if strict and residual:
        raise ValueError("Grid alignments disagree. Review the listed overlaps or assign manual offsets.")
    if bounds is None:
        bounds = common_grid_bounds(nominal, adjusted)
    unique_profiles = {tile.image.info.get("icc_profile") for tile in tiles}
    if len(unique_profiles) != 1:
        raise ValueError("All tiles need the same ICC profile before blending.")
    return pictures, adjusted, [tile.dpi for tile in tiles], unique_profiles.pop(), {
        "bounds": bounds, "dpi": dpi, "blend": blend, "offsets": positions,
        "placement": placement, "rejected_overlaps": mismatches, "inconsistent_overlaps": residual}


def common_grid_bounds(nominal, adjusted):
    """Crop moved outer edges and leave an explicit coverage check for interior gaps."""
    left = min(box[0] for box in nominal)
    top = min(box[1] for box in nominal)
    right = max(box[2] for box in nominal)
    bottom = max(box[3] for box in nominal)
    return (max(new[0] for old, new in zip(nominal, adjusted) if old[0] == left),
            max(new[1] for old, new in zip(nominal, adjusted) if old[1] == top),
            min(new[2] for old, new in zip(nominal, adjusted) if old[2] == right),
            min(new[3] for old, new in zip(nominal, adjusted) if old[3] == bottom))


def grid_bands(pictures, boxes, source_dpi, bounds, blend):
    left, top, right, bottom = bounds
    width, height = right - left, bottom - top
    if not 0 < width <= 100_000 or not 0 < height <= 100_000:
        raise ValueError("Invalid grid output dimensions.")
    # Bound the temporary coverage and pixel buffers even at very wide output sizes.
    rows_per_band = grid_band_rows(width)
    x = np.arange(left, right)
    for y in range(top, bottom, rows_per_band):
        lines = min(rows_per_band, bottom - y)
        weights = np.zeros((lines, width), dtype=np.float32)
        pixels = np.zeros((lines, width, 3), dtype=np.float32)
        best_dpi = np.zeros((lines, width), dtype=np.uint16) if blend == "higher-dpi" else None
        for picture, (a, b, c, d), dpi in zip(pictures, boxes, source_dpi):
            p, q, r, s = overlap((a, b, c, d), (left, y, right, y + lines))
            if p >= r or q >= s:
                continue
            cols, rows = slice(p - left, r - left), slice(q - y, s - y)
            dx = np.minimum(x[cols] - a + 1, c - x[cols])
            row_index = np.arange(q, s)
            dy = np.minimum(row_index - b + 1, d - row_index)
            weight = np.minimum(dy[:, None], dx).astype(np.float32)
            block = np.asarray(picture.crop((p - a, q - b, r - a, s - b)), dtype=np.float32)
            totals = weights[rows, cols]
            target = pixels[rows, cols]
            if best_dpi is not None:
                best = best_dpi[rows, cols]
                better = best < dpi
                totals[better] = 0
                target[better] = 0
                best[better] = dpi
                weight *= best == dpi
            if blend == "midpoint":
                use = weight > totals
                totals[use] = weight[use]
                target[use] = block[use] * weight[use, None]
            else:
                totals += weight
                target += block * weight[..., None]
        gap = weights == 0
        if gap.any():
            row, column = np.argwhere(gap)[0]
            raise ValueError(f"Missing scan coverage near output pixel ({left + column}, {y + row}).")
        pixels = np.rint(pixels / weights[..., None]).astype(np.uint8)
        yield y - top, pixels


def grid_band_rows(width):
    return min(128, max(1, 512_000 // width))


def save_grid_tiff(tiles, dpi, destination, *, compress=True, big=False, cancel=None, **options):
    """Write a stitched grid in bounded row bands and publish only complete output."""
    destination = Path(destination)
    if destination.exists() or destination.is_symlink():
        raise FileExistsError(destination)
    pictures, adjusted, source_dpi, profile, report = register_grid(tiles, dpi, **options)
    left, top, right, bottom = report["bounds"]
    width, height = right - left, bottom - top
    bands = grid_bands(pictures, adjusted, source_dpi, report["bounds"], report["blend"])

    def read_strips():
        for _, pixels in bands:
            if cancel:
                cancel()
            yield pixels.tobytes()

    with TemporaryDirectory(dir=destination.parent, prefix="mosaic-") as scratch:
        partial = Path(scratch) / "output.tif"
        with partial.open("xb") as output:
            encoding = write_rgb_strips(read_strips(), output, width, height,
                                        dpi, 24, grid_band_rows(width), compress=compress, big=big,
                                        icc=profile or b"")
        if cancel:
            cancel()
        destination.hardlink_to(partial)  # Atomic publication that fails if the destination exists.
    return {**report, **encoding}
