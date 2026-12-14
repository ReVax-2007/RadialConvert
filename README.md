# RadialConvert

**Convert, shrink, archive and extract files from Finder, all on your Mac.**

RadialConvert is a macOS 26 menu bar app. Hold **Control + Command** and click any file in Finder. A round action wheel opens under the pointer with the actions that fit that file: turn a HEIC into a JPEG, make a PDF from a screenshot, pull the text out of a scan, zip a folder, unpack a RAR. Pick one and the result is saved next to the original.

Everything runs locally. Conversions use frameworks built into macOS (ImageIO, PDFKit, AVFoundation, Vision, AppKit) and the system's own `bsdtar`, `hdiutil` and `xip`. Nothing is uploaded anywhere. The app only goes online for a once-a-day update check, and you can also run that check by hand.

---

## Contents

- [What it does](#what-it-does)
- [Requirements](#requirements)
- [Install with Homebrew](#install-with-homebrew)
- [Install a release](#install-a-release)
- [First launch and permissions](#first-launch-and-permissions)
- [Using the wheel](#using-the-wheel)
- [Other ways to open the wheel](#other-ways-to-open-the-wheel)
- [The menu bar panel](#the-menu-bar-panel)
- [Actions by file type](#actions-by-file-type)
- [Archives: creating and extracting](#archives-creating-and-extracting)
- [Optional helper tools](#optional-helper-tools)
- [Shortcuts app actions](#shortcuts-app-actions)
- [Where output files go](#where-output-files-go)
- [Privacy](#privacy)
- [Settings and stored data](#settings-and-stored-data)
- [Troubleshooting](#troubleshooting)
- [Building from source](#building-from-source)
- [Code signing and notarization](#code-signing-and-notarization)
- [Tests](#tests)
- [Continuous integration and releases](#continuous-integration-and-releases)
- [Project layout and architecture](#project-layout-and-architecture)
- [Known limitations](#known-limitations)
- [License](#license)

---

## What it does

- **A wheel of actions at the pointer.** You open it with a modifier-click on a Finder file, a drop on the menu bar icon, Finder's right-click menu, or the clipboard. It shows only the actions that make sense for what you picked, and only those this Mac can actually run.
- **Images:** convert between PNG, JPEG, HEIC, TIFF, BMP, GIF, WebP and AVIF. Halve the size, fit to 2048 px, compress, remove the background, recognize text (OCR), strip GPS location, or turn the image into a PDF.
- **PDFs:** export pages as PNG or JPEG, split into one PDF per page, rotate, compress, or extract text (with OCR for scanned pages). Combine several images and PDFs into one PDF.
- **Audio:** convert between M4A, WAV, AIFF and FLAC. MP3 and Trim Silence need ffmpeg.
- **Video:** convert to MP4, MOV or audio only. WebM and GIF need ffmpeg. You can also save a poster frame or a 12-frame contact sheet.
- **Text:** convert between TXT, Markdown, RTF and HTML, or make a paginated PDF. Markdown is rendered the way it reads on GitHub: headings, nested and task lists, quotes, code blocks, tables, dividers and local images.
- **Apps:** show package contents, copy the bundle ID, extract the icon, or check the code signature.
- **Archives:** pack any file, folder or selection into ZIP, 7Z, DMG, TAR (in many compressions), CPIO, XAR or ISO. RAR, TAR.ZST and TAR.LZ4 are also offered once their tools are installed. Extract nearly anything, the same way The Unarchiver does.
- **Batch jobs:** select many files and the wheel shows the actions they all share. Up to four items are processed at once. Progress is shown, the job can be cancelled, and partial success is reported.
- **Undo:** after a job, the result pill has **Reveal** (show in Finder) and **Undo**, which moves the new files to the Trash.
- **Shortcuts app actions** for Convert Files, Combine into PDF, Remove Location from Photos, Compress Files and Extract Archives.

---

## Requirements

| | |
|---|---|
| **macOS** | 26 or later. The wheel uses Liquid Glass and the app's minimum system version is 26.0. |
| **Mac** | Apple silicon or Intel. Release builds are universal. |
| **Permissions** | Accessibility, needed for the global modifier-click. Automation of Finder, needed to read Finder's selection. |
| **Optional** | [Homebrew](https://brew.sh) tools (ffmpeg, unar, zstd, lz4, lzip, xz) and RARLAB's `rar`. See [Optional helper tools](#optional-helper-tools). |

To **build** it you also need Xcode 26 (with its Swift 6 toolchain) installed at `/Applications/Xcode.app`. See [Building from source](#building-from-source).

---

## Install with Homebrew

RadialConvert has its own tap, [ReVax-2007/homebrew-radialconvert](https://github.com/ReVax-2007/homebrew-radialconvert):

```bash
brew tap ReVax-2007/radialconvert
```

```bash
brew install --cask radialconvert
```

Homebrew 7 asks you to trust a new tap once:

```bash
brew trust revax-2007/radialconvert
```

The cask installs the universal DMG from this repository's [Releases](https://github.com/ReVax-2007/RadialConvert/releases) after checking it against the SHA-256 checksum pinned in the cask. Release builds aren't notarized yet, so the first launch shows a Gatekeeper dialog. Right-click the app, choose **Open**, then **Open** again.

Upgrade with `brew upgrade --cask radialconvert`. Remove it with `brew uninstall --cask radialconvert`. `brew uninstall --zap --cask radialconvert` also deletes its preferences.

After an upgrade of a build that isn't signed with a stable certificate, macOS may drop the Accessibility grant. Toggle RadialConvert off and on in **System Settings › Privacy & Security › Accessibility** (see [Troubleshooting](#troubleshooting)).

---

## Install a release

Builds are published on this repository's [Releases](https://github.com/ReVax-2007/RadialConvert/releases) page, which is also where the app's update check looks.

1. Download `RadialConvert-<version>.dmg` and its `.sha256` file from the latest release.
2. Optionally, check the download:

   ```bash
   cd ~/Downloads && shasum -a 256 -c RadialConvert-0.3.0.dmg.sha256
   ```

3. Open the DMG and drag **RadialConvert** onto the **Applications** shortcut.
4. Open RadialConvert from Applications. If the build was not notarized (built without a Developer ID certificate), macOS blocks the first launch. Right-click the app, choose **Open**, then confirm. You can also allow it in **System Settings › Privacy & Security**.

The app has no Dock icon. It lives in the menu bar as the RadialConvert icon.

To uninstall, quit the app from its menu bar panel, turn off **Open at Login** first if you enabled it, and move `/Applications/RadialConvert.app` to the Trash. To remove its settings and permissions too, see [Settings and stored data](#settings-and-stored-data).

---

## First launch and permissions

1. Click the RadialConvert icon in the menu bar.
2. Click **Enable Shortcut…**. macOS opens **System Settings › Privacy & Security › Accessibility**. Turn RadialConvert on.
3. You don't need to relaunch. The app checks every second for up to two minutes and starts listening as soon as access is granted. The panel then shows **Listening for ⌃⌘ click**. If it doesn't, open the panel again or click **Try Shortcut Again**.
4. The first time you use the wheel on a Finder selection, macOS asks whether RadialConvert may control **Finder**. Click **OK**. This lets it read which files are selected. If you refused, the wheel says that Automation access is missing. You can turn it back on in **System Settings › Privacy & Security › Automation › RadialConvert › Finder**.
5. Optionally, turn on **Open at Login** in the panel. If macOS asks for approval, it opens **System Settings › General › Login Items**.
6. The first time a job finishes after you closed the wheel, macOS asks to allow notifications. These "Conversion finished" banners reveal the new files when clicked.

> **Why Accessibility?** RadialConvert installs a session event tap so it can catch the modifier-click before Finder sees it. It consumes only that click and its release. Every other click and key passes through untouched.

---

## Using the wheel

### Opening it

Hold the shortcut modifiers (default **⌃⌘**, Control + Command) and **click a file or folder** in Finder, on the Desktop, in an icon view or in a list row.

- If the item you clicked is part of the current Finder selection, the **whole selection** is used.
- If you click an item outside the selection, only that item is used.
- If nothing is under the pointer and Finder is frontmost, Finder's current selection is used.

You can change the modifiers in the panel's shortcut picker: **⌃⌘**, **⌥⌘**, **⌃⌥** or **⌃⇧**.

### Choosing an action

The wheel shows up to **eight slices per page**, centered on the pointer. Several input methods work:

| Input | What it does |
|---|---|
| **Click a slice** | Runs that action, or opens it if it's a group (marked with **›**). |
| **Press-drag-release** | Keep the mouse button held after the modifier-click, drag toward a slice and release. That runs it in a single gesture. |
| **1 to 8** | Selects the slice with that number on the current page. |
| **Return / Enter** | Runs the highlighted slice. |
| **← ↑ / → ↓**, or **scrolling** | Turns to the previous or next page when there are more than eight actions. Dots under the wheel show the page. |
| **Centre button** | **Close** the wheel, go **Back** out of a group, or **Cancel** a running job. |
| **Esc** | Same as the centre button: Back inside a group, otherwise Close. |
| **Click outside** | Closes the wheel. |

### Groups

Some slices hold sub-choices so the first page stays uncluttered:

- **Convert ›** on images opens the list of target formats.
- **Shrink ›** on images offers Half Size, Fit 2048 px and, for JPEG, HEIC and AVIF, Compress.
- **Archive ›** (one item) or **Archive All ›** (several items) lists the archive formats. The format you used last comes first.

### While a job runs and after it finishes

- A progress ring shows how far the job has got. The centre button turns into **Cancel**.
- When the job finishes, a result pill shows the message (for example "Saved Photo.jpg", or "Compressed · Report.pdf · 2.1 MB smaller"). It also has two buttons:
  - **Reveal** selects the new files in Finder.
  - **Undo** moves the new files to the Trash. The originals are never changed.
- If you close the wheel while a job is still running, the job keeps going. You get a notification when it's done, and clicking it reveals the output.
- When some items in a batch fail, the pill shows a warning with the count instead of failing the whole job.

---

## Other ways to open the wheel

| Method | How |
|---|---|
| **Menu bar drop** | Drag files onto the RadialConvert menu bar icon. The wheel opens for them. |
| **Finder right-click** | Select files, right-click, then choose **Quick Actions › Open in RadialConvert** (on some setups it's under **Services**). If it's missing, enable it in **System Settings › Keyboard › Keyboard Shortcuts › Services › Files and Folders**. |
| **Open Convert Wheel** | The button in the menu bar panel opens the wheel at the pointer for the current Finder selection. |
| **Convert Clipboard** | In the panel. If you copied files in Finder (⌘C), the wheel opens for them. If you copied an image, such as a screenshot taken with ⌃⇧⌘4, it is first saved as `Pasted Image.png` and the wheel opens for that. The image goes to your **Save to** folder, or Downloads. |

---

## The menu bar panel

Click the menu bar icon to open it.

| Control | Purpose |
|---|---|
| Status line | **Listening for ⌃⌘ click**, or why the shortcut isn't running. Below it is the latest result message. |
| **Remove Location When Converting** | Converted, resized and compressed photos leave out GPS data. Other metadata is kept. |
| **Open at Login** | Registers the app as a login item. |
| **Get RadialConvert x.y.z…** | Appears when a newer release exists. Opens its download page. |
| **Open Convert Wheel** | Opens the wheel at the pointer for the Finder selection. |
| **Convert Clipboard** | See [above](#other-ways-to-open-the-wheel). |
| **Save to** | **Beside the Original** (default), or **Choose Folder…** to send every output to one folder. |
| **Helper Tools: n of 7 installed** | Lists optional tools, what each adds, and whether it's installed. Choosing a missing Homebrew tool copies its `brew install …` command so you can paste it into Terminal. Choosing RAR opens rarlab.com. |
| **Enable Shortcut… / Try Shortcut Again** | Shown when Accessibility access is missing or the event tap couldn't start. |
| Shortcut picker | ⌃⌘, ⌥⌘, ⌃⌥ or ⌃⇧ click. |
| **Check for Updates** | Checks right away and reports the result. The app also checks quietly at launch, at most once a day. |
| **Quit** | Quits RadialConvert. |

---

## Actions by file type

The wheel adapts to what you click. Actions that need a missing tool or an unsupported OS codec are hidden.

### Images (PNG, JPEG, HEIC, TIFF, BMP, GIF, WebP, AVIF, and more)

| Action | Result |
|---|---|
| **Convert › PNG / JPEG / HEIC / TIFF / BMP / GIF / WEBP / AVIF** | A new file in that format. EXIF, color profile and orientation are kept, and the rotation is baked into the pixels so every viewer shows it upright. Animated GIFs and multi-page TIFFs keep every frame when the target is GIF or TIFF. WebP and AVIF are written natively when macOS can encode them, otherwise with ffmpeg. |
| **PDF** | A one-page PDF. The paper is turned to match the image and the image is scaled to fit. Paper is Letter in US regions and A4 elsewhere. Any text in the image is added as an invisible layer, so you can search and copy it. |
| **PDF No Margin** | A PDF page exactly the size of the image at its resolution. A Retina screenshot keeps its on-screen size. |
| **Extract Text** | A `.txt` file of the text recognized on device with Vision. |
| **Remove BG** | `Name-cutout.png` with the background removed, using Vision's subject lifting on device. |
| **Remove Location** | A copy without GPS data. All other metadata is kept. |
| **Shrink › Half Size** | `Name-half` in the same format, at half the width and height. |
| **Shrink › Fit 2048 px** | `Name-2048px` with the longest side scaled down to 2048 px. Images are never scaled up: smaller ones are left alone. |
| **Shrink › Compress** | `Name-compressed`, a smaller JPEG, HEIC or AVIF at a lower quality setting. |

**SVG** files are rendered by AppKit and can become PNG, JPEG, HEIC, TIFF, AVIF, or a **vector** PDF.

### PDFs

| Action | Result |
|---|---|
| **PNG Pages / JPEG Pages** | One image per page at 2× resolution, named `Name-1.png`, `Name-2.png` and so on. |
| **Split Pages** | One PDF per page, named `Name-1.pdf` and so on. |
| **Rotate** | A copy turned a quarter turn clockwise (`Name-rotated.pdf`). Links and text survive. |
| **Compress** | Images recompressed as JPEG at screen resolution through PDFKit, with no external tools. The copy is kept only if it's smaller. Otherwise you're told it's already as small as it gets. |
| **Extract Text** | Uses each page's text layer. Pages without one, such as scans, go through on-device OCR. |

### Several images and/or PDFs

| Action | Result |
|---|---|
| **Combine PDF** | One PDF made from all of them in Finder's name order. It is named after their folder (`Receipts.pdf`), or `Combined.pdf` when the files sit loose on the Desktop, in Downloads or in Documents. JPEGs are embedded without re-encoding. HEIC and AVIF are stored as JPEG to keep the PDF small. Every page of a multi-page TIFF is included, and text in images becomes searchable. |

### Audio (MP3, WAV, AIFF, FLAC, M4A, and other formats macOS recognizes)

| Action | Needs |
|---|---|
| **M4A, WAV, AIFF, FLAC** | Nothing, uses AVFoundation. The file's own format is left out of the list. |
| **MP3** | ffmpeg |
| **Trim Silence** | ffmpeg. Removes silence at the start and end. |

### Video (MP4, MOV, M4V, MKV, WebM, AVI)

| Action | Needs |
|---|---|
| **MP4, MOV** | Nothing for formats AVFoundation can export. ffmpeg otherwise. |
| **Audio** | Saves the soundtrack as M4A. |
| **WEBM** | ffmpeg |
| **GIF** | ffmpeg. A two-pass palette at 12 fps, at most 640 px wide, looping. |
| **Extract Frame** | A poster JPEG. |
| **Contact Sheet** | 12 timestamped frames in a 4 × 3 grid. |

### Text (TXT, MD, RTF, HTML)

Convert to any of **TXT, RTF, HTML or PDF**, except the file's own format. Markdown (CommonMark with GitHub tables, task lists and strikethrough) is rendered with sized headings (levels 1 and 2 underlined), nested ordered, bulleted and task lists, block quotes with a side bar, boxed code blocks, tables with a shaded header row, borders, column alignment and columns sized to their content, horizontal rules as dividers, emphasis, inline code and links. Images next to the Markdown file are embedded, scaled to fit; images on the web are not downloaded, so their description is shown instead.

PDFs are paginated on Letter or A4 paper with 1-inch margins and numbered pages. Pages break between lines, never through a table row or an image, and a heading never sits alone at the foot of a page. Links stay clickable. TXT output of Markdown keeps list markers and puts a table's cells on one line, separated by tabs.

### Apps (`.app` bundles, one at a time)

| Action | Result |
|---|---|
| **Show Contents** | Opens the bundle's `Contents` folder. |
| **Copy Bundle ID** | Copies something like `com.apple.Safari` to the clipboard. |
| **Extract Icon** | Saves the app icon as a PNG. |
| **Signature** | Shows `codesign -dv` details: the signing authority, team ID and identifier. |

### Anything (files, folders, mixed selections)

**Archive ›** or **Archive All ›** is always offered. See [Archives](#archives-creating-and-extracting).

### Mixed selections

With several files selected, the wheel shows only the actions **every** item supports. A JPEG and an MP4 share only GIF. A TXT and an RTF share only HTML. Archive All is always there. Combine PDF appears when every item is an image or a PDF. App actions appear only when exactly one item is selected.

---

## Archives: creating and extracting

### Creating archives

**Archive ›** packs one item. **Archive All ›** packs a selection into one archive, named after the items' folder. Finder clutter such as `._*` AppleDouble files and `.DS_Store` is left out.

| Format | Tool | Always available? |
|---|---|---|
| ZIP | `bsdtar` (built in) | Yes |
| 7Z | `bsdtar` | Yes |
| DMG | `hdiutil` (built in) | Yes |
| TAR.GZ, TAR.XZ, TAR.BZ2, TAR | `bsdtar` | Yes |
| TAR.LZ, TAR.LZMA, TAR.Z | `bsdtar` | Yes |
| CPIO, XAR, ISO | `bsdtar` | Yes |
| TAR.ZST | `bsdtar` + `zstd` | Only once `brew install zstd` is done |
| TAR.LZ4 | `bsdtar` + `lz4` | Only once `brew install lz4` is done |
| RAR | RARLAB `rar` | Only once `rar` is in `/usr/local/bin` |

The format you used last moves to the front of the list.

### Extracting archives

Click an archive and choose **Extract**. Like Archive Utility, an archive holding a single top-level item comes out as that item next to the archive. An archive with several items goes into a folder named after it.

**Built in (libarchive / `bsdtar`):**
ZIP and ZIPX, 7Z, RAR 4 and 5, TAR in any compression, ISO, DMG, CPIO, XAR and PKG, CAB, LHA, AR and DEB, RPM, WARC, and ZIP-based formats (JAR, APK, IPA, EPUB, WHL). Single compressed files work too: `.gz`, `.bz2`, `.xz`, `.Z`. Apple **XIP** files open with the built-in `xip`.

**With helper tools:**

| Tool | Adds |
|---|---|
| `unar` (The Unarchiver's open-source engine, XADMaster, LGPL) | StuffIt, BinHex, Compact Pro, ACE, ARJ, ARC, ZOO, ALZip, MSI, NRG, MDF and CDI disc images, Amiga disks, and **split archives** (`.r00`, `.z01`, `.001`). It also takes over when libarchive can't read a file. 7-Zip or `unrar` also work as fallbacks. |
| `zstd`, `lz4` | Single `.zst` and `.lz4` files |
| `lzip` | Single `.lz` files |
| `xz` | Single `.lzma` files |

**Behavior that matches Archive Utility and The Unarchiver:**

- **Quarantine is kept.** Files extracted from a downloaded archive keep its quarantine flag, so Gatekeeper still checks them.
- **Folder dates.** A folder made to hold several items carries the archive's date.
- **Password-protected archives** produce one clear message instead of a raw tool error. Password entry isn't supported.
- **Windows ZIP file names.** Names that aren't UTF-8 are decoded in the code page they were written in: Japanese (CP932), Simplified Chinese (GB18030), Korean (CP949), Traditional Chinese (Big5) or Western (CP437), guessed from the bytes. Korean and Chinese names can be byte-for-byte identical. In that case your Mac's language settles the tie.
- **Safety.** Extraction never writes outside the destination folder.

---

## Optional helper tools

RadialConvert works without any extra software. These tools add formats. The **Helper Tools** menu shows which ones are installed. The app looks in `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin` and `/bin`, and checks again each time you open the panel, so you don't need to relaunch after installing one.

| Tool | Adds | Install |
|---|---|---|
| **ffmpeg** | MP3, WebM, GIF, Trim Silence, more video formats, and WebP/AVIF where macOS can't encode them | `brew install ffmpeg` |
| **unar** | StuffIt, ACE, ARJ, MSI, split archives, and more | `brew install unar` |
| **zstd** | TAR.ZST archives, `.zst` files | `brew install zstd` |
| **lz4** | TAR.LZ4 archives, `.lz4` files | `brew install lz4` |
| **lzip** | Single `.lz` files | `brew install lzip` |
| **xz** | Single `.lzma` files | `brew install xz` |
| **rar** | Creating RAR archives | Download "RAR for macOS" from [rarlab.com](https://www.rarlab.com/download.htm) and copy its `rar` binary to `/usr/local/bin` |

To install every Homebrew tool at once:

```bash
brew install ffmpeg unar zstd lz4 lzip xz
```

For RAR: `rar` is RARLAB's shareware. Homebrew's `rar` cask is disabled because its binary fails Gatekeeper. `/usr/local/bin` is owned by root, so copying into it needs `sudo`. For example, after unpacking RARLAB's download in `~/Downloads`:

```bash
sudo mkdir -p /usr/local/bin && sudo cp ~/Downloads/rar/rar /usr/local/bin/
```

If macOS blocks `rar` the first time, allow it in **System Settings › Privacy & Security**. Extracting RAR files needs none of this, because it's built in.

---

## Shortcuts app actions

RadialConvert adds these actions to the **Shortcuts** app. Each takes files and returns the files it made, so you can chain them:

| Action | Input | Options |
|---|---|---|
| **Convert Files** | Any files | Format: PNG, JPEG, HEIC, PDF, PDF (No Margin), TIFF, GIF, MP4, MOV, M4A, MP3, WAV, Plain Text, HTML, RTF |
| **Combine into PDF** | Images and PDFs | |
| **Remove Location from Photos** | Images | |
| **Compress Files** | Any files or folders | Archive format: ZIP, 7Z, RAR, DMG, TAR.GZ, TAR.XZ, TAR.BZ2, TAR, TAR.ZST, TAR.LZ4, TAR.LZ, TAR.LZMA, TAR.Z, CPIO, XAR, ISO. If a format needs a missing tool, the error says what to install. |
| **Extract Archives** | Archives | |

Siri phrases include "Convert files with RadialConvert" and "Make a PDF with RadialConvert". Files that another action passes in as data, rather than files on disk, are written to a temporary folder first, and their results land there.

**When the actions appear:** macOS lists an app's Shortcuts actions only if the app is signed with an **Apple-issued certificate**, meaning one with a team ID. A free **Apple Development** certificate is enough: sign in with your Apple ID in **Xcode › Settings › Accounts**, and the build scripts pick it up automatically. With a self-signed certificate the actions are built but don't show up. The actions also need metadata that the build scripts generate with Xcode's `appintentsmetadataprocessor`, so Xcode must be installed when you build.

---

## Where output files go

- **By default, outputs are saved next to the original.** Originals are never modified or overwritten.
- **Name collisions:** if `Photo.jpg` already exists, the new file is `Photo 2.jpg`, then `Photo 3.jpg`, and so on.
- **Multi-file outputs** are numbered: `Report-1.png`, `Report-2.png`, …
- **Read-only source folders** (a mounted disk image, a locked share, a system folder) send outputs to **Downloads** instead. The result message says so.
- **Save to › Choose Folder…** sends every output to a single folder of your choosing. If that folder disappears, outputs go back to being saved next to the originals.
- **Undo** moves the outputs of the latest job to the Trash, so you can still restore them from there.

---

## Privacy

- **All processing is local.** Images, PDFs, audio, video and archives are handled by macOS frameworks or command-line tools on your Mac. Text recognition and background removal run on device with Vision.
- **The only network request** is the update check: an unauthenticated `GET` to `https://api.github.com/repos/ReVax-2007/RadialConvert/releases/latest`. It runs at launch at most once a day, and whenever you click Check for Updates. It sends nothing about you or your files. When you're offline it fails quietly.
- **No analytics, no telemetry, no accounts.**
- **Accessibility access** is used only to catch the chosen modifier-click and to find the Finder item under the pointer.
- **Automation (Finder) access** is used only to read the current Finder selection.
- **Remove Location** and the **Remove Location When Converting** setting let you share photos without GPS coordinates.

---

## Settings and stored data

Preferences are stored in the user defaults domain `com.radialconvert.app`:

| Key | Meaning |
|---|---|
| `shortcutModifiers` | `controlCommand`, `optionCommand`, `controlOption` or `controlShift` |
| `outputFolder` | Path of the **Save to** folder. Absent means save next to the original. |
| `removeLocationWhenConverting` | `true` or `false` |
| `lastArchiveFormat` | The archive format used last, shown first in the wheel |
| `lastUpdateCheck` | Date of the last successful automatic update check |

Inspect or reset them:

```bash
defaults read com.radialconvert.app
```

```bash
defaults delete com.radialconvert.app
```

Reset the privacy permissions so macOS asks again:

```bash
tccutil reset Accessibility com.radialconvert.app
```

```bash
tccutil reset AppleEvents com.radialconvert.app
```

---

## Troubleshooting

**The modifier-click does nothing.**
- Open the panel. If it says Accessibility access is needed, click **Enable Shortcut…** and turn RadialConvert on.
- If RadialConvert is already turned on but still doesn't work, the app may have been rebuilt or re-signed. macOS ties the grant to the app's signature. Remove RadialConvert from the Accessibility list with the **–** button, add it again, then click **Try Shortcut Again**. Builds with a stable signature keep the grant. See [Code signing](#code-signing-and-notarization).
- Check that you're holding the modifiers shown in the panel, for example ⌃⌘.
- Another app might be using the same modifier-click. Pick a different combination in the shortcut picker.

**The wheel opens but says Automation access is missing.**
Turn on **System Settings › Privacy & Security › Automation › RadialConvert › Finder**, or run `tccutil reset AppleEvents com.radialconvert.app` and try again so macOS asks.

**An action I expected isn't on the wheel.**
The wheel hides actions this Mac can't run. MP3, WebM and GIF need ffmpeg. RAR, TAR.ZST and TAR.LZ4 need their tools. WebP and AVIF output depend on the OS codecs or ffmpeg. Check **Helper Tools** in the panel. For several files, only the actions all of them share are shown.

**"Open in RadialConvert" is missing from the right-click menu.**
Enable it in **System Settings › Keyboard › Keyboard Shortcuts › Services**. You may need to log out and back in once after first installing the app.

**Shortcuts doesn't list RadialConvert's actions.**
The app has to be signed with an Apple-issued certificate (Apple Development or Developer ID) and built with Xcode installed. See [Shortcuts app actions](#shortcuts-app-actions).

**An archive won't extract.**
Install `unar` (`brew install unar`). It reads many formats libarchive can't, and split archives. Password-protected archives aren't supported. The app says so when it meets one.

**macOS says the app is damaged or can't be checked.**
The build wasn't notarized. Right-click the app and choose **Open**, or allow it in **System Settings › Privacy & Security**.

**Logs.** Problems are written to the unified log under the subsystem `com.radialconvert.app`:

```bash
/usr/bin/log show --last 1h --predicate 'subsystem == "com.radialconvert.app"'
```

To watch live:

```bash
/usr/bin/log stream --predicate 'subsystem == "com.radialconvert.app"'
```

---

## Building from source

RadialConvert is a Swift Package Manager executable. There's no Xcode project. Scripts wrap the build into a signed `.app`.

### Prerequisites

- macOS 26
- **Xcode 26** at `/Applications/Xcode.app`. Universal builds, the Shortcuts metadata processor and Swift Testing need it. The Command Line Tools alone are not enough. If Xcode is somewhere else, set `DEVELOPER_DIR`.
- Optional: the [helper tools](#optional-helper-tools), to try every action.

### Get the code

```bash
git clone git@github.com:ReVax-2007/RadialConvert.git
```

```bash
cd RadialConvert
```

### Development build (this Mac's architecture)

```bash
Scripts/package-app.sh
```

This script:
1. Builds in release mode with constant extraction for App Intents.
2. Quits any running RadialConvert.
3. Assembles `build/RadialConvert.app` with `Info.plist`, the icon and entitlements.
4. Generates the Shortcuts metadata.
5. Signs the app with hardened runtime, using the best identity it finds (see [signing](#code-signing-and-notarization)).

Then run it:

```bash
open build/RadialConvert.app
```

> **Tip:** create the self-signed "RadialConvert" certificate described below before your first build. Without it every rebuild is ad-hoc signed, and macOS silently drops the Accessibility grant each time.

`swift build` and `swift run` also work for compiling, but a bare binary has no bundle identifier. Notifications, services, login items and permissions only behave properly from the packaged `.app`.

### Release build (universal DMG)

```bash
Scripts/release.sh 0.2.0
```

The version is optional. It defaults to `CFBundleShortVersionString` in `Resources/Info.plist`. The script:

1. Runs the test suite.
2. Builds a **universal** (arm64 + x86_64) binary and checks it with `lipo`.
3. Assembles the app and generates the Shortcuts metadata.
4. Stamps the version, and a UTC timestamp `YYYYMMDDHHMM` as the build number.
5. Signs the app (hardened runtime) and builds a signed, compressed DMG with an **Applications** shortcut.
6. Notarizes and staples, when a Developer ID identity and notary credentials are available.
7. Verifies the signature, the DMG and the Gatekeeper assessment, and writes a SHA-256 checksum.

The output goes to `build/release/`: `RadialConvert.app`, `RadialConvert-<version>.dmg` and `RadialConvert-<version>.dmg.sha256`.

| Environment variable | Used by | Purpose |
|---|---|---|
| `SIGN_IDENTITY` | both scripts | Force a specific codesign identity (name or SHA-1) |
| `DEVELOPER_DIR` | both scripts | Xcode to build with (default `/Applications/Xcode.app/Contents/Developer`) |
| `NOTARY_PROFILE` | `release.sh` | `notarytool` keychain profile |
| `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID`, `NOTARY_PASSWORD` | `release.sh` | Notary credentials, the alternative to a profile (for CI). The password is app-specific. |

---

## Code signing and notarization

Both scripts share `Scripts/lib/signing.sh`. It picks the first available identity from:

1. `$SIGN_IDENTITY`, if set.
2. A valid **Developer ID Application** identity.
3. A valid **Apple Development** identity (free with an Apple ID in Xcode).
4. A local code-signing certificate named **"RadialConvert"**, even an untrusted one.
5. Otherwise an **ad-hoc** signature, with a warning.

**Why it matters:** macOS ties the Accessibility grant to the app's designated requirement. An ad-hoc signature changes with every build, so the grant is silently lost after each rebuild. A stable certificate keeps it.

**Create the local "RadialConvert" certificate (one time, free):**
1. Open **Keychain Access › Certificate Assistant › Create a Certificate…**
2. Name: `RadialConvert`. Identity Type: Self-Signed Root. Certificate Type: **Code Signing**.
3. Click **Create**. You don't need to mark it as trusted.

**Distributing to other Macs without Gatekeeper warnings** needs a **Developer ID Application** certificate and notarization. Store your notary credentials once:

```bash
xcrun notarytool store-credentials radialconvert --apple-id <apple-id> --team-id <team-id>
```

Then release:

```bash
NOTARY_PROFILE=radialconvert Scripts/release.sh 0.2.0
```

The DMG is submitted, stapled and validated. Without a Developer ID, the release is still signed but not notarized, and other Macs need right-click › Open the first time.

| Identity | Accessibility survives rebuilds | Shortcuts actions listed | Notarizable |
|---|---|---|---|
| Ad-hoc | No | No | No |
| Self-signed "RadialConvert" | Yes | No | No |
| Apple Development | Yes | Yes | No |
| Developer ID Application | Yes | Yes | Yes |

---

## Tests

The suite uses **Swift Testing** (about 100 tests, in `Tests/RadialConvertTests/ConversionTests.swift`). It covers image, PDF, audio, video, text and archive conversions end to end, output naming, wheel geometry, selection handling and helper-tool gating.

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

The Command Line Tools alone don't expose Swift Testing to SwiftPM, which is why the command points at Xcode.

To run one test or a group of tests:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter <name>
```

Some tests depend on optional tools and are skipped when the tool isn't installed. These include the ffmpeg tests (WebM, GIF, progress, cancellation) and the `unar` tests (split archives, BinHex). Install the [helper tools](#optional-helper-tools) for full coverage.

---

## Continuous integration and releases

### CI: `.github/workflows/ci.yml`

This runs on every push to `main`, on pull requests, and on demand.

- **Build and test** on `macos-26`: install ffmpeg, `swift build`, `swift test`, then `Scripts/package-app.sh`. If the job fails, crash reports are uploaded as an artifact.
- **Lint shell scripts** on Ubuntu: `shellcheck` over `Scripts/*.sh` and `Scripts/lib/*.sh`.

### Release: `.github/workflows/release.yml`

Push a tag such as `v0.2.0`, or run the workflow by hand with a version. A manual run builds the DMG but doesn't publish a release.

```bash
git tag v0.2.0 && git push origin v0.2.0
```

The workflow imports a signing certificate if one is configured, runs `Scripts/release.sh`, uploads the DMG and checksum as artifacts, and creates a GitHub Release in this repository, which is where the in-app update check and the Homebrew cask look.

Optional repository secrets:

| Secret | Purpose |
|---|---|
| `MACOS_CERTIFICATE` | Base64 of a `.p12` with a Developer ID Application certificate and key |
| `MACOS_CERTIFICATE_PASSWORD` | Password of that `.p12` |
| `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID`, `NOTARY_PASSWORD` | Notarization (app-specific password) |

Without the certificate secrets, the CI build is ad-hoc signed and not notarized.

After each release, update the Homebrew cask: put the new `version` and the `sha256` from the release's `.sha256` file into `Casks/radialconvert.rb` in [homebrew-radialconvert](https://github.com/ReVax-2007/homebrew-radialconvert), then run `brew audit --cask --online radialconvert`.

Builds up to 0.1.0 checked the old `ReVax-2007/RadialConvert-releases` repository for updates. 0.2.0 was published there as well, so those installs find it and move to this repository from then on.

Dependabot (`.github/dependabot.yml`) keeps the workflow actions up to date.

---

## Project layout and architecture

```
RadialConvert/
├── Package.swift                     SwiftPM manifest (macOS 26, Swift 6 tools, Swift 5 language mode)
├── Resources/
│   ├── Info.plist                    Bundle metadata, LSUIElement (menu bar only), Finder service
│   ├── RadialConvert.entitlements    Hardened runtime: Apple Events (to ask Finder for its selection)
│   ├── AppIcon.icns / AppIcon.iconset
├── Scripts/
│   ├── package-app.sh                Development build → build/RadialConvert.app
│   ├── release.sh                    Universal, signed, notarized DMG → build/release/
│   └── lib/
│       ├── signing.sh                Identity selection, assembly, signing, App Intents metadata
│       └── app-intents-protocols.json  Input to the Shortcuts metadata processor
├── Sources/RadialConvert/
│   ├── App/
│   │   ├── RadialConvertApp.swift    Entry point, status item, popover, Finder service, notifications
│   │   ├── AppModel.swift            App state, permissions, settings, menu bar panel (MenuBarView)
│   │   └── ShortcutsActions.swift    App Intents for the Shortcuts app
│   ├── Core/
│   │   ├── ClickInterceptor.swift    CGEvent tap: modifier-click, press-drag-release, Escape
│   │   ├── FinderSelectionResolver.swift  Item under the pointer (Accessibility) + Finder selection (osascript)
│   │   ├── ClipboardImporter.swift   Copied files, or a copied image saved as Pasted Image.png
│   │   ├── OutputNamer.swift         Output folder choice and collision-free names
│   │   ├── UpdateChecker.swift       Latest-release lookup and version comparison
│   │   └── Log.swift                 os.Logger categories (subsystem com.radialconvert.app)
│   ├── Converters/
│   │   ├── ConversionRouter.swift    Which actions a file gets, and performing them, singly or in batches
│   │   ├── PDFBuilder.swift          Images/text → PDF pages, Combine PDF, invisible OCR text layer
│   │   ├── MediaTools.swift          Audio conversion, Trim Silence, Extract Frame, Contact Sheet
│   │   ├── ArchiveTools.swift        Archive creation and extraction, tool routing, ZIP name encodings
│   │   └── MarkdownRenderer.swift    Markdown → styled text for RTF/HTML/TXT/PDF
│   ├── Services/
│   │   ├── CLIToolResolver.swift     Finds Homebrew/system executables; builds a PATH for child processes
│   │   └── HelperTool.swift          Registry of optional tools, what they add, and install hints
│   └── UI/
│       ├── RadialGlassWheel.swift    SwiftUI Liquid Glass wheel: slices, groups, pages, progress, result pill
│       ├── RadialPanelController.swift  Non-activating floating panel at the pointer
│       ├── StatusItemDropView.swift  Click and file-drop handling on the menu bar icon
│       └── WheelGeometry.swift       Angle/radius → slice hit testing
└── Tests/RadialConvertTests/ConversionTests.swift
```

### How a modifier-click becomes a converted file

1. **`ClickInterceptor`** runs a session-level `CGEvent` tap. When the left mouse button goes down with exactly the chosen modifiers held, it consumes that click and its matching release, and reports the point. Drag and release events also come through, which is what makes the press-drag-release gesture work.
2. **`FinderSelectionResolver`** uses the Accessibility API to find the Finder icon or list row under the pointer. If that item is part of Finder's selection, the whole selection is used, read with `osascript` off the main thread. Otherwise just that item is used. When nothing is under the pointer and Finder is frontmost, it falls back to the selection.
3. **`ConversionRouter.targets(for:)`** builds the action list from each file's `UTType` and extension, filtered to what this Mac can do: ImageIO's writable types, AVFoundation export types, and installed helper tools. For several files it intersects the lists and adds Combine PDF and Archive All.
4. **`RadialPanelController`** shows a non-activating floating `NSPanel` centered on the pointer, so Finder keeps focus. **`RadialGlassWheel`** draws the slices with spring animation, hover by angle and radius, haptics, pagination and keyboard input.
5. Choosing an action calls **`ConversionRouter.perform`**, or `performBatch` for several files, which runs up to four items at once with cancellation and progress. The work goes to ImageIO, PDFKit, AVFoundation, Vision, AppKit, `PDFBuilder`, `MediaTools` or `ArchiveTools`. External tools run as child processes with a PATH that includes Homebrew. Their output is drained on a background thread, so error messages are never lost.
6. **`OutputNamer`** picks where each output goes and a name that doesn't collide with existing files. The result returns to the wheel's pill (Reveal / Undo). If the wheel was already closed, it arrives as a notification instead.

---

## Known limitations

- **macOS 26 only.** The UI depends on Liquid Glass APIs.
- **Finder only.** The modifier-click resolves items in Finder windows and on the Desktop. In other apps, use the clipboard, a drop on the menu bar icon, or the Services menu.
- **No password support** for encrypted archives. You get a clear message instead.
- **RAR creation** needs RARLAB's shareware `rar`, which you install by hand.
- **Shortcuts actions** appear only in builds signed with an Apple-issued certificate.
- **Korean and Chinese legacy ZIP names** that share identical bytes are settled by the Mac's language setting, so they can occasionally decode in the wrong script.
- **Two AVFoundation video-frame tests** have been seen failing intermittently in full-suite runs ("Cannot Decode"). They pass when run on their own. The root cause isn't confirmed yet.

---

## License

RadialConvert is source-available, not open-source. You may use it, study it and modify it for yourself, but not redistribute it. See [LICENSE](LICENSE).

© 2026 Xavier Voet.
