"""Pack the approved flower artwork as two bitmap inserts per theme."""

from io import BytesIO
from pathlib import Path
import struct

from PIL import Image, ImageChops


THEMES = (
    "01-rose",
    "02-lily",
    "03-tulip",
    "04-sunflower",
    "05-hydrangea",
    "06-orchid",
    "07-lotus",
    "08-poppy",
    "09-dahlia",
    "10-lily-of-the-valley",
    "11-cherry-blossom",
)
SPLASH_TILE_ID = 32000
HEADER_TILE_ID = SPLASH_TILE_ID + len(THEMES)
SPLASH_BOX = (2, 39, 162, 166)
HEADER_BOX = (0, 0, 50, 40)
ICE_BADGES = {110: 112, 113: 115}
ICE_BADGE_BOX = (401, 116, 468, 178)
REVIEW = Path(__file__).resolve().parents[2] / "assets/branding-review/2026-11-20"


def read_bitmap(folder, name, size):
    with Image.open(folder / name) as image:
        if image.format != "PNG" or image.mode != "RGB" or image.size != size:
            raise ValueError(f"Unexpected approved bitmap: {folder.name}/{name}")
        return image.copy()


def bitmap_data(image):
    stream = BytesIO()
    image.save(stream, format="BMP")
    return stream.getvalue()[14:]


def patch_resources(path, brand, restore_ice=False):
    api = brand["RESOURCES"]["resource_api"]()
    read_resource = brand["RESOURCES"]["read_resource"]
    ordinal = brand["ordinal"]
    kind = ordinal(2)
    items = [(identifier, f"splash-{identifier}.png", (480, 200), SPLASH_BOX)
             for identifier in brand["SPLASH_IDS"]]
    items.append((brand["HEADER_ID"], "header.png", (380, 48), HEADER_BOX))

    originals = {}
    bitmaps = {}
    for identifier, name, size, _ in items:
        original = read_bitmap(REVIEW / "00-current", name, size)
        raw = read_resource(api, path, 0, kind, ordinal(identifier))
        if struct.unpack_from("<IiiHHI", raw) != (40, *size, 1, 24, 0):
            raise ValueError(f"Unexpected built bitmap {identifier}")
        built = Image.frombytes("RGB", size, raw[40:], "raw", "BGR", 0, -1)
        if built.tobytes() != original.tobytes():
            raise ValueError(f"Approved base image differs from built bitmap: {name}")
        originals[identifier] = original
        bitmaps[identifier] = raw

    updates = []
    if restore_ice:
        for target, source in ICE_BADGES.items():
            if ImageChops.difference(originals[target], originals[source]).getbbox() != ICE_BADGE_BOX:
                raise ValueError(f"Unexpected Digital ICE badge difference: {target}/{source}")
            updates.append((kind, ordinal(target), bitmaps[source]))

    for index, theme in enumerate(THEMES):
        tiles = {}
        for identifier, name, size, box in items:
            approved = read_bitmap(REVIEW / theme, name, size)
            original = originals[identifier].copy()
            tile = approved.crop(box)
            original.paste(tile, box[:2])
            if original.tobytes() != approved.tobytes():
                raise ValueError(f"Unapproved changes beyond the inset: {theme}/{name}")
            resource = (HEADER_TILE_ID if box == HEADER_BOX else SPLASH_TILE_ID) + index
            payload = bitmap_data(tile)
            if tiles.setdefault(resource, payload) != payload:
                raise ValueError(f"Splash variants have different flower inserts for {theme}")
        for resource, payload in tiles.items():
            name = ordinal(resource)
            try:
                read_resource(api, path, 0, kind, name)
            except OSError as error:
                if error.winerror not in (1813, 1814, 1815):
                    raise
            else:
                raise ValueError(f"Bitmap identifier already used: {resource}")
            updates.append((kind, name, payload))
    brand["write_checked"](api, path, 0, updates)
