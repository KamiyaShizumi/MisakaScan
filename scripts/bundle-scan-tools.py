"""Build the private runtime and the two scanner processes used by the native menu."""

from pathlib import Path
import os
import shutil
import struct
import subprocess
import sys

import numpy
import PIL


PROJECT = Path(__file__).resolve().parents[1]
SCRIPTS = PROJECT / "scripts"
SOURCES = ("start-scan.py", "preview-review.py", "preview_jobs.py", "preview_bounds.py", "preview_stream.py",
           "extra_exposure.py", "scan_mosaic.py", "scan_tiff.py")


def compile_worker(destination, name, arch, names, references, windows=False):
    framework = "Framework64" if arch == "x64" else "Framework"
    csc = Path(os.environ["WINDIR"]) / "Microsoft.NET" / framework / "v4.0.30319" / "csc.exe"
    subprocess.run([str(csc), "/nologo", "/optimize+", "/codepage:65001", f"/platform:{arch}",
                    "/target:winexe" if windows else "/target:exe", f"/out:{destination / (name + '.exe')}",
                    *[f"/reference:{reference}.dll" for reference in references],
                    *[str(SCRIPTS / source) for source in names]], check=True, cwd=destination)


def build(destination):
    if struct.calcsize("P") != 8 or sys.version_info[:2] != (3, 13):
        raise ValueError("The private runtime requires the project's installed Python 3.13 x64.")
    destination.mkdir()
    compile_worker(destination, "MisakaScanLauncher", "x64", ("MisakaScanLauncher.cs",),
                   ("System.Windows.Forms",), windows=True)
    compile_worker(destination, "CaptureV550", "x64", ("CaptureV550.cs", "BandedWia.cs"),
                   ("Microsoft.CSharp", "System.Web.Extensions"))
    compile_worker(destination, "TwainV550", "x86", ("TwainV550.cs", "TwainTransfer.cs"),
                   ("System.Windows.Forms", "System.Web.Extensions"))
    for name in SOURCES:
        shutil.copyfile(SCRIPTS / name, destination / name)
    icon_folder = destination / "preview-icons"
    icon_folder.mkdir()
    for name in ("progressive.png", "extra-exposure.png", "multi-exposure.png"):
        shutil.copyfile(PROJECT / "assets" / name, icon_folder / name)
    base = Path(sys.base_prefix)
    runtime = destination / "runtime"
    runtime.mkdir()
    for name in ("python.exe", "pythonw.exe", "python313.dll", "python3.dll",
                 "vcruntime140.dll", "vcruntime140_1.dll", "LICENSE.txt"):
        shutil.copyfile(base / name, runtime / name)
    cache = shutil.ignore_patterns("__pycache__", "test", "tests")
    shutil.copytree(base / "Lib", runtime / "Lib", ignore=shutil.ignore_patterns(
        "site-packages", "__pycache__", "test", "tests", "idlelib", "turtledemo", "ensurepip"))
    shutil.copytree(base / "DLLs", runtime / "DLLs", ignore=shutil.ignore_patterns("*.pdb"))
    shutil.copytree(base / "tcl", runtime / "tcl")
    modules = runtime / "Lib" / "site-packages"
    modules.mkdir()
    for package in (PIL, numpy):
        source = Path(package.__file__).parent
        shutil.copytree(source, modules / source.name, ignore=cache)
        metadata = list(source.parent.glob(f"{'pillow' if package is PIL else 'numpy'}-*.dist-info"))
        if len(metadata) != 1:
            raise ValueError(f"Could not find unique license metadata for {source.name}")
        shutil.copytree(metadata[0], modules / metadata[0].name)
    source = Path(numpy.__file__).parent.parent / "numpy.libs"
    if source.is_dir():
        shutil.copytree(source, modules / source.name)
    subprocess.run([str(runtime / "python.exe"), "-I", "-B", "-c",
                    "import ctypes, tkinter, numpy; from PIL import Image, ImageTk; root=tkinter.Tcl(); "
                    "assert ctypes.sizeof(ctypes.c_void_p)==8; print(numpy.__version__, Image.__version__)"],
                   check=True, cwd=runtime)
