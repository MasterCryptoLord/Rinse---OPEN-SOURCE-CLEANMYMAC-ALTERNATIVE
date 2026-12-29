# Rinse

A free, open-source cleaner for Mac. It shows what is filling your disk and removes only what you confirm.

- **Junk:** app caches, logs, and Xcode and developer leftovers. Caches of open apps are left alone.
- **Uninstaller:** removes an app with the files it left in your Library.
- **Startup items:** turns background helpers on or off.
- **Duplicates:** finds files that match byte for byte, and always keeps one.
- **Large files and Space map:** show where the space goes, folder by folder.
- **Move to SSD:** copies big files to an external drive, checks every byte, then deletes the originals. It can run whenever the drive is plugged in.
- **Health:** live memory, processor, disk and battery, also in the menu bar.

Rinse does not scan for malware. It is not connected with MacPaw or CleanMyMac.

## Install

Needs macOS 13 or later. Paste this into Terminal:

```bash
curl -fL https://github.com/MasterCryptoLord/Rinse---OPEN-SOURCE-CLEANMYMAC-ALTERNATIVE/releases/latest/download/Rinse.zip -o /tmp/Rinse.zip && { pkill -x Rinse; mkdir -p ~/Applications; rm -rf ~/Applications/Rinse.app; ditto -x -k /tmp/Rinse.zip ~/Applications && open ~/Applications/Rinse.app; }
```

After that, Rinse updates itself. It asks GitHub for a newer version every 4 hours and sends nothing about you or your files.

## What gets deleted

Junk, and originals moved to a drive, are deleted permanently. Apps, duplicates, large files and old installers go to the Trash. A drive you move files to holds the only copy, so keep a backup of anything you cannot replace.

## Build

On a Mac with Apple's command line tools:

```bash
bash build.sh 1.2.0 OWNER/REPO
```

This runs the tests and puts the app in `dist`. Every push to `main` is built, tested and released by GitHub Actions.
