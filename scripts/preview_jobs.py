"""Experimental capture and Extra-Exposure controls for the existing preview prototype."""

from datetime import datetime
import json
from pathlib import Path
from queue import Empty, Queue
from threading import Event, Thread
import tkinter as tk
from tkinter import filedialog, ttk
from uuid import uuid4

from preview_bounds import image_dpi
from scan_tiff import ROOT, publish_scan


def preview_area_inches(review):
    dpi = image_dpi(review.image) if review.image else None
    if not dpi or not review.selection or not review.full_bed_preview:
        raise ValueError("请先扫描全幅预览并选择区域。")
    frame, _ = review.crop_geometry()
    left, top, right, bottom = frame.bounds
    return left / dpi[0], top / dpi[1], (right - left) / dpi[0], (bottom - top) / dpi[1]


class ScanJobDialog:
    def __init__(self, review, experimental=False, folder=None):
        self.review, self.experimental, self.folder = review, experimental, folder
        self.plan = json.loads((folder / "capture-plan.json").read_text(encoding="utf8")) if folder else None
        if self.plan is not None and (not isinstance(self.plan, dict) or not isinstance(self.plan.get("tiles"), list)):
            raise ValueError("任务文件缺少扫描图块。")
        self.window = tk.Toplevel(review.window)
        self.window.title("扩展单次扫描（实验功能）" if experimental else "Extra-Exposure")
        self.window.transient(review.window)
        self.window.protocol("WM_DELETE_WINDOW", self.close)
        self.window.bind("<Escape>", lambda _: self.close())
        self.window.columnconfigure(0, weight=1)
        self.window.resizable(True, False)
        self.events = Queue()
        self.cancel = None
        self.pending = None
        self.close_owner = False
        self.form = ttk.Frame(self.window, padding=14)
        self.form.grid(sticky="ew")
        self.form.columnconfigure(1, weight=1)
        self.options = []
        self.settings = []
        self.status = tk.StringVar(value="")
        self.dpi = tk.StringVar(value="2400" if experimental else "600")
        self.rows = tk.StringVar(value="2")
        self.cols = tk.StringVar(value="2")
        self.overlap = tk.StringVar(value="5")
        self.output_dpi = tk.StringVar(value="600")
        self.blend = tk.StringVar(value="线性融合")
        self.retry = tk.StringVar()
        self.allow_bed = tk.BooleanVar(value=False)
        self.prefer_twain = tk.BooleanVar(value=False)
        self.offsets = tk.StringVar()
        self.estimate = tk.StringVar()
        if folder:
            self.status.set(f"已打开任务，包含 {len(self.plan['tiles'])} 块。")
            self.field("重扫块编号（可选）", self.retry)
            self.retry_box = self.options[-1]
            self.field("手动偏移（块号:X:Y）", self.offsets)
            self.offsets.set(" ".join(f"{k}:{v[0]}:{v[1]}" for k, v in self.plan.get("offsets", {}).items()))
            self.allow_bed.set(not self.plan.get("strict", True))
            fallback = ttk.Checkbutton(self.form, text="允许低纹理区域按扫描台坐标拼接", variable=self.allow_bed)
            fallback.grid(row=3, column=0, columnspan=2, sticky="w", pady=3)
            self.options.append(fallback)
        else:
            self.retry_box = None
            self.field("采集分辨率（DPI）", self.dpi, ("300", "600", "1200", "2400"))
            if not experimental:
                self.field("输出分辨率（DPI）", self.output_dpi, ("300", "600", "1200", "2400"))
                self.field("网格行数", self.rows)
                self.field("网格列数", self.cols)
                self.field("重叠宽度（mm）", self.overlap)
                self.field("融合方式", self.blend, ("线性融合", "按块中心", "优先高 DPI"))
                self.settings.extend(self.options)
                fallback = ttk.Checkbutton(self.form, text="允许低纹理区域按扫描台坐标拼接", variable=self.allow_bed)
                fallback.grid(row=6, column=0, columnspan=2, sticky="w", pady=3)
                self.options.append(fallback)
                twain_opt = ttk.Checkbutton(self.form, text="<= 600 DPI 时优先使用 TWAIN 采集", variable=self.prefer_twain)
                twain_opt.grid(row=7, column=0, columnspan=2, sticky="w", pady=3)
                self.options.append(twain_opt)
            else:
                self.status.set("反射扫描，24 位 RGB。实验功能支持最大 4 × 5 英寸。")
                self.dpi.trace_add("write", lambda *_: self.update_estimate())
                self.update_estimate()
                ttk.Label(self.form, textvariable=self.estimate).grid(row=8, column=0, columnspan=2, sticky="w")
        self.progress = ttk.Progressbar(self.form, mode="determinate", length=230)
        self.progress.grid(row=9, column=0, columnspan=2, sticky="ew", pady=(9, 3))
        ttk.Label(self.form, textvariable=self.status, wraplength=330).grid(row=10, column=0, columnspan=2, sticky="w")
        footer = ttk.Frame(self.form)
        footer.grid(row=11, column=0, columnspan=2, sticky="e", pady=(12, 0))
        self.cancel_button = ttk.Button(footer, text="关闭", command=self.close)
        self.cancel_button.pack(side="left", padx=(0, 8))
        if not experimental:
            self.tile_button = ttk.Button(footer, text="逐块设置…", command=self.edit_tiles)
            self.tile_button.pack(side="left", padx=(0, 8))
        self.start_button = ttk.Button(footer, text="继续任务" if folder else "开始扫描", command=self.start)
        self.start_button.pack(side="left")
        self.window.grab_set()
        self.start_button.focus_set()

    def field(self, text, var, values=None):
        row = len(self.options)
        ttk.Label(self.form, text=text).grid(row=row, column=0, sticky="w", padx=(0, 12), pady=3)
        control = (ttk.Entry(self.form, textvariable=var) if values is None else
                   ttk.Combobox(self.form, textvariable=var, values=values, state="readonly"))
        control.grid(row=row, column=1, sticky="ew", pady=3)
        self.options.append(control)

    def update_estimate(self):
        try:
            _, _, width, height = preview_area_inches(self.review)
            dpi = int(self.dpi.get())
        except ValueError:
            self.estimate.set("")
            return
        w, h = round(width * dpi), round(height * dpi)
        self.estimate.set(f"预计 {w} × {h}，未压缩约 {w * h * 3 / (1024 ** 2):.1f} MiB")

    def new_plan(self, dpi, area):
        from extra_exposure import planned_grid
        rows, cols, mm = int(self.rows.get()), int(self.cols.get()), float(self.overlap.get())
        if not 1 <= rows <= 8 or not 1 <= cols <= 8 or rows * cols < 2 or not 0.5 <= mm <= 30:
            raise ValueError("请使用 1–8 行、1–8 列，至少分两块。重叠范围为 0.5–30 mm。")
        x, y, w, h = (round(value * dpi) for value in area)
        shared = round(mm * dpi / 25.4)
        if (cols > 1 and w <= shared * cols) or (rows > 1 and h <= shared * rows):
            raise ValueError("选区太小，请减少块数或重叠宽度。")
        limit = ((w - shared + cols - 1) // cols + shared if cols > 1 else w,
                 (h - shared + rows - 1) // rows + shared if rows > 1 else h)
        capture_mode = "twain" if (dpi > 600 or self.prefer_twain.get()) else "wia"
        plan = planned_grid(dpi, (x, y, w, h), limit, (shared if cols > 1 else 0, shared if rows > 1 else 0),
                            output_dpi=int(self.output_dpi.get()), capture_mode=capture_mode)
        if len(plan["tiles"]) != rows * cols:
            raise ValueError("选区无法按指定网格分块。请调整行数、列数或重叠宽度。")
        plan["blend"] = {"线性融合": "linear", "按块中心": "midpoint", "优先高 DPI": "higher-dpi"}[self.blend.get()]
        plan["strict"] = not self.allow_bed.get()
        return plan

    def edit_tiles(self):
        from extra_exposure import geometry
        try:
            if self.plan is None:
                self.plan = self.new_plan(int(self.dpi.get()), preview_area_inches(self.review))
                for control in self.settings:
                    control.state(["disabled"])
        except (ValueError, TypeError) as error:
            self.status.set(str(error))
            return
        editor = tk.Toplevel(self.window)
        editor.title("逐块扫描设置")
        editor.transient(self.window)
        editor.columnconfigure(0, weight=1)
        editor.rowconfigure(0, weight=1)
        container = ttk.Frame(editor, padding=12)
        container.grid(sticky="nsew")
        columns = ("dpi", "x", "y", "width", "height")
        table = ttk.Treeview(container, columns=columns, show="tree headings", height=7, selectmode="browse")
        table.column("#0", width=46, stretch=False)
        table.heading("#0", text="块")
        for column, title in zip(columns, ("DPI", "左", "上", "宽", "高")):
            table.heading(column, text=title)
            table.column(column, width=62, anchor="e")
        table.grid(row=0, column=0, columnspan=5, sticky="nsew")
        scrollbar = ttk.Scrollbar(container, orient="vertical", command=table.yview)
        scrollbar.grid(row=0, column=5, sticky="ns")
        table.configure(yscrollcommand=scrollbar.set)
        values = [tk.StringVar() for _ in columns]
        message = tk.StringVar(value="区域坐标以本块采集 DPI 的像素为单位。")
        ttk.Label(container, textvariable=message, wraplength=350).grid(row=1, column=0, columnspan=5, sticky="w", pady=9)
        for index, (title, value) in enumerate(zip(("DPI", "左", "上", "宽", "高"), values)):
            ttk.Label(container, text=title).grid(row=2, column=index, sticky="w")
            ttk.Entry(container, width=9, textvariable=value).grid(row=3, column=index, sticky="ew", padx=(0, 5))
        tiles = self.plan["tiles"]
        for index, tile in enumerate(tiles, 1):
            table.insert("", "end", iid=str(index), text=index, values=[tile[key] for key in columns])

        def load_row(_=None):
            if table.selection():
                for field, value in zip(values, table.item(table.selection()[0], "values")):
                    field.set(value)

        def apply_row():
            if not table.selection():
                return
            index = int(table.selection()[0])
            try:
                tile = dict(zip(columns, (int(field.get()) for field in values)))
                tile["capture"] = "twain" if tile["dpi"] > 600 else "wia"
                geometry(tile, tile["capture"])
            except ValueError:
                message.set("请输入有效的像素区域和 50–2400 DPI。")
                return
            if tile != tiles[index - 1]:
                tiles[index - 1] = tile
                table.item(str(index), values=[tile[key] for key in columns])
                message.set(f"第 {index} 块的设置已更新。")

        def close_editor():
            editor.destroy()
            self.window.grab_set()

        ttk.Button(container, text="应用到此块", command=apply_row).grid(row=4, column=0, columnspan=2, sticky="w", pady=(9, 0))
        if self.folder is None:
            def reset_plan():
                self.plan = None
                for control in self.settings:
                    control.state(["!disabled"])
                close_editor()

            ttk.Button(container, text="重设网格", command=reset_plan).grid(row=4, column=2, columnspan=2, padx=5, pady=(9, 0))
        ttk.Button(container, text="完成", command=close_editor).grid(row=4, column=4, sticky="e", pady=(9, 0))
        table.bind("<<TreeviewSelect>>", load_row)
        table.selection_set("1")
        load_row()
        editor.protocol("WM_DELETE_WINDOW", close_editor)
        editor.bind("<Escape>", lambda _: close_editor())
        editor.grab_set()
        table.focus_set()

    def start(self):
        from extra_exposure import save_record
        if self.cancel is not None:
            return
        try:
            retries = [int(x) for x in self.retry.get().replace(",", " ").split()]
            if self.folder is None:
                area = preview_area_inches(self.review)
                dpi = int(self.dpi.get())
                if self.experimental and (area[2] > 4 or area[3] > 5):
                    raise ValueError("实验功能当前支持最大 4 × 5 英寸的选区。")
                if not self.experimental and self.plan is None:
                    self.plan = self.new_plan(dpi, area)
            else:
                area, dpi = None, None
            if self.folder is None or self.experimental:
                folder = ROOT / (datetime.now().strftime("scan-%Y%m%d-%H%M%S-") + uuid4().hex[:6])
                folder.mkdir()
                if self.plan is not None:
                    save_record(folder / "capture-plan.json", self.plan, replace=False)
                    self.folder = folder
            else:
                folder = self.folder
            if self.plan is not None:
                self.plan["strict"] = not self.allow_bed.get()
                if self.retry_box is not None:
                    offsets = {}
                    for token in self.offsets.get().split():
                        index, x, y = map(int, token.split(":"))
                        if not 1 <= index <= len(self.plan["tiles"]):
                            raise ValueError("手动偏移的块号超出任务范围。")
                        offsets[str(index)] = [x, y]
                    self.plan["offsets"] = offsets
                save_record(folder / "capture-plan.json", self.plan)
        except (OSError, ValueError) as error:
            self.status.set(str(error))
            return
        suffix = "" if not (folder / "scan.tif").exists() else "-" + uuid4().hex[:6]
        target = folder / ("scan" + suffix + ".tif")
        self.cancel = Event()
        self.start_button.state(["disabled"])
        if not self.experimental:
            self.tile_button.state(["disabled"])
        for control in self.options:
            control.state(["disabled"])
        self.cancel_button.configure(text="取消")
        if self.experimental:
            self.progress.configure(mode="indeterminate")
            self.progress.start(12)
            self.status.set("正在扫描并保存 BigTIFF…")
        else:
            self.progress.configure(mode="determinate", maximum=len(self.plan["tiles"]), value=0)
            self.status.set(f"已完成 0 / {len(self.plan['tiles'])} 块")
        Thread(target=self.work, args=(folder, target, dpi, area, retries), daemon=True).start()
        self.pending = self.window.after(80, self.poll)

    def work(self, folder, target, dpi, area, retries):
        from extra_exposure import JobCanceled, run_job
        try:
            if self.experimental:
                result = publish_scan(target, (dpi, 24, *area), compress=True, big=True, cancel=self.cancel)
            else:
                result = run_job(self.plan, folder, retries, False, target.name, cancel=self.cancel,
                                 progress=lambda complete, total: self.events.put(("progress", (complete, total))))
        except (InterruptedError, JobCanceled):
            self.events.put(("canceled", None))
        except (OSError, ValueError, RuntimeError, EOFError, KeyError, TypeError) as error:
            self.events.put(("error", str(error)))
        else:
            self.events.put(("complete", (target, result)))

    def poll(self):
        while True:
            try:
                kind, value = self.events.get_nowait()
            except Empty:
                self.pending = self.window.after(80, self.poll)
                return
            if kind == "progress":
                count, total = value
                self.progress.configure(value=count)
                self.status.set(f"已完成 {count} / {total} 块" if count < total else f"已完成 {total} 块，正在拼接…")
                continue
            self.cancel = None
            self.pending = None
            self.progress.stop()
            self.cancel_button.configure(text="关闭")
            self.start_button.state(["!disabled"])
            if not self.experimental:
                self.tile_button.state(["!disabled"])
            for control in self.options:
                if self.experimental or self.folder is None or control not in self.settings:
                    control.state(["!disabled"])
            if not self.experimental and self.folder is not None:
                self.start_button.configure(text="继续任务")
            if kind == "complete":
                self.status.set(f"已保存 {value[1]['width']} × {value[1]['height']}。文件位于 {value[0].parent.name}。")
            elif kind == "canceled":
                self.status.set("已取消。已完成的图块保存在任务目录。" if not self.experimental else "已取消扫描。")
            else:
                self.status.set(value)
            if self.close_owner:
                self.window.destroy()
                self.review.request_close()
            return

    def close(self):
        if self.cancel is not None:
            self.cancel.set()
            self.status.set("正在取消…")
        else:
            self.window.destroy()


def add_capture_menu(review):
    bar = tk.Menu(review.window)
    scan = tk.Menu(bar, tearoff=False)
    active = None

    def open_job(experimental=False, resume=False):
        nonlocal active
        if review.capture:
            return
        if active and active.window.winfo_exists():
            active.window.lift()
            return
        if resume:
            path = filedialog.askopenfilename(parent=review.window, initialdir=ROOT,
                                              filetypes=[("Extra-Exposure 任务", "capture-plan.json")])
            if not path:
                return
            folder = Path(path).resolve().parent
            if not folder.is_relative_to(ROOT.resolve()) or folder == ROOT.resolve():
                review.status.set("请选择项目输出目录内的 Extra-Exposure 任务。")
                return
        else:
            folder = None
            try:
                preview_area_inches(review)
            except ValueError as error:
                review.status.set(str(error))
                return
        try:
            active = ScanJobDialog(review, experimental, folder)
        except (OSError, ValueError, KeyError, TypeError) as error:
            review.status.set(str(error))

    scan.add_command(label="Extra-Exposure…", command=open_job)
    scan.add_command(label="继续 Extra-Exposure 任务…", command=lambda: open_job(resume=True))
    scan.add_separator()
    scan.add_command(label="扩展单次扫描（实验功能）…", command=lambda: open_job(experimental=True))
    bar.add_cascade(label="扫描", menu=scan)
    review.window.configure(menu=bar)
    review.open_scan_job = lambda mode: open_job(experimental=mode == "single")

    original_close = review.request_close

    def close():
        if active and active.window.winfo_exists() and active.cancel is not None:
            active.close_owner = True
            active.close()
            return
        original_close()

    review.window.protocol("WM_DELETE_WINDOW", close)
