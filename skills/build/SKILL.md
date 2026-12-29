---
name: build
description: Builds a searchable library from a folder of PDFs, with a map, indexes and text copies that can be cited by page. Use only when the user starts it with the command /lib-hound:build, never because a request merely mentions PDFs.
disable-model-invocation: true
---

# Build a PDF library

If the user didn't start this themselves, by typing the command or picking it from the menu, stop here and tell them that `/lib-hound:build` starts it.

The full instructions are in `${CLAUDE_SKILL_DIR}/tools/Initialize_library_project.md` (that is `tools/Initialize_library_project.md` next to this file). Read that guide completely, in parts if it is long, and follow it from "First: explain and ask permission". The command is not the permission: explain, ask, and wait for a clear yes.

**Start step by step, as the guide says: first only the folder, then only the permission, then only the length of the answers.** One short message with one question each time, and wait for the answer before the next.

**Then show how far you are, all the way to the end,** as the guide says under "Show how far you are": the list of steps before you start, one line when a step begins, and one line with numbers about every two minutes.

Text after the command, if there is any, is the PDF folder or a wish for this library. Otherwise use the folder that is open now if it holds PDFs. If there is none, begin with the folder.

**What differs from the guide, because this is a plugin**

- You already have all the files. `Library_tools.ps1` and `lib_hound.py` are in the same `tools` folder as the guide. Don't ask the user for them.
- Write the script's full path in every command. Never write into the plugin's folder. The library goes where the guide says.
- "Being given this file" means that the user started this command.
- If the folder already has a library (`Library/plan.csv`), look whether it is finished. It is finished if `Library/settings.json` has the entry `finished`, which the last step writes. Then say that there is a library and follow the part "When the library already exists". Otherwise the work was interrupted: say so and ask "I found an unfinished library here. Shall I continue it?" `Yes, continue` · `No`. After a yes, repeat the last command: it keeps what is done. Don't ask again for what `progress.md` already answers.

**How to run the script**

| Where you run commands | Command |
| :--- | :--- |
| Windows | `powershell -NoProfile -ExecutionPolicy Bypass -File "FULL_PATH\Library_tools.ps1" make "PDF_FOLDER" "LIBRARY_FOLDER"` |
| Linux or macOS, also the workspace of Cowork and chat | `bash "FULL_PATH/run.sh" make "PDF_FOLDER" "LIBRARY_FOLDER"` |

`run.sh` takes the same commands and options as `Library_tools.ps1`, except `watch` and `pick`, and replaces the manual steps under "If you can't run the script". It brings the OCR file with it and downloads only PyMuPDF, from pypi.org.

**Cowork and chat**

- *A folder on the user's computer is connected:* the library belongs in that folder. If your commands can use the folder directly, work there. If they run in a workspace of your own, copy the PDFs into it with the app's tools and keep their subfolders, run the script there, and copy the `Library` folder and `CLAUDE.md` back after each step, because the workspace isn't kept. Leave out what is only for your work and is deleted at the end: `look`, `test`, `old`, `todo.md`, `headings.csv`, `layout_check.csv` and every file with `draft` in its name. `make` writes them again. While the pages are being read, also copy it back about every ten minutes, with its folder `build`: it holds the pages that are already read. If the folder on the computer can't be reached, for example because the computer sleeps or the app is closed, do what you can without it and try again. Copying back needs no question: do it and go on. If nothing is left to do, say that you need the computer awake and the Claude app open, and that the person should then write "continue". If the PDFs don't all fit, work in batches, as the guide says.
- *No folder can be connected:* you can only read PDFs that are attached. Say this in the permission message, and give the user the finished library folder as a zip file.
- Say in the permission message where the program runs. If it is a workspace of your own, say "in the cloud, with copies of your PDFs".
- If a download is blocked, name the address and tell the user that the setting is under Settings > Capabilities.
- In `Search_instructions.md`, `{{RUN}}` and the paths must work where the user will ask questions later, not only in your workspace. If that is their Windows PC, write the Windows command and the Windows paths.

When you finish, tell the user that they can simply ask their questions, best with the PDF folder open, that `/lib-hound:search` makes sure that you look in the library, and that `/lib-hound:update` brings the library up to date when PDFs change.
