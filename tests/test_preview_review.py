"""Synthetic border and window-lifecycle regression checks for offline preview."""

from math import cos, dist, radians, sin
from pathlib import Path
import runpy
import struct
import sys
import tempfile
import tkinter as tk
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from numpy.random import default_rng
from PIL import Image, ImageDraw


PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT / "scripts"))
from preview_bounds import DocumentBorder, deskew, detect_bounds, detect_document, expanded_border
from preview_stream import HEADER, PreviewBands


class BandTests(unittest.TestCase):
    def test_split_header_and_rows_in_both_dib_orientations(self):
        top = bytes((30, 20, 10, 60, 50, 40, 0, 0))
        bottom = bytes((90, 80, 70, 120, 110, 100, 0, 0))
        blank = (49, 53, 58)
        for height in (-2, 2):
            with self.subTest(height=height):
                bands = PreviewBands(2, 2)
                header = HEADER.pack(HEADER.size, 2, height, 1, 24, 0, 16, 0, 0, 0, 0)
                first, second = (top, bottom) if height < 0 else (bottom, top)
                self.assertFalse(bands.accept(0, header[:19]))
                self.assertFalse(bands.accept(19, header[19:] + first[:3]))
                self.assertEqual(bands.image.tobytes(), bytes(blank) * 4)
                self.assertTrue(bands.accept(HEADER.size + 3, first[3:] + second[:2]))
                row = 0 if height < 0 else 1
                self.assertEqual(bands.image.getpixel((0, row)), tuple(first[2::-1]))
                self.assertEqual(bands.image.getpixel((0, 1 - row)), blank)
                self.assertEqual(bands.rows, 1)
                self.assertTrue(bands.accept(HEADER.size + 10, second[2:]))
                self.assertEqual(bands.rows, 2)
                self.assertEqual(
                    bands.image.tobytes(),
                    bytes((10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120)),
                )

    def test_rejects_discontinuous_and_incompatible_data(self):
        with self.assertRaises(ValueError):
            PreviewBands(2, 2).accept(1, b"x")
        with self.assertRaises(ValueError):
            PreviewBands(2, 2).accept(0, b"x" * (HEADER.size + 17))
        header = bytearray(HEADER.pack(HEADER.size, 2, -2, 1, 24, 0, 16, 0, 0, 0, 0))
        struct.pack_into("<H", header, 14, 32)
        with self.assertRaises(ValueError):
            PreviewBands(2, 2).accept(0, header)


class BorderTests(unittest.TestCase):
    def test_small_rotated_object_and_margin(self):
        image = Image.new("RGB", (800, 1000), (235, 239, 240))
        angle = 17
        u = cos(radians(angle)), sin(radians(angle))
        v = -u[1], u[0]
        corners = [(410 + x * u[0] + y * v[0], 495 + x * u[1] + y * v[1])
                   for x, y in ((-42, -68), (42, -68), (42, 68), (-42, 68))]
        ImageDraw.Draw(image).polygon(corners, fill=(30, 40, 50))
        border = detect_document(image)
        self.assertIsNotNone(border)
        self.assertAlmostEqual(border.angle, angle, delta=1)
        self.assertLessEqual(max(abs(x - y) for p, q in zip(corners, border.corners)
                                 for x, y in zip(p, q)), 4)

        for mm in (1, 30):
            expanded, actual = expanded_border(border, image.size, (150, 150), mm)
            self.assertEqual(actual, mm)
            corrected = deskew(image, expanded)
            margin_in_pixels = mm * 150 / 25.4
            self.assertAlmostEqual(corrected.width, dist(*border.corners[:2]) + 2 * margin_in_pixels, delta=1)
            self.assertAlmostEqual(corrected.height, dist(border.corners[0], border.corners[3]) + 2 * margin_in_pixels, delta=1)
            self.assertEqual(corrected.getpixel((corrected.width // 2, corrected.height // 2)), (30, 40, 50))
            self.assertEqual(corrected.getpixel((0, 0)), (235, 239, 240))

    def test_margin_in_physical_units_and_at_scan_edge(self):
        border = DocumentBorder.from_bounds((10, 100, 170, 300))
        expanded, actual = expanded_border(border, (400, 500), (254, 127), 30)
        self.assertEqual(actual, 1)
        self.assertEqual(expanded.bounds, (0, 95, 180, 305))

    def test_noisy_rectangles(self):
        cases = (
            ((23, 30, 41), (218, 227, 233), (118, 86, 609, 422)),
            ((238, 240, 241), (63, 69, 74), (120, 90, 638, 447)),
            ((158, 159, 160), (172, 173, 174), (116, 79, 602, 415)),
            ((160, 56, 101), (40, 117, 101), (100, 107, 630, 461)),
            ((54, 59, 60), (217, 220, 223), (9, 22, 704, 482)),
        )
        for background, foreground, box in cases:
            with self.subTest(box=box):
                image = Image.new("RGB", (720, 520), background)
                draw = ImageDraw.Draw(image)
                left, top, right, bottom = box
                draw.rectangle((left, top, right - 1, bottom - 1), fill=foreground)
                for y in range(top + 24, bottom - 18, 20):
                    draw.line((left + 25, y, min(left + 185, right - 25), y), fill=(89, 96, 93), width=2)
                rng = default_rng(7)
                for x, y in zip(rng.integers(0, 720, 700), rng.integers(0, 520, 700)):
                    draw.point((int(x), int(y)), fill=(16, 22, 34))
                self.assertEqual(detect_bounds(image), box)

    def test_no_complete_border(self):
        image = Image.new("RGB", (720, 520), (110, 110, 110))
        self.assertIsNone(detect_bounds(image))
        self.assertIsNone(detect_document(image))
        draw = ImageDraw.Draw(image)
        for y in range(25, 480, 12):
            draw.line((60, y, 660, y), fill=(80, 80, 80))
        self.assertIsNone(detect_bounds(image))
        self.assertIsNone(detect_document(image))


class WindowTests(unittest.TestCase):
    def test_scan_job_menu_and_cancellation(self):
        from extra_exposure import JobCanceled
        import extra_exposure
        import preview_jobs

        review = runpy.run_path(str(PROJECT / "scripts" / "preview-review.py"))["PreviewReview"]
        root = tk.Tk()
        errors = []
        root.report_callback_exception = lambda *args: errors.append(args)
        try:
            app = review(root, lambda *args: None)
            app.image = Image.new("RGB", (1275, 1755))
            app.image.info["dpi"] = (150, 150)
            app.full_bed_preview = True
            app.selection = (400, 500, 680, 710)
            root.update()
            bar = root.nametowidget(root.cget("menu"))
            menu = bar.nametowidget(bar.entrycget(1, "menu"))
            self.assertEqual(menu.type(3), "command")
            menu.invoke(3)
            root.update()
            dialog = next(w for w in root.winfo_children() if isinstance(w, tk.Toplevel))
            self.assertTrue(dialog.title())
            dialog.destroy()

            def run_pending(plan, folder, retries, reuse_only, output, *, cancel, progress):
                progress(2, 4)
                if cancel.wait(2):
                    raise JobCanceled()
                raise RuntimeError("Cancellation test timed out.")

            def wait_for(predicate):
                deadline = time.monotonic() + 3
                while not predicate() and time.monotonic() < deadline:
                    root.update()
                    time.sleep(.01)
                self.assertTrue(predicate())

            with tempfile.TemporaryDirectory(dir=PROJECT) as scratch:
                with patch.object(preview_jobs, "ROOT", Path(scratch)), patch.object(extra_exposure, "run_job", run_pending):
                    job = preview_jobs.ScanJobDialog(app)
                    plan = job.new_plan(1200, (2, 3, 1.5, 1.4))
                    self.assertEqual(len(plan["tiles"]), 4)
                    self.assertTrue(all(tile["dpi"] == 1200 and tile["capture"] == "twain" for tile in plan["tiles"]))
                    job.edit_tiles()
                    root.update()
                    editor = next(w for w in job.window.winfo_children() if isinstance(w, tk.Toplevel))
                    widgets = editor.winfo_children()[0].winfo_children()
                    first = next(w for w in widgets if isinstance(w, preview_jobs.ttk.Entry))
                    first.delete(0, "end")
                    first.insert(0, "300")
                    apply_button = next(w for w in widgets if isinstance(w, preview_jobs.ttk.Button))
                    apply_button.invoke()
                    self.assertEqual(job.plan["tiles"][0]["dpi"], 300)
                    done = [w for w in widgets if isinstance(w, preview_jobs.ttk.Button)][-1]
                    done.invoke()
                    job.start()
                    wait_for(lambda: "2 / 4" in job.status.get())
                    job.close()
                    wait_for(lambda: job.cancel is None)
                    self.assertTrue(job.start_button.instate(["!disabled"]))
                    self.assertTrue((job.folder / "capture-plan.json").is_file())
                    job.close()
        finally:
            root.destroy()
        self.assertEqual(errors, [])

    def test_zoom_resize_open_error_and_close(self):
        review = runpy.run_path(str(PROJECT / "scripts" / "preview-review.py"))["PreviewReview"]
        with tempfile.TemporaryDirectory(dir=PROJECT) as folder:
            fixture = Path(folder) / "preview.png"
            invalid = Path(folder) / "invalid.png"
            image = Image.new("RGB", (1300, 800), (39, 49, 57))
            ImageDraw.Draw(image).rectangle((210, 140, 1089, 679), fill=(217, 224, 231))
            image.save(fixture, dpi=(150, 150))
            invalid.write_bytes(b"invalid")

            root = tk.Tk()
            errors = []
            root.report_callback_exception = lambda *args: errors.append(args)
            try:
                app = review(root)
                root.update()
                self.assertTrue(app.open_image(fixture))
                root.update()
                app.suggest()
                deadline = time.monotonic() + 3
                while app.detecting and time.monotonic() < deadline:
                    root.update()
                    time.sleep(.01)
                selection = app.selection
                self.assertIsNotNone(selection)
                self.assertLessEqual(max(abs(a - b) for a, b in zip(selection, (210, 140, 1090, 680))), 3)
                app.corrected.set(True)
                app.crop_changed()
                self.assertGreater(app.corrected_image.width, 900)
                app.margin.set("30")
                app.crop_changed()
                self.assertGreater(app.corrected_image.width, 1100)
                app.margin.set("31")
                app.crop_changed()
                self.assertEqual(app.margin.get(), "30")
                app.corrected.set(False)
                app.crop_changed()
                root.update()
                self.assertIsNone(app.corrected_image)
                for scale in (1, 4):
                    app.zoom(scale)
                    root.update()
                    self.assertEqual(app.scale, scale)
                    self.assertEqual(app.selection, selection)
                    self.assertLessEqual(app.photo.width(), app.canvas.winfo_width())
                    self.assertLessEqual(app.photo.height(), app.canvas.winfo_height())
                app.scroll("x", "moveto", .5)
                app.scroll("y", "moveto", .6)
                root.geometry("670x410")
                root.update()
                self.assertEqual(app.selection, selection)
                app.fit_image()
                root.update()
                photo = app.photo
                self.assertFalse(app.open_image(invalid))
                self.assertIs(app.photo, photo)
                self.assertEqual(app.selection, selection)
                app.begin_selection(SimpleNamespace(x=150, y=110))
                start = app.drag_start
                end = app.image_point(280, 220)
                app.end_selection(SimpleNamespace(x=280, y=220))
                root.update()
                self.assertEqual(app.selection, (*map(round, start), *map(round, end)))
                app.clear_selection()
                self.assertIsNone(app.selection)
                self.assertIsNotNone(app.pending)
            finally:
                root.destroy()
            self.assertIsNone(app.pending)
            self.assertEqual(errors, [])

            for _ in range(3):
                reopened = tk.Tk()
                try:
                    review(reopened)
                    reopened.update()
                finally:
                    reopened.destroy()
