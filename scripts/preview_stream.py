"""Decode genuine WIA row bands for the project preview test window."""

import base64
import json
from pathlib import Path
from queue import Queue
import struct
import subprocess
from threading import Thread

from PIL import Image


MAX_PIXELS = 36_000_000
HEADER = struct.Struct("<IiiHHIIiiII")


class PreviewBands:
    def __init__(self, width, height):
        if width <= 0 or height <= 0 or width * height > MAX_PIXELS:
            raise ValueError("无效的预扫描图像尺寸。")
        self.image = Image.new("RGB", (width, height), (49, 53, 58))
        self.stride = (width * 3 + 3) & ~3
        self.rows = 0
        self.offset = 0
        self.pending = b""
        self.top_down = None

    def accept(self, offset, data):
        if offset != self.offset:
            raise ValueError("预扫描像素传输不连续。")
        if self.offset + len(data) > HEADER.size + self.image.height * self.stride:
            raise ValueError("预扫描数据超过图像尺寸。")
        self.offset += len(data)
        self.pending += data
        if self.top_down is None:
            if len(self.pending) < HEADER.size:
                return False
            size, width, height, planes, depth, compression, _, _, _, colors, _ = HEADER.unpack_from(self.pending)
            if (size, width, abs(height), planes, depth, compression, colors) != (
                HEADER.size, self.image.width, self.image.height, 1, 24, 0, 0
            ):
                raise ValueError("预扫描返回了无法显示的位图。")
            self.top_down = height < 0
            self.pending = self.pending[HEADER.size:]
        count = len(self.pending) // self.stride
        if not count:
            return False
        length = count * self.stride
        band = Image.frombytes(
            "RGB", (self.image.width, count), self.pending[:length],
            "raw", "BGR", self.stride, 1 if self.top_down else -1,
        )
        y = self.rows if self.top_down else self.image.height - self.rows - count
        self.image.paste(band, (0, y))
        self.rows += count
        self.pending = self.pending[length:]
        return True


class BandedCapture:
    """Start the local WIA worker and forward its events to the UI thread."""

    def __init__(self, executable, dpi, destination):
        self.events = Queue()
        self.process = subprocess.Popen(
            [str(executable), "banded", str(dpi), str(destination), "--stream-stdio"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, encoding="utf-8", errors="replace", creationflags=subprocess.CREATE_NO_WINDOW,
        )
        Thread(target=self._read, daemon=True).start()

    def cancel(self):
        try:
            self.process.stdin.write("cancel\n")
            self.process.stdin.flush()
        except (OSError, ValueError):
            pass

    def _read(self):
        parsed_error = ""
        for line in self.process.stdout:
            try:
                event = json.loads(line)
                if event["kind"] == "data":
                    event["bytes"] = base64.b64decode(event["bytes"], validate=True)
                    if len(event["bytes"]) != event["length"]:
                        raise ValueError("Unexpected WIA band length.")
                if event["kind"] in ("start", "complete"):
                    event["path"] = Path(event["path"])
                self.events.put(event)
            except (ValueError, KeyError, TypeError) as error:
                if not parsed_error:
                    parsed_error = str(error)
                    self.cancel()
        error = self.process.stderr.read().strip()
        code = self.process.wait()
        self.process.stdin.close()
        self.process.stdout.close()
        self.process.stderr.close()
        self.events.put({"kind": "exit", "code": code, "error": parsed_error or error})
