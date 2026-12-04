"""Suggest and deskew one object using the pixels of a full-bed preview."""

import math
from dataclasses import dataclass

from PIL import Image, ImageFilter


def candidate_edges(pixels, axis):
    import numpy as np
    # Require the contrast transition to agree along much of the edge.
    step = 2
    gradients = np.diff(pixels, n=1, axis=axis)
    if axis == 0:
        gradients = gradients.T
    transitions = np.zeros_like(gradients)
    for shift in range(step + 1):
        transitions[:, shift:] += gradients[:, :gradients.shape[1] - shift]
    strength = np.maximum(
        np.mean(transitions >= 7, axis=0),
        np.mean(transitions <= -7, axis=0),
    )
    available = strength.copy()
    edges = []
    for _ in range(16):
        position = int(np.argmax(available))
        if available[position] < 0.19:
            break
        lo = max(0, position - 3)
        hi = min(len(strength), position + 4)
        # Prefer the center of the contrast transition.
        center = int(round(np.average(np.arange(lo, hi), weights=strength[lo:hi])))
        edges.append((center, float(available[position])))
        available[lo:hi] = 0
    return sorted(edges)


def detect_bounds(image):
    import numpy as np
    """Return (left, top, right, bottom) or None when evidence is weak.

    Designed for a single straight document against a contrasting scan bed.
    The right and bottom coordinates are exclusive.
    """
    sample = image.convert("RGB")
    sample.thumbnail((840, 840), Image.Resampling.LANCZOS)
    width, height = sample.size
    if min(width, height) < 40:
        return None
    pixels = np.asarray(sample.filter(ImageFilter.MedianFilter(3)), dtype=np.int16)
    # Include chromatic changes even when luminance is nearly constant.
    channels = np.moveaxis(pixels, 2, 0)
    gray = np.asarray(sample.convert("L").filter(ImageFilter.MedianFilter(3)), dtype=np.int16)

    best = None
    for plane in (gray, *channels):
        xs = candidate_edges(plane, 1)
        ys = candidate_edges(plane, 0)
        for i, (left, a) in enumerate(xs):
            for right, b in xs[i + 1:]:
                if right - left < width * 0.20:
                    continue
                for j, (top, c) in enumerate(ys):
                    for bottom, d in ys[j + 1:]:
                        if bottom - top < height * 0.20:
                            continue
                        score = math.prod((a, b, c, d)) ** 0.25
                        if best is not None and score <= best[0]:
                            continue
                        # Each detected side should span a substantial part of its candidate.
                        if min(a, b) < (bottom - top) / height * 0.52:
                            continue
                        if min(c, d) < (right - left) / width * 0.52:
                            continue
                        # Contrast along the four proposed sides rejects unrelated edges
                        # such as ruled paper or seams from neighboring objects.
                        if not coherent_border(plane, left, top, right, bottom):
                            continue
                        best = score, (left, top, right, bottom)
    if best is None:
        return None
    x0, y0, x1, y1 = best[1]
    return (
        round(x0 * image.width / width),
        round(y0 * image.height / height),
        round(x1 * image.width / width),
        round(y1 * image.height / height),
    )


def coherent_border(plane, left, top, right, bottom):
    import numpy as np
    # Trim corners so edge checks tolerate rounded corners and modest skew.
    xpad = max(2, (right - left) // 12)
    ypad = max(2, (bottom - top) // 12)
    width = plane.shape[1]
    height = plane.shape[0]
    if left < 3 or top < 3 or right + 3 >= width or bottom + 3 >= height:
        return False
    ys = slice(top + ypad, bottom - ypad)
    xs = slice(left + xpad, right - xpad)
    jumps = (
        plane[ys, left + 3] - plane[ys, left - 3],
        plane[ys, right - 3] - plane[ys, right + 3],
        plane[top + 3, xs] - plane[top - 3, xs],
        plane[bottom - 3, xs] - plane[bottom + 3, xs],
    )
    return all(max(np.mean(edge >= 7), np.mean(edge <= -7)) >= 0.62 for edge in jumps)


@dataclass(frozen=True)
class DocumentBorder:
    # Order is upper left, upper right, lower right, lower left.
    corners: tuple

    @property
    def bounds(self):
        xs, ys = zip(*self.corners)
        return tuple(round(value) for value in (min(xs), min(ys), max(xs), max(ys)))

    @property
    def angle(self):
        (x0, y0), (x1, y1) = self.corners[:2]
        return math.degrees(math.atan2(y1 - y0, x1 - x0))

    @classmethod
    def from_bounds(cls, box):
        left, top, right, bottom = box
        return cls(((left, top), (right, top), (right, bottom), (left, bottom)))


def component_runs(mask):
    """Group adjacent horizontal foreground runs using four-way connectivity."""
    import numpy as np
    parents = []
    runs = []
    previous = []

    def root(index):
        while index != parents[index]:
            parents[index] = parents[parents[index]]
            index = parents[index]
        return index

    for y, row in enumerate(mask):
        changes = np.flatnonzero(np.diff(row, prepend=False, append=False))
        current = []
        first = 0
        for left, right in changes.reshape(-1, 2).tolist():
            index = len(runs)
            parents.append(index)
            runs.append((y, left, right))
            current.append(index)
            while first < len(previous) and runs[previous[first]][2] <= left:
                first += 1
            for neighbor in range(first, len(previous)):
                above = previous[neighbor]
                if runs[above][1] >= right:
                    break
                parents[root(above)] = root(index)
        previous = current

    groups = {}
    for index, run in enumerate(runs):
        groups.setdefault(root(index), []).append(run)
    return groups.values()


def hull(points):
    import numpy as np
    def half(ordered):
        edges = []
        for point in ordered:
            while len(edges) >= 2:
                (ax, ay), (bx, by) = edges[-2:]
                if (bx - ax) * (point[1] - ay) > (by - ay) * (point[0] - ax):
                    break
                edges.pop()
            edges.append(point)
        return edges[:-1]

    ordered = sorted(set(points))
    return np.array(half(ordered) + half(reversed(ordered)), dtype=float)


def oriented_rectangle(points):
    import numpy as np
    edges = np.roll(points, -1, axis=0) - points
    # Choose the side nearest horizontal so deskew rotates by no more than 45 degrees.
    angles = (np.arctan2(edges[:, 1], edges[:, 0]) + np.pi / 4) % (np.pi / 2) - np.pi / 4
    best = None
    for angle in angles:
        u = np.array((np.cos(angle), np.sin(angle)))
        v = np.array((-u[1], u[0]))
        x, y = points @ u, points @ v
        left, right, top, bottom = x.min(), x.max(), y.min(), y.max()
        area = (right - left) * (bottom - top)
        if best is None or area < best[0]:
            best = area, np.array((left * u + top * v, right * u + top * v,
                                   right * u + bottom * v, left * u + bottom * v))
    return best


def border_contrast(image, corners):
    import numpy as np
    """Check that the object has a visible edge on all four sides."""
    support = []
    fractions = np.linspace(0.12, 0.88, 33)[:, None]
    height, width = image.shape[:2]
    for start, end in zip(corners, np.roll(corners, -1, axis=0)):
        side = end - start
        unit = side / np.linalg.norm(side)
        offset = np.array((-unit[1], unit[0])) * min(3, np.linalg.norm(side) / 12)
        center = start + fractions * side
        inside = np.rint(center + offset).astype(int)
        outside = np.rint(center - offset).astype(int)
        if not np.logical_and(outside >= 0, outside < (width, height)).all():
            return 0
        if not np.logical_and(inside >= 0, inside < (width, height)).all():
            return 0
        delta = image[inside[:, 1], inside[:, 0]] - image[outside[:, 1], outside[:, 0]]
        support.append(float(np.quantile(np.abs(delta).max(axis=1), 0.35)))
    return min(support)


def detect_document(image):
    import numpy as np
    sample = image.convert("RGB")
    sample.thumbnail((840, 840), Image.Resampling.LANCZOS)
    if min(sample.size) < 40:
        return None
    pixels = np.asarray(sample.filter(ImageFilter.MedianFilter(3)), dtype=np.int16)
    rim = np.concatenate((pixels[:7].reshape(-1, 3), pixels[-7:].reshape(-1, 3),
                          pixels[:, :7].reshape(-1, 3), pixels[:, -7:].reshape(-1, 3)))
    distance = np.max(np.abs(pixels - np.median(rim, axis=0)), axis=2)
    height, width = distance.shape
    scale = np.array((image.width / width, image.height / height))
    best = None
    for limit in (40, 24, 13, 8):
        for runs in component_runs(distance >= limit):
            area = sum(right - left for _, left, right in runs)
            if area < max(width * height * 0.002, 100):
                continue
            left = min(l for _, l, _ in runs)
            right = max(r for _, _, r in runs)
            top, bottom = runs[0][0], runs[-1][0] + 1
            if left < 3 or top < 3 or right > width - 3 or bottom > height - 3:
                continue
            if min(right - left, bottom - top) < 14:
                continue
            points = hull((x, y + dy) for y, l, r in runs for x in (l, r) for dy in (0, 1))
            rectangle_area, corners = oriented_rectangle(points)
            if rectangle_area <= 0 or area / rectangle_area < 0.69:
                continue
            contrast = border_contrast(pixels, corners)
            if contrast < 7:
                continue
            score = min(contrast, 60) * math.sqrt(area)
            if best is None or score > best[0]:
                best = score, DocumentBorder(tuple(tuple(map(float, point)) for point in corners * scale))
    axis = detect_bounds(image)
    if best is None:
        return DocumentBorder.from_bounds(axis) if axis else None
    if axis and abs(best[1].angle) < 0.7 and max(abs(a - b) for a, b in zip(axis, best[1].bounds)) < 5:
        return DocumentBorder.from_bounds(axis)
    return best[1]


def image_dpi(image):
    try:
        dpi = tuple(map(float, image.info.get("dpi", ())))
    except (TypeError, ValueError):
        return None
    return dpi if len(dpi) == 2 and all(math.isfinite(d) and 0 < d <= 100000 for d in dpi) else None


def expanded_border(border, size, dpi, margin_mm):
    """Expand in physical units and reduce the margin if it crosses the scan edge."""
    if dpi is None:
        return border, 0
    (left, top), (right, upper), (far, bottom), (near, lower) = border.corners
    if left == near and right == far and top == upper and bottom == lower:
        fx, fy = (value / 25.4 for value in dpi)
        margin = max(0, min(margin_mm, left / fx, top / fy,
                            (size[0] - right) / fx, (size[1] - bottom) / fy))
        dx, dy = fx * margin, fy * margin
        return DocumentBorder.from_bounds((left-dx, top-dy, right+dx, bottom+dy)), margin
    import numpy as np
    factors = np.array(dpi) / 25.4
    corners = np.array(border.corners)
    physical = corners / factors
    x = physical[1] - physical[0]
    y = physical[3] - physical[0]
    x, y = x / np.linalg.norm(x), y / np.linalg.norm(y)
    # Perpendicular offsets keep the requested distance even with unequal X/Y DPI.
    right = np.array((y[1], -y[0]))
    down = np.array((-x[1], x[0]))
    matrix = np.stack((right, down))
    movement = np.linalg.solve(matrix, np.array(((-1, 1, 1, -1), (-1, -1, 1, 1)))).T * factors
    margin = margin_mm
    for corner, delta in zip(corners, movement):
        for position, direction, limit in zip(corner, delta, size):
            if direction > 0:
                margin = min(margin, (limit - position) / direction)
            if direction < 0:
                margin = min(margin, -position / direction)
    margin = max(0, margin)
    return DocumentBorder(tuple(map(tuple, corners + movement * margin))), margin


def deskew(image, border):
    import numpy as np
    corners = np.asarray(border.corners)
    width = max(1, round(np.linalg.norm(corners[1] - corners[0])))
    height = max(1, round(np.linalg.norm(corners[3] - corners[0])))
    if width * height > image.width * image.height * 2:
        raise ValueError("校正区域过大。")
    quad = tuple(corners[[0, 3, 2, 1]].ravel())
    return image.transform((width, height), Image.Transform.QUAD, quad, Image.Resampling.BICUBIC)
