<div align="center">

<img src="docs/images/icon.png" width="128" alt="Rinse app icon">

# Rinse

**A fast, free and open-source cleaner for your Mac.**

See what fills your disk, clear out what you don't need, and move big files to an external drive safely.

[![Latest release](https://img.shields.io/github/v/release/MasterCryptoLord/Rinse---OPEN-SOURCE-CLEANMYMAC-ALTERNATIVE?label=release&color=0E7680)](https://github.com/MasterCryptoLord/Rinse---OPEN-SOURCE-CLEANMYMAC-ALTERNATIVE/releases/latest)
[![Build](https://img.shields.io/github/actions/workflow/status/MasterCryptoLord/Rinse---OPEN-SOURCE-CLEANMYMAC-ALTERNATIVE/release.yml?branch=main&label=build)](https://github.com/MasterCryptoLord/Rinse---OPEN-SOURCE-CLEANMYMAC-ALTERNATIVE/actions/workflows/release.yml)
![macOS 13 or later](https://img.shields.io/badge/macOS-13%2B-0A2C52)
![Apple silicon and Intel](https://img.shields.io/badge/Apple%20silicon%20%26%20Intel-universal-0A2C52)
[![MIT license](https://img.shields.io/badge/license-MIT-0E7680)](LICENSE.md)

[Install](#install) · [Features](#features) · [Safety](#safety) · [Privacy](#privacy) · [Build](#build-from-source)

<br>

<img src="docs/images/overview.png" width="900" alt="Rinse overview showing how full the disk is and how much can be cleaned">

</div>

## Install

Requires macOS 13 Ventura or later. Paste this into Terminal:

```bash
curl -fL https://github.com/MasterCryptoLord/Rinse---OPEN-SOURCE-CLEANMYMAC-ALTERNATIVE/releases/latest/download/Rinse.zip -o /tmp/Rinse.zip && { pkill -x Rinse; rm -rf ~/Applications/Rinse.app /Applications/Rinse.app; ditto -x -k /tmp/Rinse.zip /Applications && open /Applications/Rinse.app; }
```

Rinse goes into your Applications folder and keeps itself up to date.

For complete results, turn on Full Disk Access when Rinse asks. You only need to do this once.

## Features

| | |
|---|---|
| **Junk** | Clears app caches, logs, and leftovers from Xcode, Homebrew, npm, pip and Yarn. Caches of open apps are left alone. Can also clear DMG files from Downloads and Desktop. |
| **Uninstaller** | Removes an app together with the files it left in your Library. |
| **Startup items** | Turns background helpers on or off. |
| **Duplicates** | Finds files that match byte for byte, and always keeps one copy. |
| **Large files** | Lists your files over 100 MB, largest first. |
| **Move to SSD** | Copies big files to an external drive, verifies them, then frees the space on your Mac. |
| **Never touch** | Leaves the names and folders you list alone, everywhere in the app. The list stays on your Mac. |
| **Space map** | Shows where your storage goes, folder by folder. |
| **Health** | Live memory, processor, disk and battery, also in the menu bar. |

<table>
  <tr>
    <td><img src="docs/images/junk.png" alt="Junk page listing caches and logs with their sizes"></td>
    <td><img src="docs/images/space-map.png" alt="Space map with a tile for each folder"></td>
  </tr>
  <tr>
    <td><img src="docs/images/move-to-ssd.png" alt="Move to SSD page listing big files and their new names"></td>
    <td><img src="docs/images/duplicates.png" alt="Duplicates page showing matching files"></td>
  </tr>
</table>

### Move to SSD

Rinse names each file by date and type, and sorts it into folders:

```text
Holiday.mov  →  Rinse/Videos/2026/2026-03-14 Video - Holiday.mov
```

Review the list yourself, or let Rinse do it whenever you plug in a drive you have approved. `Rinse/Moved files.csv` on the drive records where every file came from.

## Safety

- **You confirm first.** The one exception is the automatic mode for a drive, which is off until you turn it on.
- **Moves are verified.** An original is deleted only after its copy has been read back and compared byte for byte. If the drive fills up, disconnects or the file changes, the original stays.
- **Mistakes can be undone where possible.** Apps, duplicates, large files, DMG files and old installers go to the Trash.

> [!IMPORTANT]
> Junk, and originals moved to a drive, are deleted permanently. The drive then holds the only copy, so back up anything you cannot replace.

## Privacy

Rinse has no account, no analytics and no ads. Its only network requests go to GitHub, to check for and download new versions. Nothing about you or your files is sent.

## Build from source

You need a Mac with Apple's command line tools.

```bash
git clone https://github.com/MasterCryptoLord/Rinse---OPEN-SOURCE-CLEANMYMAC-ALTERNATIVE.git rinse
```

```bash
cd rinse && bash build.sh 1.2.0 MasterCryptoLord/Rinse---OPEN-SOURCE-CLEANMYMAC-ALTERNATIVE
```

The script runs the tests and puts `Rinse.app` in `dist`. Rinse is written in Swift and SwiftUI with no third-party code.

| Path | Contents |
|---|---|
| `Sources/Core.swift` | Scanning, junk rules, app leftovers, duplicates, space map |
| `Sources/Offload.swift` | Verified moves to an external drive |
| `Sources/Model.swift`, `Sources/App.swift` | App state and interface |
| `Sources/Release.swift`, `Sources/Update.swift` | Self-updates |
| `tests/` | Tests, run on every build |

## Contributing

Bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Rinse is available under the [MIT License](LICENSE.md).

---

<sub>Rinse is an independent project. It is not affiliated with or endorsed by MacPaw, the maker of CleanMyMac. Rinse does not scan for malware.</sub>
