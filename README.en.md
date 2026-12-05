<p align="center">
  <img src="assets/misaka-scan-setup-icon.png" width="96" height="96" alt="MISAKA Scan icon">
</p>

<h1 align="center">MISAKA Scan</h1>

<p align="center">
  <a href="README.md" lang="zh-Hans">简体中文</a> / <strong>English</strong>
</p>

<p align="center">
  <strong>A modern Windows flatbed scanning tool for the Epson Perfection V550 Photo</strong><br>
  Based on Epson Scan 3.9.2.4, MISAKA Scan includes Epson Scan user interface patches and Windows compatibility patches.<br>
  The interface patches add lossless PNG to the existing save workflow and streamline reflective scan settings. The compatibility patches preserve the resource layout Windows needs to load the DLLs while deduplicating resources on disk.
</p>

<p align="center">
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/tag/v0.8.6">
    <img src="https://img.shields.io/badge/Release-v0.8.6-171794?style=flat-square" alt="Release v0.8.6">
  </a>
  <img src="https://img.shields.io/badge/Platform-Windows-0078D6?style=flat-square" alt="Platform Windows">
  <img src="https://img.shields.io/badge/Scanner-Epson%20V550%20Photo-2B579A?style=flat-square" alt="Scanner Epson V550 Photo">
  <img src="https://img.shields.io/badge/Formats-TIFF%20%7C%20BMP%20%7C%20PNG%20%7C%20JPEG%20%7C%20PDF-0F766E?style=flat-square" alt="Formats TIFF BMP PNG JPEG PDF">
  <a href="NOTICE.en.md">
    <img src="https://img.shields.io/badge/License-Scoped%20MIT-4B5563?style=flat-square" alt="MIT license scope in NOTICE">
  </a>
</p>

<p align="center">
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/MISAKA-Scan-0.8.6-Setup.exe"><strong>Download v0.8.6</strong></a>
  &nbsp;/&nbsp;
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases">All releases</a>
  &nbsp;/&nbsp;
  <a href="#scanner-support">Scanner support</a>
  &nbsp;/&nbsp;
  <a href="#build-from-source">Build from source</a>
  &nbsp;/&nbsp;
  <a href="#documentation">Documentation</a>
</p>

<p align="center">
  <img src="assets/branding-review/2026-11-20/01-rose/splash-115.png" width="520" alt="MISAKA Scan rose splash screen">
</p>

---

## Features

| Feature | Details |
| --- | --- |
| **Native lossless PNG** | File Save Settings lists **TIFF, BITMAP, PNG, JPEG, and PDF** in that order. PNG supports 1-bit black-and-white, 8-/16-bit grayscale, and 24-/48-bit RGB, with scan DPI and compatible ICC profiles preserved. |
| **Reflective flatbed scanning** | Professional Mode is streamlined for photos, books, and documents. Preview, automatic exposure, and scan-area selection are available for reflective originals. |
| **Faster startup and smaller files** | Message-driven splash timing reduces the wait from about 2.0 s to 0.45 s. PE resource deduplication saves 648 KiB, and the single-file installer is 29.7 MiB. |

## Download and install

1. Close Epson Scan and MISAKA Scan.
2. Download and run **[MISAKA-Scan-0.8.6-Setup.exe](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/MISAKA-Scan-0.8.6-Setup.exe)**. The 29.7 MiB package uses an x64 Windows installer with x86 scanning components. It supports a fresh installation or an in-place upgrade from a supported version.
3. Open **MISAKA Scan** from the Start menu. Choose an output format in **File Save Settings** and start scanning.

> **Stable desktop release v0.8.6** fixes native DLL loading after resource deduplication, retains the 648 KiB savings, and includes native PNG encoding. [v0.8.6 release notes (Chinese)](releases/0.8.6/README.md) / [GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases)

<details>
<summary>Verify the installer SHA-256</summary>

```powershell
Get-FileHash -LiteralPath .\MISAKA-Scan-0.8.6-Setup.exe -Algorithm SHA256
```

- MISAKA-Scan-0.8.6-Setup.exe SHA-256 `24f0c85f6849afaa091cffb30aa8299357a15fc539a1e886c22e371f1c4c1205`
- [Release checksums](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/SHA256SUMS.txt)

</details>

## Scanner support

The current installer targets the **Epson Perfection V550 Photo** (USB `04B8:013B`, Epson Scan 3.9.2.4), which has been verified on hardware. Models marked **Expected support** are listed based on Epson's Windows driver versions and still require model-specific adaptation and hardware testing.

| Epson model | Status | Official Windows driver |
| --- | --- | --- |
| **Perfection V550 Photo** | **Supported** | Epson Scan 3.9.2.4. Current build and hardware test target. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201?review-filter=Windows+11) |
| Perfection V600 Photo | Expected support | Epson Scan 3.9.3.3. The device interface and file-saving components are relevant for comparison. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V600-Photo/s/SPT_B11B198011?review-filter=Windows+10+64-bit) |
| Perfection V37 / V370 Photo | Expected support | Epson Scan 3.9.2.7. Epson provides the same driver for both models. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V370/s/SPT_B11B207221?review-filter=Windows+8+64-bit) |
| Perfection V700 Photo / V750 Pro | Expected support | Epson Scan 3.9.2.2. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V700-Photo/s/SPT_B11B178011?review-filter=Windows+10+32-bit) |
| Perfection V800 Photo / V850 Pro | Expected support | Epson Scan 3.9.3.7. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V800-Photo/s/SPT_B11B223201?review-filter=Windows+11) |
| Perfection V500 Photo | Expected support | Epson Scan 3.7.7.0. The older 3.7 series requires further review of UI and interface differences. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V500-Photo/s/SPT_B11B189011?review-filter=Windows+8+64-bit) |

## Build from source

### Prerequisites

- Windows, Python 3 with Pillow, .NET Framework 4.x with x86 and x64 compilers, and the Windows `expand` and `makecab` utilities.
- Place the original `V550_EScan_3924_AM.exe` in the repository root and the original Digital ICE bitmap at `assets/digital-ice-original-badge.bmp`. [Build input checksums (Chinese)](docs/HANDOFF.md#本机构建输入)

### Rebuild v0.8.6

```powershell
New-Item -ItemType Directory -Force .agent-work/output | Out-Null
python -B scripts/build-epson-scan.py --basic --native-png --reflective-only --compact --startup-fixes --compact-resources --output-name Misaka-Scan-3.9.2.4-compact-086
python -B scripts/build-installer.py 0.8.6 Misaka-Scan-3.9.2.4-compact-086
python -B -m unittest discover -s tests -p "test_*.py"
```

## Documentation

| Document | Contents |
| --- | --- |
| [Project index](docs/README.md) | Source layout, patch modules, tests, and maintenance handoff. |
| [Customization and build notes](docs/epson-scan-customization.md) | Build options, version history, native PNG plug-in, and binary patches. |
| [Requirements and progress](docs/epson-scan-requirements.md) | Core requirements, completed work, and areas for further research. |
| [TWAIN transfer audit](docs/engineering/v550-transfer-audit.md) | Batched strip writes, error recovery, and hardware measurements. |
| [Reverse engineering notes](docs/research/reverse-engineering.md) | Epson driver, TWAIN data source, and application components. |
| [Preview testing](docs/research/preview-review.md) / [Large scans](docs/research/x64-large-scan.md) | Preview, automatic cropping, Extra-Exposure stitching, and 64-bit large-image capture. |
| [Version archive](releases/) / [GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases) | Release notes, checksums, and installers. |

## License and credits

MISAKA Scan is maintained by **KamiyaShizumi (aka MisakaChey)**. The [MIT License](LICENSE) covers the original work that KamiyaShizumi is authorized to license, as listed in [NOTICE.en.md](NOTICE.en.md). Seiko Epson Corporation owns the copyright to all original Epson components. Third-party materials retain their own copyright and license terms. Public redistribution of the original Epson components, packages containing them, and materials whose redistribution rights are unverified is discouraged.
