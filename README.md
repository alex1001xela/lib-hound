# LibraryHound

<img src=".claude-plugin/icon.png" width="160" alt="A dog on a book points with its nose at another book">

Turns a folder of PDFs, scanned ones too, into a library that Claude can search quickly. Every answer comes with the document, the page and the exact words. It works for any subject.

## Install

**Claude Code:** type this in a session:

```
/plugin install library-hound --marketplace alex1001xela/library-hound
```

**Claude desktop app and claude.ai:** download the zip from [Releases](https://github.com/alex1001xela/library-hound/releases), then open **Customize > Plugins > Add > Upload plugin**.

## Use

| Command | What it does |
| :--- | :--- |
| `/library-hound:build` | Makes a library from a folder of PDFs. Claude explains it first and asks for permission |
| `/library-hound:update` | Brings the library up to date after PDFs were added, changed, moved or removed |
| `/library-hound:search your question` | Answers from the library. You don't need the command: Claude searches by itself when you ask about your PDFs |

Three examples:

- `/library-hound:build` with the folder of your PDFs added to the message
- "On which pages do my manuals explain how to reset the heating?"
- "Quote what the letters say about the house, in order of date."

In the Claude desktop app, add the folder with **+** > **Add folder** in the same message as the command.

Building uses a lot of your plan's allowance and can take from minutes to hours, depending on the number of pages. For big collections, Claude Code on your own computer is faster than chat.

## What it does on your computer

- **Your PDFs are never changed.** The plugin adds a folder `Library` next to them and a file `CLAUDE.md`, which tells Claude how to use the library in that folder. If you already have a `CLAUDE.md`, Claude asks before it adds anything.
- **It runs a script,** `Library_tools.ps1` on Windows and the same program through `run.sh` on Linux and macOS.
- **It downloads tools the first time.** On Windows: Python (nuget.org), PyMuPDF (pypi.org) and an English OCR file (raw.githubusercontent.com), about 40 MB. On Linux and macOS: only PyMuPDF. They go into the folder `.library-hound` in your home folder, which you can delete.
- **The script sends nothing to anyone.** Claude reads the pages it needs, as with any file you give it. In chat, copies of your PDFs are processed in Claude's cloud workspace.

## Good to know

- Scanned pages are read as English text.
- Use it only with PDFs that you may copy. The library contains their full text, so don't share it without permission.
- PDFs with a password are left out.
- **Tested so far:** the script on Linux. It should also work on Windows 10 and 11. macOS has not been tested.

## Help

Questions and problems: [open an issue](https://github.com/alex1001xela/library-hound/issues). Issues are public, so don't post text or file names from private PDFs.

## Licence

GNU Affero General Public License 3.0, see `LICENSE`. The plugin downloads [PyMuPDF](https://pymupdf.io/licensing), which has the same licence.

`skills/build/tools/eng.traineddata` is the English file of [tessdata_fast 4.1.0](https://github.com/tesseract-ocr/tessdata_fast/tree/4.1.0), unchanged, under the Apache License 2.0 (text in the file beside it).
