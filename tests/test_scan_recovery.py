"""Exercise capture process recovery with controlled TWAIN worker outputs."""

from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Event, Timer
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import scan_tiff


class ScanRecoveryTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.target = self.root / "scan.tiff"
        self.start = subprocess.Popen

    def publish(self, worker, cancel=None):
        children = []
        def launch(_command, **options):
            child = self.start([sys.executable, "-B", "-c", worker], **options)
            children.append(child)
            return child
        with (patch.object(scan_tiff, "ROOT", self.root),
              patch.object(scan_tiff, "CANCEL_GRACE_SECONDS", 0.12),
              patch.object(scan_tiff.subprocess, "CREATE_NO_WINDOW", 0, create=True),
              patch.object(scan_tiff.subprocess, "Popen", side_effect=launch)):
            try:
                return scan_tiff.publish_scan(self.target, (300, 24, 0, 0, 1, 1),
                                              compress=False, big=False, cancel=cancel)
            finally:
                self.assertTrue(children)
                self.assertIsNotNone(children[0].poll())
                self.assertEqual(list(self.root.glob("scan-*")), [])

    def test_driver_failure_discards_partial_output_and_allows_retry(self):
        header = scan_tiff.HEADER.pack(b"MSR1", 2, 2, 300, 24)
        fail = f"import sys; sys.stdout.buffer.write({(header + bytes(6))!r}); sys.stderr.write('TWAIN disconnected'); sys.exit(1)"
        with self.assertRaisesRegex(RuntimeError, "TWAIN disconnected"):
            self.publish(fail)
        self.assertFalse(self.target.exists())
        pixels = bytes(range(12))
        clean = f"import sys; sys.stdout.buffer.write({(header + pixels)!r})"
        self.assertEqual(self.publish(clean)["width"], 2)
        self.assertTrue(self.target.is_file())

    def test_cancel_reaps_a_worker_that_ignores_eof(self):
        cancel = Event()
        timer = Timer(0.10, cancel.set)
        timer.start()
        start = time.monotonic()
        try:
            with self.assertRaises(InterruptedError):
                self.publish("import time; time.sleep(20)", cancel=cancel)
        finally:
            timer.cancel()
            timer.join()
        self.assertLess(time.monotonic() - start, 5.0)
        self.assertFalse(self.target.exists())


if __name__ == "__main__":
    unittest.main()
