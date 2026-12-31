"""Review an existing scan preview without loading Epson or TWAIN components."""

import math
from datetime import datetime
from pathlib import Path
from queue import Empty, SimpleQueue
import sys
from threading import Thread
import tkinter as tk
from tkinter import filedialog, messagebox, ttk
from uuid import uuid4

from PIL import Image, ImageOps, ImageTk
from preview_bounds import DocumentBorder, deskew, detect_document, expanded_border, image_dpi
from preview_stream import BandedCapture, MAX_PIXELS, PreviewBands
from scan_tiff import BUNDLED, ROOT as SCAN_OUTPUT, SCRIPT_DIR


SCALES = (0.125, 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4)
CAPTURE_EXE = (SCRIPT_DIR if BUNDLED else SCAN_OUTPUT) / "CaptureV550.exe"
PREVIEW_DPI = (75, 150, 300, 600)
UI_ASSETS = SCRIPT_DIR / "preview-icons" if BUNDLED else SCRIPT_DIR.parent / "assets"


def load_preview(path):
    with Image.open(path) as source:
        if source.width * source.height > MAX_PIXELS:
            raise ValueError("预览图超过 3600 万像素，请选用较小的图像。")
        if getattr(source, "n_frames", 1) != 1:
            raise ValueError("请选择单页预览图像。")
        dpi = image_dpi(source)
        orientation = source.getexif().get(274, 1)
        image = ImageOps.exif_transpose(source).convert("RGB")
        if dpi and orientation in (5, 6, 7, 8):
            image.info["dpi"] = dpi[::-1]
        return image


class PreviewReview:
    def __init__(self, window, capture_factory=None):
        self.window = window
        self.capture_factory = capture_factory
        self.capture = None
        self.bands = None
        self.poll = None
        self.previous = None
        self.cancel_requested = False
        self.close_requested = False
        self.capture_error = ""
        self.last_capture = None
        self.image = None
        self.full_bed_preview = False
        self.initial_scan_job = None
        self.selection = None
        self.border = None
        self.margin = tk.StringVar(value="3")
        self.valid_margin = 3.0
        self.corrected = tk.BooleanVar(value=False)
        self.corrected_image = None
        self.rotation = 0
        self.view_image = None
        self.view_key = None
        self.drag_start = None
        self.fit = True
        self.scale = 1.0
        self.origin = (0, 0)
        self.photo = None
        self.pending = None
        self.render_key = None
        self.frame_revision = 0
        self.detecting = False
        self.selection_revision = 0
        self.status = tk.StringVar(value="打开一张预览图像。")
        self.zoom_label = tk.StringVar(value="")

        window.title("MISAKA Scan - 预览")
        window.geometry("940x660")
        window.minsize(610, 490)
        window.columnconfigure(1, weight=1)
        window.rowconfigure(1, weight=1)
        style = ttk.Style(window)
        style.configure("Preview.TLabel", foreground="#202428")
        self.icons = {key: tk.PhotoImage(master=window, file=str(UI_ASSETS / (key + ".png")))
                      for key in ("progressive", "extra-exposure", "multi-exposure")}
        if capture_factory:
            controls = ttk.Frame(window, padding=(12, 8, 12, 0))
            controls.grid(row=0, column=0, columnspan=2, sticky="ew")
            ttk.Label(controls, text="预扫描分辨率", style="Preview.TLabel").pack(side="left", padx=(0, 6))
            self.quality = ttk.Combobox(controls, values=[f"{dpi} DPI" for dpi in PREVIEW_DPI],
                                        state="readonly", width=11)
            self.quality.current(0)
            self.quality.pack(side="left", padx=(0, 8))
            self.scan_button = ttk.Button(controls, text="预扫描", image=self.icons["progressive"],
                                          compound="left", command=self.begin_capture)
            self.scan_button.pack(side="left", padx=(0, 6))
            self.cancel_button = ttk.Button(controls, text="取消", command=self.cancel_capture, state="disabled")
            self.cancel_button.pack(side="left")
            self.progress = ttk.Progressbar(controls, mode="indeterminate", length=100)
            window.protocol("WM_DELETE_WINDOW", self.request_close)
        toolbar = ttk.Frame(window, padding=(12, 8))
        toolbar.grid(row=1, column=0, sticky="ns")
        zoom_tools = ttk.LabelFrame(toolbar, text="缩放", padding=4)
        zoom_tools.pack(fill="x", pady=(0, 5))
        select_tools = ttk.LabelFrame(toolbar, text="选框", padding=4)
        select_tools.pack(fill="x", pady=(0, 5))
        self.actions = []
        for parent, title, action, row, col, span in (
            (zoom_tools, "适合窗口", self.fit_image, 0, 0, 1),
            (zoom_tools, "原尺寸", lambda: self.zoom(1), 0, 1, 1),
            (zoom_tools, "缩小", lambda: self.step_zoom(-1), 1, 0, 1),
            (zoom_tools, "放大", lambda: self.step_zoom(1), 1, 1, 1),
            (select_tools, "查找边框", self.suggest, 0, 0, 1),
            (select_tools, "清除边框", self.clear_selection, 0, 1, 1),
            (select_tools, "全选", self.select_full_image, 1, 0, 2),
            (select_tools, "向左旋转", lambda: self.rotate(-1), 4, 0, 1),
            (select_tools, "向右旋转", lambda: self.rotate(1), 4, 1, 1),
        ):
            button = ttk.Button(parent, text=title, command=action, width=8, state="disabled")
            button.grid(row=row, column=col, columnspan=span, sticky="ew", padx=1, pady=1)
            self.actions.append(button)
        ttk.Label(select_tools, text="留边（mm）").grid(row=2, column=0, sticky="w")
        self.margin_box = ttk.Spinbox(select_tools, from_=0.5, to=30.0, increment=0.5, width=5,
                                      textvariable=self.margin, command=self.crop_changed)
        self.margin_box.grid(row=2, column=1, sticky="w")
        self.margin_box.bind("<Return>", self.crop_changed)
        self.margin_box.bind("<FocusOut>", self.crop_changed)
        self.corrected_button = ttk.Checkbutton(select_tools, text="预览旋转校正", variable=self.corrected,
                                                command=self.crop_changed)
        self.corrected_button.grid(row=3, column=0, columnspan=2, sticky="w", pady=2)
        if capture_factory:
            capture_tools = ttk.LabelFrame(toolbar, text="扫描", padding=4)
            capture_tools.pack(fill="x", pady=(0, 5))
            self.extra_button = ttk.Button(capture_tools, text="Extra-Exposure…",
                                           image=self.icons["extra-exposure"], compound="left",
                                           command=lambda: self.open_scan_job("extra"))
            self.extra_button.pack(fill="x", pady=1)
            ttk.Button(capture_tools, text="Multi-Exposure…", image=self.icons["multi-exposure"],
                       compound="left", command=self.exposure_capability).pack(fill="x", pady=1)
        self.open_button = ttk.Button(toolbar, text="打开图像…", command=self.open_dialog)
        self.open_button.pack(fill="x", pady=2)
        self.export_button = ttk.Button(toolbar, text="导出预览 PNG…", command=self.export_preview,
                                        state="disabled")
        self.export_button.pack(fill="x", pady=2)
        self.actions.append(self.export_button)
        self.update_crop_controls()

        viewer = ttk.Frame(window)
        viewer.grid(row=1, column=1, padx=(0, 8), pady=8, sticky="nsew")
        viewer.columnconfigure(0, weight=1)
        viewer.rowconfigure(0, weight=1)
        self.canvas = tk.Canvas(viewer, background="#ffffff", highlightbackground="#d1d5d8",
                                highlightcolor="#256b9a", highlightthickness=1)
        self.canvas.grid(sticky="nsew")
        for axis in ("x", "y"):
            scrollbar = ttk.Scrollbar(viewer, orient="horizontal" if axis == "x" else "vertical",
                                      command=lambda *args, axis=axis: self.scroll(axis, *args))
            scrollbar.grid(row=int(axis == "x"), column=int(axis == "y"),
                           sticky="ew" if axis == "x" else "ns")
            self.canvas.configure({axis + "scrollcommand": scrollbar.set})
        footer = ttk.Frame(window, padding=(12, 6))
        footer.grid(row=2, column=0, columnspan=2, sticky="ew")
        footer.columnconfigure(0, weight=1)
        ttk.Label(footer, textvariable=self.status).grid(row=0, column=0, sticky="w")
        ttk.Label(footer, textvariable=self.zoom_label).grid(row=0, column=1, sticky="e", padx=(8, 0))

        self.canvas.bind("<Configure>", self.resized)
        self.canvas.bind("<MouseWheel>", self.wheel)
        self.canvas.bind("<ButtonPress-1>", self.begin_selection)
        self.canvas.bind("<B1-Motion>", self.update_selection)
        self.canvas.bind("<ButtonRelease-1>", self.end_selection)
        window.bind("<Control-o>", lambda _: self.open_dialog())
        window.bind("<Control-plus>", lambda _: self.step_zoom(1))
        window.bind("<Control-equal>", lambda _: self.step_zoom(1))
        window.bind("<Control-minus>", lambda _: self.step_zoom(-1))
        window.bind("<Control-0>", lambda _: self.fit_image())
        window.bind("<Control-1>", lambda _: self.zoom(1))
        window.bind("<Escape>", lambda _: self.clear_selection())
        window.bind("<Destroy>", self.on_destroy)
        self.open_button.focus_set()
        if capture_factory:
            from preview_jobs import add_capture_menu
            add_capture_menu(self)
            self.scan_button.focus_set()
        window.update_idletasks()
        window.minsize(max(610, toolbar.winfo_reqwidth() + 350),
                       max(490, toolbar.winfo_reqheight() + 87))

    def exposure_capability(self):
        messagebox.showinfo("Multi-Exposure",
                            "当前版本尚未验证 V550 的采集曝光控制。可继续使用普通预扫描。",
                            parent=self.window)

    def select_full_image(self):
        if self.image and not self.capture:
            self.selection = (0, 0, *self.image.size)
            self.border = None
            self.update_crop_controls()
            self.crop_changed()

    def rotate(self, step):
        if self.image and not self.capture:
            self.rotation = (self.rotation + step) % 4
            self.fit_image()

    def displayed_image(self):
        original = self.corrected_image or self.image
        key = original, self.rotation
        if self.view_key is None or self.view_key[0] is not original or self.view_key[1] != self.rotation:
            self.view_key = key
            self.view_image = original.transpose((None, Image.Transpose.ROTATE_270, Image.Transpose.ROTATE_180,
                                                  Image.Transpose.ROTATE_90)[self.rotation]) if self.rotation else original
        return self.view_image

    def export_preview(self):
        if not self.image or self.capture:
            return
        path = filedialog.asksaveasfilename(parent=self.window, defaultextension=".png",
                                          filetypes=[("PNG", "*.png")])
        if not path:
            return
        image = self.displayed_image()
        dpi = image_dpi(self.corrected_image or self.image)
        if dpi and self.rotation % 2:
            dpi = dpi[::-1]
        try:
            image.save(path, "PNG", **({"dpi": dpi} if dpi else {}))
        except OSError as error:
            messagebox.showerror("无法导出 PNG", str(error), parent=self.window)
            return
        self.status.set(f"已导出预览：{Path(path).name}")

    def open_dialog(self):
        if self.capture:
            return
        path = filedialog.askopenfilename(
            parent=self.window, title="打开预览图像",
            filetypes=[("预览图像", "*.tif *.tiff *.png *.jpg *.jpeg *.bmp"), ("所有文件", "*.*")],
        )
        if path:
            self.open_image(path)

    def open_image(self, path):
        if self.capture:
            return False
        try:
            image = load_preview(path)
        except ValueError as error:
            self.status.set(str(error))
            return False
        except (OSError, Image.DecompressionBombError):
            self.status.set("无法读取预览图像。请选择可打开的单页图像。")
            return False
        self.image = image
        self.rotation = 0
        self.full_bed_preview = False
        self.window.title(f"{Path(path).name} - MISAKA Scan")
        self.selection = self.drag_start = None
        self.border = self.corrected_image = None
        self.corrected.set(False)
        self.update_crop_controls()
        for button in self.actions:
            button.state(["!disabled"])
        self.fit_image()
        self.show_status()
        return True

    def begin_capture(self):
        if self.capture or not self.capture_factory:
            return
        dpi = PREVIEW_DPI[self.quality.current()]
        target = SCAN_OUTPUT / ("preview-" + datetime.now().strftime("%Y%m%d-%H%M%S")
                                + "-" + uuid4().hex[:8] + ".bmp")
        try:
            self.capture = self.capture_factory(CAPTURE_EXE, dpi, target)
        except OSError:
            self.status.set("无法启动预扫描。请确认项目内已构建采集模块。")
            return
        self.previous = (self.image, self.selection, self.window.title(), self.fit, self.scale,
                         self.canvas.xview()[0], self.canvas.yview()[0], self.border,
                         self.corrected.get(), self.corrected_image, self.full_bed_preview, self.rotation)
        self.selection = self.border = self.corrected_image = None
        self.selection_revision += 1
        self.corrected.set(False)
        self.update_crop_controls()
        self.drag_start = None
        self.bands = None
        self.last_capture = None
        self.cancel_requested = self.close_requested = False
        self.capture_error = ""
        self.open_button.state(["disabled"])
        self.scan_button.state(["disabled"])
        self.quality.state(["disabled"])
        self.cancel_button.state(["!disabled"])
        for button in self.actions:
            button.state(["disabled"])
        self.progress.pack(side="left", padx=(12, 0))
        self.progress.configure(mode="indeterminate", value=0)
        self.progress.start(12)
        self.status.set("正在连接 V550…")
        self.poll = self.window.after(35, self.poll_capture)

    def cancel_capture(self):
        if self.capture and not self.cancel_requested:
            self.cancel_requested = True
            self.capture.cancel()
            self.cancel_button.state(["disabled"])
            self.status.set("正在取消预扫描…")

    def request_close(self):
        if self.capture:
            self.close_requested = True
            self.cancel_capture()
        else:
            self.window.destroy()

    def poll_capture(self):
        self.poll = None
        for _ in range(32):
            try:
                event = self.capture.events.get_nowait()
            except Empty:
                break
            kind = event["kind"]
            if kind == "exit":
                self.finish_capture(event)
                return
            if kind == "complete":
                self.last_capture = event
                continue
            if self.cancel_requested:
                continue
            try:
                if kind == "start":
                    geometry = event["geometry"]
                    self.rotation = 0
                    self.bands = PreviewBands(geometry["width"], geometry["height"])
                    self.image, self.selection = self.bands.image, None
                    self.image.info["dpi"] = (geometry["dpi_x"], geometry["dpi_y"])
                    self.progress.stop()
                    self.progress.configure(mode="determinate", maximum=self.image.height, value=0)
                    self.fit_image()
                    self.status.set("正在准备预扫描…")
                if kind == "data" and self.bands.accept(event["offset"], event["bytes"]):
                    self.frame_revision += 1
                    self.progress.configure(value=self.bands.rows)
                    self.status.set(f"已收到 {self.bands.rows} / {self.image.height} 行")
                    self.schedule()
            except (AttributeError, KeyError, ValueError) as error:
                self.capture_error = str(error)
                self.cancel_capture()
        self.poll = self.window.after(35, self.poll_capture)

    def finish_capture(self, event):
        self.capture = None
        self.progress.stop()
        self.progress.pack_forget()
        self.open_button.state(["!disabled"])
        self.scan_button.state(["!disabled"])
        self.quality.state(["!disabled"])
        self.cancel_button.state(["disabled"])
        restored = event["code"] == 0 and self.last_capture and self.bands and self.bands.rows == self.image.height
        if restored:
            self.full_bed_preview = True
            self.window.title("MISAKA Scan - 预览")
            self.status.set(f"预扫描完成，已收到 {self.bands.rows} 行。拖动鼠标可绘制边框。")
        else:
            (self.image, self.selection, title, self.fit, self.scale, x, y,
             self.border, corrected, self.corrected_image, self.full_bed_preview, self.rotation) = self.previous
            self.corrected.set(corrected)
            self.window.title(title)
            if self.image:
                self.layout()
                self.canvas.xview_moveto(x)
                self.canvas.yview_moveto(y)
            else:
                self.canvas.delete("preview")
                self.canvas.delete("selection")
                self.render_key = None
                self.canvas.configure(scrollregion=(0, 0, 0, 0))
                self.photo = None
                self.zoom_label.set("")
            error = (event.get("error") or "").partition(":")[0]
            if self.capture_error:
                self.status.set(self.capture_error)
            elif event["code"] == 2:
                self.status.set("已取消预扫描。")
            elif error in ("0x80210006", "0x8021000D"):
                self.status.set("另一个程序正在使用 V550。请退出该程序后重试。")
            else:
                self.status.set("预扫描失败。请确认 V550 已开机并连接，然后重试。")
        self.bands = None
        self.previous = None
        self.update_crop_controls()
        if self.image:
            for button in self.actions:
                button.state(["!disabled"])
        if self.close_requested:
            self.window.destroy()

    def show_status(self):
        if not self.image:
            return
        width, height = self.image.size
        if self.border:
            _, margin = self.crop_geometry()
            detail = f"边框倾斜 {self.border.angle:+.2f}°"
            if image_dpi(self.image):
                detail += f"   留边 {margin:.1f} mm"
                if margin + .05 < self.valid_margin:
                    detail += "（受扫描范围限制）"
            else:
                detail += "   图像缺少 DPI"
            if self.selection:
                left, top, right, bottom = self.selection
                w_px, h_px = max(0, right - left), max(0, bottom - top)
                est_mib = (w_px * h_px * 3) / (1024 * 1024)
                detail += f"   {w_px} × {h_px} px (约 {est_mib:.2f} MiB)"
            self.status.set(detail)
        elif self.selection:
            left, top, right, bottom = self.selection
            w_px, h_px = right - left, bottom - top
            est_mib = (w_px * h_px * 3) / (1024 * 1024)
            self.status.set(f"选框 ({left}, {top})   {w_px} × {h_px} 像素 (约 {est_mib:.2f} MiB)")
        else:
            self.status.set(f"{width} × {height} 像素   拖动鼠标可绘制边框")

    def suggest(self):
        if not self.image or self.capture or self.detecting:
            return
        image, revision = self.image, self.selection_revision
        result = SimpleQueue()
        self.detecting = True
        self.status.set("正在查找边框…")

        def detect():
            try:
                result.put(detect_document(image))
            except (OSError, ValueError, MemoryError):
                result.put(None)

        def finish():
            try:
                border = result.get_nowait()
            except Empty:
                self.window.after(25, finish)
                return
            self.detecting = False
            if self.capture or self.image is not image or self.selection_revision != revision:
                return
            if border is None:
                self.status.set("未找到可靠的边框。可拖动鼠标手动选取。")
                return
            self.border = border
            self.selection = border.bounds
            self.update_crop_controls()
            self.crop_changed()

        Thread(target=detect, daemon=True).start()
        self.window.after(25, finish)

    def clear_selection(self):
        if self.capture:
            return
        self.selection = self.drag_start = None
        self.selection_revision += 1
        self.border = None
        self.corrected.set(False)
        self.update_crop_controls()
        self.crop_changed()

    @property
    def margin_value(self):
        return float(self.margin.get())

    def crop_geometry(self):
        border = self.border or DocumentBorder.from_bounds(self.selection)
        return expanded_border(border, self.image.size, image_dpi(self.image), self.valid_margin)

    def update_crop_controls(self):
        available = bool(self.selection) and not self.capture
        self.corrected_button.state(["!disabled" if available else "disabled"])
        self.margin_box.state(["!disabled" if available and image_dpi(self.image) else "disabled"])

    def crop_changed(self, _=None):
        was_corrected = self.corrected_image is not None
        if self.capture:
            return
        try:
            value = self.margin_value
            if not 0.5 <= value <= 30.0:
                raise ValueError
        except ValueError:
            self.margin.set(f"{self.valid_margin:g}")
            value = self.valid_margin
            invalid = True
        else:
            invalid = False
        self.valid_margin = value
        self.corrected_image = None
        if self.selection and self.corrected.get():
            try:
                self.corrected_image = deskew(self.image, self.crop_geometry()[0])
            except ValueError as error:
                self.corrected.set(False)
                self.status.set(str(error))
                self.fit_image()
                return
        if was_corrected != (self.corrected_image is not None) or self.corrected_image is not None:
            self.fit_image()
        self.show_status()
        if invalid:
            self.status.set("请输入 0.5 到 30 mm 的留边。")
        self.schedule()

    def resized(self, _):
        if self.image:
            self.layout()

    def fit_image(self):
        if self.image:
            self.fit = True
            self.layout()

    def step_zoom(self, step, anchor=None):
        if not self.image:
            return
        if step > 0:
            scale = next((x for x in SCALES if x > self.scale + 0.001), SCALES[-1])
        else:
            scale = next((x for x in reversed(SCALES) if x < self.scale - 0.001),
                         min(self.scale, SCALES[0]))
        self.zoom(scale, anchor)

    def zoom(self, scale, anchor=None):
        if not self.image:
            return
        if anchor is None:
            anchor = (self.canvas.winfo_width() / 2, self.canvas.winfo_height() / 2)
        point = self.image_point(*anchor)
        self.fit = False
        self.scale = scale
        self.layout(point, anchor)

    def layout(self, point=None, anchor=None):
        image = self.displayed_image()
        view_width = self.canvas.winfo_width()
        view_height = self.canvas.winfo_height()
        if self.fit:
            self.scale = min(1.0, view_width / image.width, view_height / image.height)
        width = image.width * self.scale
        height = image.height * self.scale
        self.origin = (max(0, (view_width - width) / 2), max(0, (view_height - height) / 2))
        world_w, world_h = max(width, view_width), max(height, view_height)
        self.canvas.configure(scrollregion=(0, 0, world_w, world_h))
        if self.fit:
            self.canvas.xview_moveto(0)
            self.canvas.yview_moveto(0)
        elif point is not None:
            self.canvas.xview_moveto((self.origin[0] + point[0] * self.scale - anchor[0]) / world_w)
            self.canvas.yview_moveto((self.origin[1] + point[1] * self.scale - anchor[1]) / world_h)
        self.zoom_label.set(f"{self.scale:.0%}" if self.scale >= .01 else f"{self.scale:.1%}")
        self.schedule()

    def scroll(self, axis, *args):
        getattr(self.canvas, axis + "view")(*args)
        self.schedule()

    def wheel(self, event):
        direction = 1 if event.delta > 0 else -1
        if event.state & 0x0004:
            self.step_zoom(direction, (event.x, event.y))
        else:
            self.scroll("x" if event.state & 1 else "y", "scroll", -direction * 3, "units")
        return "break"

    def image_point(self, x, y):
        image = self.displayed_image()
        left, top = self.origin
        return (
            min(image.width, max(0, (self.canvas.canvasx(x) - left) / self.scale)),
            min(image.height, max(0, (self.canvas.canvasy(y) - top) / self.scale)),
        )

    def original_point(self, x, y):
        w, h = self.image.size
        return ((x, y), (y, h-x), (w-x, h-y), (w-y, x))[self.rotation]

    def rotated_point(self, x, y):
        w, h = self.image.size
        return ((x, y), (h-y, x), (w-x, h-y), (y, w-x))[self.rotation]

    def begin_selection(self, event):
        if self.image and not self.capture and self.corrected_image is None:
            self.drag_start = self.original_point(*self.image_point(event.x, event.y))

    def update_selection(self, event):
        if self.drag_start is not None:
            x, y = self.original_point(*self.image_point(event.x, event.y))
            ox, oy = self.drag_start
            box = (round(min(x, ox)), round(min(y, oy)), round(max(x, ox)), round(max(y, oy)))
            if box[0] < box[2] and box[1] < box[3]:
                self.selection_revision += 1
                self.selection = box
                self.border = None
                self.update_crop_controls()
                self.show_status()
                self.schedule()

    def end_selection(self, event):
        self.update_selection(event)
        self.drag_start = None
        if self.initial_scan_job and self.full_bed_preview and self.selection:
            mode, self.initial_scan_job = self.initial_scan_job, None
            self.open_scan_job(mode)

    def schedule(self):
        if self.pending is None:
            self.pending = self.window.after_idle(self.draw)

    def on_destroy(self, event):
        if event.widget is self.window:
            if self.pending is not None:
                self.window.after_cancel(self.pending)
                self.pending = None
            if self.poll is not None:
                self.window.after_cancel(self.poll)
                self.poll = None
            if self.capture:
                self.capture.cancel()

    def draw(self):
        self.pending = None
        if not self.image:
            return
        image = self.displayed_image()
        self.canvas.delete("selection")
        left, top = self.origin
        scale = self.scale
        view_x = self.canvas.canvasx(0)
        view_y = self.canvas.canvasy(0)
        x = max(left, view_x)
        y = max(top, view_y)
        w = math.floor(min(left + image.width * scale, view_x + self.canvas.winfo_width()) - x)
        h = math.floor(min(top + image.height * scale, view_y + self.canvas.winfo_height()) - y)
        render_key = id(image), self.frame_revision, x, y, w, h, left, top, scale
        if render_key != self.render_key:
            self.render_key = render_key
            self.canvas.delete("preview")
        if not self.canvas.find_withtag("preview") and w > 0 and h > 0:
            source = ((x - left) / scale, (y - top) / scale,
                      min(image.width, (x + w - left) / scale),
                      min(image.height, (y + h - top) / scale))
            tile = image.resize((w, h), Image.Resampling.BILINEAR, box=source)
            self.photo = ImageTk.PhotoImage(tile)
            self.canvas.create_image(x, y, anchor="nw", image=self.photo, tags="preview")
        if self.selection and self.corrected_image is None:
            frame, _ = self.crop_geometry()
            points = [(left + x * scale, top + y * scale)
                      for x, y in (self.rotated_point(*point) for point in frame.corners)]
            for color, thickness in (("#172028", 4), ("#77d7ff", 2)):
                self.canvas.create_polygon(points, fill="", outline=color, width=thickness, tags="selection")
            if self.border and image_dpi(self.image):
                edges = [(left + x * scale, top + y * scale)
                         for x, y in (self.rotated_point(*point) for point in self.border.corners)]
                self.canvas.create_polygon(edges, fill="", outline="#e9eeef", dash=(4, 3), tags="selection")


if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser()
    parser.add_argument("--wia", action="store_true", help="Enable live capture on the connected V550.")
    parser.add_argument("--auto-preview", action="store_true")
    parser.add_argument("--scan-job", choices=("extra", "single"))
    parser.add_argument("image", nargs="?")
    args = parser.parse_args()
    root = tk.Tk()
    preview = PreviewReview(root, BandedCapture if args.wia else None)
    if args.scan_job and args.wia:
        name = "Extra-Exposure 分块扫描" if args.scan_job == "extra" else "扩展单次扫描（实验功能）"
        preview.window.title(f"Misaka Scan - {name}")
        preview.status.set("请先预扫描，再在图像上拖动鼠标选择扫描区域。")
        preview.initial_scan_job = args.scan_job
    if args.image:
        preview.open_image(args.image)
    if args.wia and args.auto_preview:
        root.after_idle(preview.begin_capture)
    root.mainloop()
