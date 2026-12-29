---
name: update
description: Brings an existing PDF library up to date after PDFs were added, changed or removed. Use only when the user starts it with the command /library-hound:update.
disable-model-invocation: true
---

# Update a PDF library

If the user didn't start this themselves, by typing the command or picking it from the menu, stop here and tell them that `/library-hound:update` starts it.

1. **Find the library.** It is the folder that holds `manifest.csv` and `text`, usually `Library` inside the PDF folder. Look in the folder named after the command, then in the folder that is open now and one level below it. If you find several, ask which one. If you find none, ask "Where is your library?" and get the folder as the guide says under "The folder", and say that `/library-hound:build` makes a new one.
2. **Find the tools.** They are in `${CLAUDE_PLUGIN_ROOT}/skills/build/tools` (from this file: `../build/tools`). If you can't open that folder, use the copies of the guide and the script in the library folder.
3. **Read the guide** `Initialize_library_project.md` there: "First: explain and ask permission", "How to work", "Show how far you are" and "When the library already exists", then the steps that these refer to. Read `../build/SKILL.md` too: it says how to run the script here and what differs from the guide.
4. **Ask for permission** in two or three sentences and wait for a clear yes. The command is not the permission.
5. **Follow "When the library already exists"** to the end, including the tests and the report. If `check` lists removed PDFs, name them and ask once before you take them out, as the guide says. Then take them out everywhere: `finish` must end with `COMPLETE`, and every `note` about a removed document needs a look.

Keep the corrections in `plan.csv`, `layout.csv`, `page_numbers.csv` and `chapters.csv`, and everything in the map and the indexes that isn't about a changed or removed PDF.
