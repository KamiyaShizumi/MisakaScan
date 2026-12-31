# Copyright and third-party notices

[简体中文](NOTICE.md) / **English**

## Original modifications by KamiyaShizumi

Copyright (c) 2026 KamiyaShizumi (aka MisakaChey)

Project maintainer KamiyaShizumi (aka MisakaChey) claims copyright only in the original modifications, improvements, and accompanying documentation they are authorized to license. The [MIT License](LICENSE) applies to the work described below. Existing credits and copyright notices from earlier versions remain in effect.

| Source location | MIT license scope |
| --- | --- |
| `scripts/TwainV550.cs`, `scripts/TwainTransfer.cs`, `scripts/scan_tiff.py` | The project's own TWAIN calls, strip transfer code, and TIFF writer. |
| `scripts/PngScanPlugin.cs`, `scripts/PngScanWriter.cs`, `scripts/EpPng.il`, `scripts/build-png-plugin.py` | The project's own PNG interface, encoder, and build code. |
| `scripts/build-epson-scan.py`, `scripts/build-installer.py`, `scripts/MisakaSetup.cs`, `scripts/publish-release.py`, `scripts/patches/compact-resources.py` | The project's own build, installation, release, and resource deduplication code. |
| `tests/native/TwainTransferReplay.cs`, `tests/test_scan_recovery.py`, `tests/test_scan_tiff.py` | The project's own transfer replay, error recovery, and TIFF verification code. |
| `macos/core/`, `macos/app/`, `macos/scripts/`, `tests/test_macos_core.py`, `docs/macos/` | Newly added macOS Apple Silicon zero-dependency Rust core, native Swift app, user-space IOKit probe helper, build/verification scripts, and docs (contains no Epson proprietary binaries or original bitmaps). |
| Documentation for repository organization, audits, and handoff | Original project text. Quotations, copied code, and external materials are subject to their respective terms. |

Original vendor bytes in patch scripts, original vendor code in reverse-engineering records, composite resources, and binaries combining any of these with original project code remain subject to the rights and licenses of their respective parts.

## Seiko Epson Corporation

Seiko Epson Corporation owns the copyright to all original Epson components, including Epson Scan, the V550 driver, the TWAIN data source, firmware, installer components, and original bitmaps. The original materials come from the local copy of `V550_EScan_3924_AM.exe`. Modified builds preserve the licenses and copyright notices supplied with the original Epson components. Bundled third-party materials are subject to their respective rights and licenses. [Official Epson V550 support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201?review-filter=Windows+11)

## Other third-party materials

The paths below are relative to the local `releases/0.2.0/MisakaScanTools/runtime/` directory. The original licenses, copyright notices, and applicable terms supplied with each component govern its use.

| Material | Rights holder or source | Preserved notices |
| --- | --- | --- |
| CPython | Python Software Foundation and earlier rights holders named in the license | `LICENSE.txt` |
| Tcl/Tk | The Regents of the University of California, Sun Microsystems, Scriptics, ActiveState, Apple, and other parties named in the licenses | `tcl/tk8.6/license.terms` and notices supplied with the runtime |
| PIL / Pillow | Secret Labs AB, Fredrik Lundh and contributors, and Jeffrey Alex Clark and Pillow contributors | `Lib/site-packages/pillow-13.0.0.dist-info/licenses/LICENSE` |
| NumPy | NumPy Developers and the respective rights holders of components bundled with NumPy | `Lib/site-packages/numpy-2.5.4.dist-info/licenses/`, including the NumPy and bundled component licenses |
| Microsoft Visual C++ Runtime | Microsoft Corporation | `vcruntime140.dll` and `vcruntime140_1.dll` are part of the runtime in the historical package. Verify their source and the applicable Microsoft terms before redistribution. |

## Public redistribution

Public redistribution of the following materials is discouraged. Any redistribution is subject to the applicable licenses and permissions granted by the rights holders.

- Original Epson components and historical installers, runtime packages, or resource packages that contain them.
- Review images based on original Epson artwork, generated material, or edited composites. This also includes installer icons, preview images, `slides/` screenshots, and marks such as Digital ICE whose source or public redistribution rights remain unverified.
- Historical scripts, imported excerpts, and changes whose source or authorized scope remains unverified.

The license and third-party notices are maintained separately. [OSI MIT License](https://opensource.org/license/mit) / [Microsoft PowerToys NOTICE](https://github.com/microsoft/PowerToys/blob/main/NOTICE.md)
