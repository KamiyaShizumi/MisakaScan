<p align="center">
  <img src="assets/misaka-scan-setup-icon.png" width="96" height="96" alt="MISAKA Scan icon">
</p>

<h1 align="center">MISAKA Scan</h1>

<p align="center">
  <a href="README.md" lang="zh-Hans">简体中文</a> / <strong>English</strong>
</p>

<p align="center">
  <strong>Reflective flatbed scanning for the Epson Perfection V550 Photo on Windows and Apple Silicon Macs</strong><br>
  The native macOS app uses Apple's ImageCaptureCore and the official Epson ICA driver. The Windows edition extends Epson Scan 3.9.2.4 with interface and compatibility patches, including lossless PNG export.
</p>

<p align="center">
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/tag/v0.9.0">
    <img src="https://img.shields.io/badge/Release-v0.9.0-171794?style=flat-square" alt="Release v0.9.0">
  </a>
  <img src="https://img.shields.io/badge/Platform-Windows%20%7C%20macOS-0078D6?style=flat-square" alt="Windows and macOS">
  <img src="https://img.shields.io/badge/Scanner-Epson%20V550%20Photo-2B579A?style=flat-square" alt="Scanner Epson V550 Photo">
  <img src="https://img.shields.io/badge/Formats-TIFF%20%7C%20BMP%20%7C%20PNG%20%7C%20JPEG%20%7C%20PDF-0F766E?style=flat-square" alt="Formats TIFF BMP PNG JPEG PDF">
  <a href="NOTICE.en.md">
    <img src="https://img.shields.io/badge/License-Scoped%20MIT-4B5563?style=flat-square" alt="MIT license scope in NOTICE">
  </a>
</p>

<p align="center">
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.9.0/MISAKA-Scan-0.9.0-macOS-arm64-Installer.zip"><strong>macOS v0.9.0</strong></a>
  &nbsp;/&nbsp;
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/MISAKA-Scan-0.8.6-Setup.exe"><strong>Windows v0.8.6</strong></a>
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
| **macOS** | Native Apple Silicon app for reflective scans with preview, crop selection and batch export to TIFF, BMP, PNG, JPEG and PDF. |
| **Native lossless PNG on Windows** | File Save Settings lists **TIFF, BITMAP, PNG, JPEG, and PDF** in that order. PNG supports 1-bit black-and-white, 8-/16-bit grayscale, and 24-/48-bit RGB, with scan DPI and compatible ICC profiles preserved. |
| **Reflective flatbed scanning** | Professional Mode is streamlined for photos, books, and documents. Preview, automatic exposure, and scan-area selection are available for reflective originals. |
| **Windows startup and package size** | Message-driven splash timing reduces the wait from about 2.0 s to 0.45 s. PE resource deduplication saves 648 KiB, and the single-file installer is 29.7 MiB. |

## Download and install

### macOS 14 or later on Apple Silicon

1. Download the [macOS 0.9.0 installer](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.9.0/MISAKA-Scan-0.9.0-macOS-arm64-Installer.zip) and open `Install MISAKA Scan.app` after extraction.
2. The installer checks the installed Epson ICA driver. If a verified version 5.8.23 or later is present, it uses that driver. Otherwise, select your macOS version on the [Epson V550 support page](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201), download the official ICA Scanner Driver 5.8.23 and select `ESICA_5.8.23.dmg` in the installer.
3. Follow the prompts and open MISAKA Scan from Applications. The installer uses a local ad hoc signature. [SHA-256 checksums](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.9.0/SHA256SUMS.txt)

### Windows

The latest verified Windows installer is v0.8.6. The v0.9.0 Windows build requires separate validation on Windows.

1. Close Epson Scan and MISAKA Scan.
2. Download and run **[MISAKA-Scan-0.8.6-Setup.exe](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/MISAKA-Scan-0.8.6-Setup.exe)**. The 29.7 MiB package uses an x64 Windows installer with x86 scanning components. It supports a fresh installation or an in-place upgrade from a supported version.
3. Open **MISAKA Scan** from the Start menu. Choose an output format in **File Save Settings** and start scanning.

> **Stable Windows release v0.8.6** fixes native DLL loading after resource deduplication, retains the 648 KiB savings, and includes native PNG encoding. [v0.8.6 release notes (Chinese)](releases/0.8.6/README.md) / [GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases)

<details>
<summary>Verify the installer SHA-256</summary>

```powershell
Get-FileHash -LiteralPath .\MISAKA-Scan-0.8.6-Setup.exe -Algorithm SHA256
```

- MISAKA-Scan-0.8.6-Setup.exe SHA-256 `24f0c85f6849afaa091cffb30aa8299357a15fc539a1e886c22e371f1c4c1205`
- [Release checksums](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/SHA256SUMS.txt)

</details>

## Scanner support

Both platforms target the **Epson Perfection V550 Photo** (USB `04B8:013B`), which has been verified on hardware. Models marked **Expected support** are listed based on Epson's Windows driver versions and still require model-specific adaptation and hardware testing.

| Epson model | Status | Official Windows driver |
| --- | --- | --- |
| **Perfection V550 Photo** | **Supported** | Epson Scan 3.9.2.4 on Windows and Epson ICA 5.8.23 on macOS. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201?review-filter=Windows+11) |
| Perfection V600 Photo | Expected support | Epson Scan 3.9.3.3. The device interface and file-saving components are relevant for comparison. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V600-Photo/s/SPT_B11B198011?review-filter=Windows+10+64-bit) |
| Perfection V37 / V370 Photo | Expected support | Epson Scan 3.9.2.7. Epson provides the same driver for both models. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V370/s/SPT_B11B207221?review-filter=Windows+8+64-bit) |
| Perfection V700 Photo / V750 Pro | Expected support | Epson Scan 3.9.2.2. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V700-Photo/s/SPT_B11B178011?review-filter=Windows+10+32-bit) |
| Perfection V800 Photo / V850 Pro | Expected support | Epson Scan 3.9.3.7. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V800-Photo/s/SPT_B11B223201?review-filter=Windows+11) |
| Perfection V500 Photo | Expected support | Epson Scan 3.7.7.0. The older 3.7 series requires further review of UI and interface differences. [Epson support](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V500-Photo/s/SPT_B11B189011?review-filter=Windows+8+64-bit) |

## Build from source

### macOS

Use the existing Xcode or Command Line Tools, Rust and Python 3. From the repository root, run `bash macos/scripts/build-macos.sh` and then `bash macos/scripts/build-macos-installer.sh --mode public`. [Build and test guide (Chinese)](docs/macos/build-and-test-runbook.md)

### Windows

#### Prerequisites

- Windows, Python 3 with Pillow, .NET Framework 4.x with x86 and x64 compilers, and the Windows `expand` and `makecab` utilities.
- Place the original `V550_EScan_3924_AM.exe` in the repository root and the original Digital ICE bitmap at `assets/digital-ice-original-badge.bmp`. [Build input checksums (Chinese)](docs/HANDOFF.md#本机构建输入)

#### Local 0.9.0 build pending Windows validation

```powershell
New-Item -ItemType Directory -Force .agent-work/output | Out-Null
python -B scripts/build-epson-scan.py --basic --native-png --reflective-only --compact --startup-fixes --compact-resources --output-name Misaka-Scan-3.9.2.4-compact-090
python -B scripts/build-installer.py 0.9.0 Misaka-Scan-3.9.2.4-compact-090 --release-dir 0.9.0-windows
python -B -m unittest discover -s tests -p "test_*.py"
```

## Documentation

| Document | Contents |
| --- | --- |
| [0.9.0 release notes](docs/release-0.9.0.md) | macOS verification and Windows build status. |
| [Project index](docs/README.md) | Source layout, patch modules, tests, and maintenance handoff. |
| [Customization and build notes](docs/epson-scan-customization.md) | Build options, version history, native PNG plug-in, and binary patches. |
| [Requirements and progress](docs/epson-scan-requirements.md) | Core requirements, completed work, and areas for further research. |
| [TWAIN transfer audit](docs/engineering/v550-transfer-audit.md) | Batched strip writes, error recovery, and hardware measurements. |
| [Reverse engineering notes](docs/research/reverse-engineering.md) | Epson driver, TWAIN data source, and application components. |
| [Preview testing](docs/research/preview-review.md) / [Large scans](docs/research/x64-large-scan.md) | Preview, automatic cropping, Extra-Exposure stitching, and 64-bit large-image capture. |
| [Version archive](releases/) / [GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases) | Release notes, checksums, and installers. |

## License and credits

MISAKA Scan is maintained by **KamiyaShizumi (aka MisakaChey)**. The [MIT License](LICENSE) covers the original work that KamiyaShizumi is authorized to license, as listed in [NOTICE.en.md](NOTICE.en.md). Seiko Epson Corporation owns the copyright to all original Epson components. Third-party materials retain their own copyright and license terms. Public redistribution of the original Epson components, packages containing them, and materials whose redistribution rights are unverified is discouraged.
