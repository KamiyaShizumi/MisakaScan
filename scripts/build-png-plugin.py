"""Build the x86 Epson FFmt PNG plugin using Windows .NET Framework tools."""

import argparse
from hashlib import sha1
import os
from pathlib import Path
import subprocess


SCRIPTS = Path(__file__).resolve().parent
PLUGIN_FILES = ("EpPng.dll", "PngScan.netmodule")


def build(scratch):
    scratch.mkdir()
    framework = Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework/v4.0.30319"
    export, module = PLUGIN_FILES
    subprocess.run(
        [str(framework / "csc.exe"), "/nologo", "/target:module", "/platform:x86",
         "/optimize+", f"/out:{module}", str(SCRIPTS / "PngScanPlugin.cs"),
         str(SCRIPTS / "PngScanWriter.cs")], cwd=scratch, check=True,
    )
    digest = sha1((scratch / module).read_bytes()).digest()
    il = (SCRIPTS / "EpPng.il").read_text(encoding="ascii")
    (scratch / "EpPng.il").write_text(il.replace("@MODULE_HASH@", digest.hex(" ")), encoding="ascii")
    subprocess.run(
        [str(framework / "ilasm.exe"), "/nologo", "/dll", f"/output:{export}", "EpPng.il"],
        cwd=scratch, check=True,
    )
    return {name: (scratch / name).read_bytes() for name in PLUGIN_FILES}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    build(parser.parse_args().output.resolve())
