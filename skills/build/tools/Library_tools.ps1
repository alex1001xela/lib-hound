# Library_tools.ps1 - builds and searches a text library from a folder of PDFs.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File Library_tools.ps1 make "C:\My PDFs" "C:\My PDFs\Library"
#
# It gets its own Python, PDF reader and OCR, always the same versions, in the folder .library-hound in the
# user's home folder. It needs no administrator rights and changes nothing else on the computer: to remove
# everything, delete that folder. Then it runs the Python program at the end of this file.
#
#   setup            only get the tools
#   watch LIBRARY    the progress bar of a run that is going on
#   pick [TITLE]     only on Windows: a window to choose a folder in. It needs no tools and changes nothing
#   make, look, test, finish, search, page, pack, cut, check      see: Library_tools.ps1 --help
#
# Works in Windows PowerShell 5.1 and in PowerShell 7 on Windows, macOS and Linux.
# Exit codes: 0 done, 1 or 2 error or failed check, 3 not finished (run the same command again).

$PythonVersion  = '3.13.15'
$PythonSha256   = '05357887df50d3153efc681bdf432c321d3e2f9ce5788f99f4515b27e8fda0ac'
$PyMuPdfVersion = '1.28.2'
$RuntimeVersion = '14.51.36231'      # Microsoft C++ files that PyMuPDF needs on Windows
$OcrDataVersion = '4.1.0'            # Tesseract language file, always English
$OcrDataSha256  = '7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2'

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$OnWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
$Tools = if ($env:LIBRARYHOUND_HOME) { $env:LIBRARYHOUND_HOME }
    elseif ($OnWindows -and $HOME -match '[^\x20-\x7E]') { Join-Path $env:ProgramData 'library-hound' }     # OCR can't open its files under such a name
    else { Join-Path $HOME '.library-hound' }
$Packages = ''
$Words = @($args | ForEach-Object { [string]$_ })
if ($Words.Count -eq 0) { $Words = @('--help') }
$Action = $Words[0]

function Say($Text) { Write-Host "[setup] $Text" }

function Get-Download($Url, $File) {
    for ($try = 1; ; $try++) {
        try { Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile "$File.part"; break }
        catch {
            if ($try -ge 3) { throw "Download failed: $Url`n$($_.Exception.Message)" }
            Start-Sleep -Seconds (2 * $try)
        }
    }
    Move-Item -Force -LiteralPath "$File.part" -Destination $File
}

function Get-Sha256($File) { [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([IO.File]::ReadAllBytes($File))) -replace '-' }

# Runs a program quietly. Returns its output; $script:Code is its exit code.
function Invoke-Quiet($Exe, [string[]]$With) {
    $ErrorActionPreference = 'Continue'     # Windows PowerShell treats any text on stderr as an error
    $script:Code = 1
    try { $o = & $Exe @With 2>&1 | ForEach-Object { "$_" }; $script:Code = $LASTEXITCODE; $o } catch { "$_" }
}

# Windows: a private copy of Python from Microsoft's NuGet gallery, checked by its hash.
function Get-PrivatePython {
    $dir = Join-Path $Tools "python-$PythonVersion"
    $exe = Join-Path $dir 'tools\python.exe'
    if (Test-Path -LiteralPath $exe) { return $exe }
    Say "getting Python $PythonVersion (14 MB)"
    $zip = Join-Path $Tools 'python.zip'
    Get-Download "https://api.nuget.org/v3-flatcontainer/python/$PythonVersion/python.$PythonVersion.nupkg" $zip
    if ((Get-Sha256 $zip) -ne $PythonSha256) {
        Remove-Item -LiteralPath $zip
        throw 'The downloaded Python is not the expected file, so it was deleted. Try again later.'
    }
    $new = "$dir.new"
    if (Test-Path -LiteralPath $new) { Remove-Item -Recurse -Force -LiteralPath $new }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $new)
    if (Test-Path -LiteralPath $dir) { Remove-Item -Recurse -Force -LiteralPath $dir }
    for ($try = 1; ; $try++) {               # a virus scanner can hold the new files for a moment
        try { Move-Item -LiteralPath $new -Destination $dir; break } catch { if ($try -ge 5) { throw }; Start-Sleep -Seconds 2 }
    }
    Remove-Item -LiteralPath $zip
    return $exe
}

# macOS and Linux: the Python that is there.
function Get-SystemPython {
    foreach ($name in 'python3', 'python3.14', 'python3.13', 'python3.12', 'python3.11', 'python3.10', 'python') {
        if (Get-Command $name -CommandType Application -ErrorAction SilentlyContinue) {
            $v = Invoke-Quiet $name @('-c', 'import sys; print(sys.version_info >= (3, 10))')
            if ($Code -eq 0 -and "$v" -eq 'True') { return $name }
        }
    }
    throw 'Python 3.10 or later is needed. macOS: brew install python. Debian or Ubuntu: apt-get install python3 python3-pip.'
}

function Install-Packages($Python) {
    $test = @('-c', 'import pymupdf; print(pymupdf.VersionBind)')
    $env:PYTHONPATH = $Packages
    $v = Invoke-Quiet $Python $test
    if ($Code -eq 0 -and "$v" -eq $PyMuPdfVersion) { return }
    Say "getting the PDF reader with OCR, PyMuPDF $PyMuPdfVersion (20 MB)"
    $pip = @('-m', 'pip', 'install', '--disable-pip-version-check', '--no-input', '--only-binary', ':all:', '--no-deps', '--upgrade')
    if ($OnWindows) { $pip += "msvc-runtime==$RuntimeVersion" } else { $pip += @('--target', $Packages) }
    $log = Invoke-Quiet $Python ($pip + "pymupdf==$PyMuPdfVersion")
    if ($Code -ne 0) { throw "PyMuPDF could not be installed:`n$($log -join "`n")" }
    $v = Invoke-Quiet $Python $test
    if ($Code -ne 0) { throw "PyMuPDF does not start:`n$($v -join "`n")" }
}

# The language file for OCR: always English.
function Install-OcrData {
    $dir = Join-Path $Tools 'tessdata'
    $file = Join-Path $dir 'eng.traineddata'
    if (Test-Path -LiteralPath $file) { return }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Say 'getting the English OCR file (4 MB)'
    try {
        Get-Download "https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/$OcrDataVersion/eng.traineddata" "$file.new"
        if ((Get-Sha256 "$file.new") -ne $OcrDataSha256) { Remove-Item -LiteralPath "$file.new"; throw 'It is not the expected file.' }
        Move-Item -LiteralPath "$file.new" -Destination $file
    }
    catch { Say "not available, so scanned pages can't be read now. $($_.Exception.Message)" }
}

# The progress bar of a run that goes on somewhere else, for example started by an assistant.
function Show-Progress($Library) {
    $ProgressPreference = 'Continue'
    $file = Join-Path (Join-Path $Library 'build') 'progress.json'
    try { $Host.UI.RawUI.WindowTitle = 'LibraryHound' } catch { }
    Write-Host "Reading scanned pages for $Library"
    Write-Host 'You can close this window. The work goes on without it.'
    $quiet = 0
    while ($quiet -lt 10) {
        $p = $null
        try { $p = Get-Content -Raw -Encoding UTF8 -LiteralPath $file -ErrorAction Stop | ConvertFrom-Json } catch { }
        if ($p -and $p.state -ne 'running') { Write-Host $p.text; break }
        if ($p -and $p.percent -ge 100) { Write-Host $p.text; break }
        if ($p -and (Get-Process -Id $p.pid -ErrorAction SilentlyContinue)) {
            $quiet = 0
            Write-Progress -Activity 'LibraryHound' -Status $p.text -PercentComplete $p.percent
        }
        else { $quiet++ }
        Start-Sleep -Seconds 1
    }
    if ($quiet -ge 10) { Write-Host 'Nothing is running.' }
    Start-Sleep -Seconds 3
}

# Windows: opens the folder window of Explorer and returns the folder that the person chooses, or nothing.
$FolderWindow = @'
using System;
using System.Runtime.InteropServices;
public static class LibraryHoundFolderWindow {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] class FileOpenDialog { }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFileDialog {                               // the order of the methods is fixed by Windows
        [PreserveSig] int Show(IntPtr owner);
        void SetFileTypes(uint count, IntPtr types);
        void SetFileTypeIndex(uint index);
        void GetFileTypeIndex(out uint index);
        void Advise(IntPtr events, out uint cookie);
        void Unadvise(uint cookie);
        void SetOptions(uint options);
        void GetOptions(out uint options);
        void SetDefaultFolder(IShellItem item);
        void SetFolder(IShellItem item);
        void GetFolder(out IShellItem item);
        void GetCurrentSelection(out IShellItem item);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string name);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string name);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string title);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string text);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetResult(out IShellItem item);
    }
    [ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellItem {
        void BindToHandler(IntPtr context, ref Guid handler, ref Guid id, out IntPtr result);
        void GetParent(out IShellItem item);
        void GetDisplayName(uint form, [MarshalAs(UnmanagedType.LPWStr)] out string name);
    }
    public static string Show(IntPtr owner, string title) {
        IFileDialog window = (IFileDialog)(object)new FileOpenDialog();
        uint options; window.GetOptions(out options);
        window.SetOptions(options | 0x20 | 0x40 | 0x8);   // folders only, only real folders, keep the current directory
        window.SetTitle(title);
        int code = window.Show(owner);
        if (code == unchecked((int)0x800704C7)) return ""; // cancelled
        if (code != 0) Marshal.ThrowExceptionForHR(code);
        IShellItem item; window.GetResult(out item);
        string path; item.GetDisplayName(0x80058000, out path);
        return path;
    }
}
'@

function Select-Folder($Title) {
    if (-not $OnWindows) { throw 'pick works only on Windows. Ask for the folder instead.' }
    Add-Type -AssemblyName System.Windows.Forms
    $front = New-Object System.Windows.Forms.Form     # invisible, only to bring the window in front of the app
    $front.TopMost = $true; $front.ShowInTaskbar = $false; $front.Opacity = 0; $front.FormBorderStyle = 'None'
    $front.StartPosition = 'CenterScreen'; $front.Width = 1; $front.Height = 1
    try {
        $front.Show(); $front.Activate()
        try { Add-Type -TypeDefinition $FolderWindow; return [LibraryHoundFolderWindow]::Show($front.Handle, $Title) }
        catch {                                       # the older, simpler window
            $old = New-Object System.Windows.Forms.FolderBrowserDialog
            $old.Description = $Title; $old.ShowNewFolderButton = $false
            if ($old.ShowDialog($front) -eq 'OK') { return $old.SelectedPath }
            return ''
        }
    }
    finally { $front.Close() }
}

try {
    if ($Action -eq 'watch') {
        if ($Words.Count -lt 2) { throw 'watch needs the library folder' }
        Show-Progress $Words[1]
        exit 0
    }
    try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { }
    if ($Action -eq 'pick') {
        $title = 'Where are your PDFs?'; if ($Words.Count -gt 1) { $title = $Words[1] }
        $folder = Select-Folder $title
        if ($folder) { Write-Host "FOLDER: $folder" } else { Write-Host 'NOTHING CHOSEN' }
        exit 0
    }
    if ($OnWindows) { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 }
    New-Item -ItemType Directory -Force -Path $Tools | Out-Null
    $env:PYTHONHOME = $null; $env:PYTHONPATH = $null; $env:PYTHONNOUSERSITE = '1'
    if ($OnWindows) { $Python = Get-PrivatePython }
    else { $Python = Get-SystemPython; $Packages = Join-Path $Tools "packages-$PyMuPdfVersion" }
    if ('setup', 'make', 'look', 'test', 'cut' -contains $Action) { Install-Packages $Python }
    if ('setup', 'make' -contains $Action) { Install-OcrData }

    # The Python program is the text between the two marks at the end of this file.
    $all = [IO.File]::ReadAllText($PSCommandPath) -replace "`r`n", "`n"
    $from = $all.LastIndexOf("`n<#PYTHON`n") + 10
    $text = $all.Substring($from, $all.LastIndexOf("`nPYTHON#>") + 1 - $from)
    $program = Join-Path $Tools 'library_hound.py'
    if (-not (Test-Path -LiteralPath $program) -or [IO.File]::ReadAllText($program) -cne $text) {
        [IO.File]::WriteAllText($program, $text, (New-Object Text.UTF8Encoding $false))
    }
    if ($Action -eq 'setup') {
        $drive = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot((Resolve-Path -LiteralPath $Tools).ProviderPath))
        Say "ready: Python and PyMuPDF $PyMuPdfVersion in $Tools"
        Say "$([Environment]::ProcessorCount) processor cores, $([math]::Round($drive.AvailableFreeSpace / 1GB, 1)) GB free"
        exit 0
    }
    $env:LIBRARYHOUND_HOME = $Tools
    $env:LIBRARYHOUND_SCRIPT = $PSCommandPath
    $env:LIBRARYHOUND_ARGS = ConvertTo-Json -Compress -InputObject ([string[]]$Words)
}
catch {
    Write-Host "[setup] STOPPED: $($_.Exception.Message)"
    exit 1
}
$ErrorActionPreference = 'Continue'
& $Python $program
exit $LASTEXITCODE

<#PYTHON
#!/usr/bin/env python3
"""library_hound.py - turn a folder tree of PDFs into a searchable text library. Library_tools.ps1 runs it.

  make   PDFS LIB [--drop REGEX] [--max-minutes N] [--jobs N] [--add] [--remove PDF ...]
                                everything that needs no judgement: scan, OCR, text copies, drafts, page images
                                to check, and LIB/todo.md with what is left for the assistant. Run the same
                                command again after every correction, or when it says NOT FINISHED.
                                OCR is always English. --drop is remembered. --add: keep PDFs from earlier batches
                                --remove: take these PDFs out of the library and keep all others
  look   PDFS LIB PDF PAGE [PAGE ...]    page images with numbered boxes: the order in which the text was read
  test   PDFS LIB [--pages N] [--terms T ...] [--seed N]
                                random pages as images, every index entry against its pages, and searches
                                compared with a second method
  finish LIB [--checked] [--rules NAME ...] [--rules-dir DIR] [--append] [--no-index] [--copy DIR]
                                check that the library is complete, write the search instructions as CLAUDE.md
                                (or the names after --rules) into the main PDF folder, remove drafts and images, and
                                make a second copy. --append: add them to a file that has
                                other text. --no-index: the library has no Library_indexes.md on purpose
  search LIB TERM [TERM ...] [--all] [--word] [--doc NAME] [--count] [--width N]
                                every page with a term (--all: pages that have every term;
                                --word: whole words only; --count: totals per document)
  page   LIB DOC PAGE[-PAGE] [--pdf]     print pages (printed numbers; --pdf = PDF page numbers)
  pack   LIB DEST [--max-mb N] [--max-chars N] [--max-files N]
                                copy the library into files that fit an upload limit; search works on DEST too
  cut    PDFS DEST --max-mb N   copies of PDFs that are too big, in parts; citations keep the original file
  watch  LIB                    (PowerShell only) the progress bar of a run that is going on in another place
  check  PDFS LIB               PDFs added, removed, moved or changed since the last run

The assistant can write three files in LIB to correct a result: layout.csv (path,pages,order),
page_numbers.csv (path,pdf_page,printed) and chapters.csv (path,pdf_page,chapter). It can also edit plan.csv. Run make again after a change.
Exit codes: 0 done, 1 or 2 error or failed check, 3 not finished (run the same command again).
Needs Python 3.10+ and PyMuPDF, which also does the OCR. It never changes the PDFs.
"""
import argparse, bisect, contextlib, csv, hashlib, json, os, random, re, shutil, struct, sys, time, unicodedata
from collections import Counter, defaultdict
from concurrent.futures import FIRST_COMPLETED, ProcessPoolExecutor, wait as wait_for
from pathlib import Path
try: import pymupdf as M
except ImportError: M = None                                   # search, page, pack, check and finish work without it

PLAN = ["path", "document", "part", "pages", "mb", "sha1", "status", "note"]
MARK = re.compile(r"(?m)^==== \[(.*?) \| PDF page (\d+) \| (.*?)\] ====$|^#### DOCUMENT: (.*?) ####$")
NOTE = """> **To the assistant:** this file is part of a PDF library. Read `Search_instructions.md` in the library folder first and follow it, also on which sources you may use.
> In short: look a topic up in `Library_map.md` and `Library_indexes.md`. For every mention, search all the text copies.
> Cite the PDF file and the page from the marker above the text, not this file.

"""
DEADLINE = None
HOME = Path(os.environ.get("LIBRARYHOUND_HOME") or Path.home() / ".library-hound")             # Python, PyMuPDF and the OCR language file
TOUCH = 0.07                                                   # part of the letter size

class OutOfTime(Exception): pass
def tick():
    if DEADLINE and time.time() > DEADLINE: raise OutOfTime

def clock(s): s = int(s); return f"{s // 3600}:{s // 60 % 60:02d}:{s % 60:02d}" if s >= 3600 else f"{s // 60}:{s % 60:02d}"

class Progress:
    """A bar in a terminal, a line now and then in a log, and OUT/build/progress.json for 'watch' and for the assistant."""
    def __init__(self, out, what, total, unit, more=False):
        self.f, self.what, self.unit, self.more = Path(out, "build", "progress.json"), what, unit, more
        self.part = (load_json(self.f) or {}).get("part")            # [pages read, pages left] when a run was stopped by its time limit: count on from there
        self.n0 = self.part[0] if more and self.part and self.part[1] == total else 0
        self.n, self.total, self.t0, self.said, self.saved, self.tty = self.n0, total + self.n0, time.time(), time.time(), 0, sys.stdout.isatty()
        self.show()
    def step(self): self.n += 1; self.show()
    def show(self, state="running"):
        now = time.time(); last = state != "running" or self.n >= self.total; used = now - self.t0
        left = used / (self.n - self.n0) * (self.total - self.n) if self.n > self.n0 else None; pc = 100 * self.n // max(1, self.total)
        text = f"{self.what}: {self.n} of {self.total} {self.unit}, {pc}%" + ("" if self.n0 else f", {clock(used)} so far") + (f", about {clock(left)} left" if left else "")
        if self.more: self.part = [self.n, self.total - self.n] if self.n < self.total else None
        if self.tty: k = pc * 30 // 100; print(f"\r  [{'#' * k}{'.' * (30 - k)}] {text}   ", end="\n" if last else "", flush=True)
        elif last or now - self.said >= 20: self.said = now; print("  " + text, flush=True)
        if last or now - self.saved >= 1:
            self.saved = now
            try: save_json(self.f, dict(state=state, text=text, percent=pc, left=round(left or 0), pid=os.getpid(), time=now, part=self.part))
            except OSError: pass                                  # someone is reading it just now

def load_json(p):
    try: return json.loads(Path(p).read_text(encoding="utf-8"))
    except (OSError, ValueError): return None

def save_json(p, x):
    p = Path(p); p.parent.mkdir(parents=True, exist_ok=True); t = p.with_suffix(".tmp")
    t.write_text(json.dumps(x, ensure_ascii=False), encoding="utf-8"); os.replace(t, p)

def read_pdf(p, first=None):
    """(number of pages, text of each page); (0, []) if the file can't be opened."""
    try:
        with M.open(str(p)) as d:
            if d.needs_pass: return 0, []
            n = len(d); return n, [d[i].get_text() for i in range(min(n, first or n))]
    except Exception: return 0, []

def natural(s):
    return [int(x) if x.isdigit() else x.casefold() for x in re.split(r"(\d+)", str(s))]

QUOTES = str.maketrans("\u2018\u2019\u201c\u201d\u2013\u2014", "''\"\"--")
def flat(s):
    """One line: words split over a line end joined again, spaces collapsed."""
    return re.sub(r"\s+", " ", re.sub(r"(\w)-[ \t]*\n\s*(\w)", r"\1\2", s.replace("\u00ad", "")))

def norm(s):
    """Same form for text and query: flat, no accents, no case, straight quotes."""
    s = unicodedata.normalize("NFKD", flat(s).translate(QUOTES))
    return "".join(c for c in s if not unicodedata.combining(c)).casefold()

def where(k, x, word):
    """Position of k in x, or -1."""
    if not word: return x.find(k)
    m = re.search(rf"(?<!\w){re.escape(k)}(?!\w)", x); return m.start() if m else -1

def snippet(t, k, w, word):
    """The original text around the first hit (norm drops accents and case)."""
    t = flat(t); at, n = [], ""
    for i, c in enumerate(t):
        x = norm(c) if c != " " else " "; n += x; at += [i] * len(x)
    i = where(k, n, word)
    return "" if i < 0 else t[max(0, at[i] - w):at[i + len(k) - 1] + 1 + w]

def read_csv(p):
    with open(p, encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))

def write_csv(p, rows, cols):
    with open(p, "w", encoding="utf-8-sig", newline="") as f:
        w = csv.DictWriter(f, cols, extrasaction="ignore"); w.writeheader(); w.writerows(rows)

def sha1(p):
    h = hashlib.sha1()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""): h.update(b)
    return h.hexdigest()

def find_pdfs(root, out):
    root, out = Path(root).resolve(), Path(out).resolve()
    r = [p for p in root.rglob("*") if p.is_file() and p.suffix.lower() == ".pdf"
         and not any(x.startswith(".") for x in p.relative_to(root).parts)
         and out not in p.parents and not p.name.startswith("._")]
    return sorted(r, key=lambda p: natural(p.relative_to(root).as_posix()))

# ---------------------------------------------------------------- scan
def group_parts(rels):
    """'Book 1.pdf', 'Book 2.pdf' ... in one folder -> one document. Returns {rel: (document, part, note)}"""
    fam, res = defaultdict(list), {}
    for r in rels:
        stem = Path(r).stem.strip()
        m = re.match(r"^(.*?)[\s_\-.,(]*(?:part|pt|chunk|file)?[\s_\-.(]*(\d{1,4})\)?$", stem, re.I)
        if m and m[1]: fam[(Path(r).parent.as_posix(), m[1].strip().casefold())].append((int(m[2]), m[1].strip(), r))
        res[r] = (stem, "", "")
    for v in fam.values():
        n = sorted(x[0] for x in v)
        if len(v) < 2: continue
        if len(set(n)) == len(n) and n[0] <= 1 and n == list(range(n[0], n[0] + len(n))):
            for k, base, r in v: res[r] = (base, k, "joined by file number")
        else:
            for k, base, r in v: res[r] = (Path(r).stem, "", "numbered names, not joined: check")
    return res

def parts_of(root):
    """PDFs made by 'cut': {part path: (original path, first page, part number)}"""
    p = Path(root, "parts.csv")
    return {r["path"]: (r["original"], int(r["first_page"]), int(r["part"])) for r in read_csv(p)} if p.exists() else {}

def removals(names, old, rels):
    """The paths in plan.csv that --remove means. The name of a PDF that was cut stands for all its parts."""
    found = set()
    for n in (x.replace("\\", "/") for x in names or []):
        hit = {r for r, o in old.items() if r == n or o["note"].endswith("part of " + n)}
        if not hit: sys.exit(f"--remove: {n} isn't in plan.csv. Write the path as it is there. Nothing was changed.")
        if hit & set(rels): sys.exit(f"--remove: {n} is still in the PDF folder. Nothing was changed. To leave it out, set its status to skip in plan.csv.")
        found |= hit
    return found

def scan(a):
    pdfs = find_pdfs(a.root, a.out); root = Path(a.root).resolve(); cachef = Path(a.out, "build", "scan.json")
    rels = [p.relative_to(root).as_posix() for p in pdfs]; cache = load_json(cachef) or {}; cut = parts_of(root)
    old = {r["path"]: r for r in read_csv(Path(a.out, "plan.csv"))} if Path(a.out, "plan.csv").exists() else {}
    def one(t):
        p, r = t; st = p.stat(); c = cache.get(r)
        if c and c["size"] == st.st_size and c["mtime"] == st.st_mtime_ns: return
        n, t12 = read_pdf(p, 12); status = "ok" if n else "unreadable (damaged or password)"
        if n and sum(len(x.strip()) < 25 for x in t12) > 0.6 * len(t12): status = "scanned: needs OCR"
        cache[r] = dict(size=st.st_size, mtime=st.st_mtime_ns, pages=n, sha1=sha1(p), scan=status, auto=(c or {}).get("auto"))
    bar = Progress(a.out, "Looking at the files", len(rels), "PDFs")
    try:
        for t in zip(pdfs, rels): tick(); one(t); bar.step()
    except OutOfTime: bar.show("paused"); save_json(cachef, cache); return None
    out_ = removals(a.remove, old, rels); keep = [r for r in old if r not in set(rels) and r in cache and r not in out_] if a.add else []
    allr = sorted(rels + keep, key=natural); orig = {r: cut[r][0] if r in cut else r for r in allr}
    g = group_parts(sorted(set(orig.values()), key=natural)); rows = []; seen = {}; names = defaultdict(set)
    for r in allr:
        c = cache[r]; d, part, note = g[orig[r]]
        if r in cut: part = f"{part or 0}.{cut[r][2]:03d}"; note = (note + "; " if note else "") + "part of " + orig[r]
        rows.append(dict(path=r, document=d, part=str(part), pages=c["pages"], mb=round(c["size"] / 1e6, 1), sha1=c["sha1"], status=c["scan"], note=note))
        names[d.casefold()].add(Path(orig[r]).parent.as_posix())
    for r in rows:
        if r["sha1"] in seen: r["status"] = "duplicate of " + seen[r["sha1"]]
        else: seen[r["sha1"]] = r["path"]
        if len(names[r["document"].casefold()]) > 1:       # same title in two folders -> keep them apart
            r["document"] = f"{r['document']} ({Path(orig[r['path']]).parent.as_posix()})"
        auto = [r["document"], r["part"], r["status"]]; o = old.get(r["path"]); was = cache[r["path"]].get("auto")
        if o and was and [o["document"], o["part"], o["status"]] != was and o["sha1"] == r["sha1"]:
            r.update({k: o[k] for k in ("document", "part", "status")}, note=o["note"].replace("numbered names, not joined: check", "set by hand"))       # edited by hand: keep
        cache[r["path"]]["auto"] = auto
    save_json(cachef, {k: v for k, v in cache.items() if k in set(allr)}); write_csv(Path(a.out, "plan.csv"), rows, PLAN)
    S = load_json(Path(a.out, "settings.json")) or {}; gone = {**S.get("gone", {}), **{r: old[r]["document"] for r in old}}       # 'finish' looks for what is left of them
    S["gone"] = {r: d for r, d in gone.items() if r not in set(allr)}; save_json(Path(a.out, "settings.json"), S)
    say = []; docs = Counter(r["document"] for r in rows); pg = sum(int(r["pages"]) for r in rows); big = max(rows, key=lambda r: float(r["mb"]), default=None)
    print(f"{len(rows)} PDFs, {len(docs)} documents, {pg} pages, {sum(float(r['mb']) for r in rows):.0f} MB -> {a.out}/plan.csv")
    if big: print(f"  largest PDF: {big['mb']} MB ({big['path']}); scanned pages: {sum(int(r['pages']) for r in rows if 'OCR' in r['status'])}; "
                  f"text copies: very roughly {pg * 4.5 / 1000:.1f} MB")
    for d, n in list(docs.items())[:60]: print(f"  {d}: {n} file(s)")
    if len(docs) > 60: print(f"  ... and {len(docs) - 60} more, see plan.csv")
    for r in rows:
        if r["status"] != "ok" and "OCR" not in r["status"]: say.append(f"plan.csv: {r['path']} is left out: {r['status']}")
    odd = Counter(re.sub(r"[\s_\-.(]*\d+\)?$", "", r["document"]) for r in rows if "check" in r["note"])
    for d, n in odd.items():
        if n > 1: say.append(f"plan.csv: {n} numbered files named '{d} N' were kept separate (gaps or repeats in the numbers). One document or several?")
    other = Counter(p.suffix.lower() or "(none)" for p in root.rglob("*") if p.is_file() and p.suffix.lower() != ".pdf" and p.name != "parts.csv" and Path(a.out).resolve() not in p.parents)
    if other: print("  not PDFs, ignored:", dict(other))
    for k, v in (("new", set(allr) - set(old)), ("gone", set(old) - set(allr)), ("changed", {x["path"] for x in rows if x["path"] in old and old[x["path"]]["sha1"] != x["sha1"]})):
        if old and v: say.append(f"{len(v)} PDFs {k} since the last run: {', '.join(sorted(v, key=natural)[:20])}. Update the map and the indexes for them.")
    return say

# ---------------------------------------------------------------- page layout
def words_of(pg):
    """(width, height, words, turned words) of a page. A word is (x0, y0, x1, y1, text, size, bold)."""
    fl = M.TEXTFLAGS_WORDS; B = {b["number"]: b["lines"] for b in pg.get_text("dict", flags=fl)["blocks"] if "lines" in b}; ok, turned = [], []
    for x0, y0, x1, y1, t, b, l, _ in pg.get_text("words", flags=fl):
        ln = B.get(b, []); ln = ln[l] if l < len(ln) else None; sp = None
        if ln: sp = next((q for q in ln["spans"] if q["bbox"][0] - 1 <= (x0 + x1) / 2 <= q["bbox"][2] + 1), ln["spans"][0] if ln["spans"] else None)
        w = (x0, y0, x1, y1, t, sp["size"] if sp else y1 - y0, bool(sp and (sp["flags"] & 16 or "bold" in sp["font"].lower())))
        (ok if not ln or abs(ln["dir"][0]) > 0.9 else turned).append(w)
    return pg.rect.width, pg.rect.height, ok, turned

def rows_of(ws):
    """Words or pieces with about the same height on the page, top to bottom."""
    R = []
    for w in sorted(ws, key=lambda w: (w[1] + w[3]) / 2):
        c = (w[1] + w[3]) / 2; h = w[3] - w[1]
        if R and c - R[-1][0] < 0.45 * min(h, R[-1][1]): R[-1][2].append(w)
        else: R.append([c, h, [w]])
    return [sorted(r[2]) for r in R]

def twice(w, r):
    """Shadows and outlined letters are often drawn twice: is w covered by another word that has all its letters?"""
    def inside(a, b): b = iter(b); return all(c in b for c in a)
    return any(q is not w and (len(q[4]), q) > (len(w[4]), w) and
               min(w[2], q[2]) - max(w[0], q[0]) > (0.3 if w[4] == q[4] else 0.7) * (w[2] - w[0]) and min(w[3], q[3]) - max(w[1], q[1]) > 0.6 * (w[3] - w[1])
               and inside(flat(unicodedata.normalize("NFKD", w[4])), flat(unicodedata.normalize("NFKD", q[4]))) for q in r)

def pieces(ws):
    """Join neighbouring words of a line; a wide gap starts a new piece."""
    P = []
    for r in rows_of(ws):
        r = [w for w in r if not twice(w, r)]
        for w in r:
            q = P[-1] if P else None
            if q and q[7] is r and -0.3 * w[5] < w[0] - q[2] < 0.7 * max(6, min(w[5], q[5])):
                q[4] += ("" if w[0] - q[2] < TOUCH * min(w[5], q[5]) else " ") + w[4]          # touching letters: one word
                q[1] = min(q[1], w[1]); q[2] = max(q[2], w[2]); q[3] = max(q[3], w[3]); q[5] = max(q[5], w[5]); q[6] = q[6] and w[6]
            else: P.append([*w, r])
    return [tuple(q[:7]) for q in P]

def texty(S, W):
    """Does this side look like running text and not like the cells of a table?"""
    if len(S) < 3 or max(s[2] for s in S) - min(s[0] for s in S) < 0.14 * W: return False
    R = rows_of(S); n = sorted(len(" ".join(s[4] for s in r)) for r in R)
    return len(R) >= 3 and n[len(n) // 2] >= 12

def blocks(S, W, rule, depth=0):
    """Reading order: [(columns side by side, [piece, ...])]. Finds the best vertical gap, also when headings cross it."""
    want = int(rule[0]) if rule[:1].isdigit() else 0
    if len(S) < 6 or rule == "rows" or want == 1 or depth > 3: return [(1, S)]
    lo, hi = min(s[0] for s in S), max(s[2] for s in S); best = (0, 0, None)
    grid = [lo + (hi - lo) * k / 160 for k in range(16, 145)]
    if want: grid = [x for x in grid if any(abs(x - (lo + (hi - lo) * k / want)) < 0.06 * W for k in range(1, want))]
    run_, prev = 0, None
    for x in grid:
        cross = sorted((s[1] + s[3]) / 2 for s in S if s[0] < x - 0.5 and s[2] > x + 0.5); bands = defaultdict(lambda: ([], []))
        for s in S:
            if not (s[0] < x - 0.5 and s[2] > x + 0.5): bands[bisect.bisect(cross, (s[1] + s[3]) / 2)][s[0] >= x - 0.5].append(s)
        good = {k: b for k, b in bands.items() if (all(texty(q, W) for q in b) if not want else b[0] and b[1])
                and min(max(s[3] for s in b[0]), max(s[3] for s in b[1])) - max(min(s[1] for s in b[0]), min(s[1] for s in b[1])) > 20}
        score = sum(len(b[0]) + len(b[1]) for b in good.values()); run_ = run_ + 1 if score == prev else 1; prev = score
        if (score, run_) > best[:2]: best = (score, run_, x - (run_ - 1) / 2 * (hi - lo) / 160)
    if not best[0]: return [(1, S)]
    x = best[2]; cross = sorted([s for s in S if s[0] < x - 0.5 and s[2] > x + 0.5], key=lambda s: (s[1] + s[3]) / 2); ys = [(s[1] + s[3]) / 2 for s in cross]
    bands = [([], []) for _ in range(len(cross) + 1)]; out, wait = [], []
    for s in S:
        if s not in cross: bands[bisect.bisect(ys, (s[1] + s[3]) / 2)][s[0] >= x - 0.5].append(s)
    for i, b in enumerate(bands):
        if b[0] and b[1] and (want or (texty(b[0], W) and texty(b[1], W))):
            if wait: out.append((1, wait)); wait = []
            k = min(want - 1, max(1, round((x - lo) / (hi - lo) * want))) if want else 0        # columns left of the gap
            parts = [(q, f"{c} {rule[1:]}" if want else "auto") for q, c in zip(b, (k, want - k))]
            sides = [blocks(q, W, u, depth + 1) for q, u in (parts[::-1] if "rtl" in rule else parts)]
            n = sum(max(c for c, _ in q) for q in sides); out += [(n, q) for side in sides for _, q in side]
        else: wait += b[0] + b[1]
        if i < len(cross): wait.append(cross[i])
    return out + ([(1, wait)] if wait else [])

def layout(W, H, ws, turned, rule):
    """Text in reading order, what was found, and lines that could be headings."""
    S = pieces([w for w in ws if w[4].strip()]); B = blocks(S, W, rule) if S else []; text, heads, table = [], [], 0
    for _, q in B:
        last = None
        for r in rows_of(q):
            gap = [b[0] - a[2] for a, b in zip(r, r[1:])]; size = max(s[5] for s in r); table += len(r) > 2
            line = r[0][4] + "".join(("   " if g > 1.5 * size else " ") + s[4] for g, s in zip(gap, r[1:]))
            if last is not None and r[0][1] - last > 0.9 * size: text.append("")
            text.append(line); last = max(s[3] for s in r); heads.append([line, round(size, 1), all(s[6] for s in r), round(min(s[1] for s in r) / H, 2), id(q)])
        text.append("")
    if turned: text += ["", " ".join(w[4] for w in turned)]
    n = sorted({c for c, _ in B}); found = "+".join(map(str, n)) or "empty"
    garbled = len(re.findall(r"(\w{2,3}?)\1{2,}", "".join(text))) > 4
    return "\n".join(text).strip(), found + (" garbled" if garbled else "") + (" table" if table > 3 else "") + (" turned" if len(turned) > 25 else ""), heads

def join_heads(pages):
    """Keep only lines that are larger or bolder than the body text; join headings that run over several lines."""
    c = Counter()
    for h in pages:
        for t, z, *_ in h: c[z] += len(t)
    body = c.most_common(1)[0][0] if c else 0; out = []
    for h in pages:
        L, prev = [], None
        for k, (t, z, bold, y, q) in enumerate(h):
            big = z >= 1.18 * body or (bold and z >= 0.98 * body and len(t.split()) <= 12 and not t.endswith((".", ",", ";")))
            if not big or sum(x.isalpha() for x in t) < 3 or len(t) > 160: continue
            if prev is not None and k == prev + 1 and L[-1][3] == q and abs(L[-1][1] - z) < 0.06 * z and z >= 1.18 * body and len(L[-1][0]) < 90: L[-1][0] += " " + t
            else: L.append([t, z, y, q])
            prev = k
        out.append([[t, round(z / body, 2), y] for t, z, y, _ in L])
    return out

CHAPTER = re.compile(r"^(chapter|part|book|section|appendix|appendices|introduction|preface|foreword|index|glossary|contents|kapitel|teil|chapitre|partie|cap[i\u00ed]tulo|parte|\u03ba\u03b5\u03c6\u03ac\u03bb\u03b1\u03b9\u03bf|\u03bc\u03ad\u03c1\u03bf\u03c2|\u03b5\u03b9\u03c3\u03b1\u03b3\u03c9\u03b3\u03ae|\u03c0\u03b1\u03c1\u03ac\u03c1\u03c4\u03b7\u03bc\u03b1|\d+\.?\s|[ivxl]+\.\s)", re.I)

NO_TITLE = re.compile(r"(.*\.(jpe?g|jp2|png|tiff?|bmp|gif|pdf)|.*_(page|image|img|scan)_?\d+|(page|image|img|scan|seite)[\s_-]*\d+|\d{1,3})\s*", re.I)

def structure(d, C, rs, src, labels, pages):
    """Rows for headings.csv, chapters_draft.csv and layout_check.csv of one document."""
    H, D, K, i = [], [], [], 0; at = lambda i: dict(document=d, path=rs[src[i][3]]["path"], pdf_page=src[i][4], printed=labels[i])
    marks, heads, found, n = [], [], [], len(pages)
    for c in C:
        marks += [(i + p - 1, l, t) for l, t, p in c["toc"] if 0 < p <= len(c["pages"]) and not NO_TITLE.fullmatch(t)]
        heads += [(i + k, z, t, y) for k, h in enumerate(c["heads"]) for t, z, y in h]; found += c["found"]; i += len(c["pages"])
    edge = defaultdict(set)                                    # running headers often name the chapter
    for i, t in enumerate(pages):
        L = [y.strip() for x in t.splitlines() if x.strip() for y in re.split(r"\s{3,}", x)]
        for x in L[:3] + L[-3:]:
            x = re.sub(r"^\d+\s+|\s+\d+$", "", x)
            if sum(c.isalpha() for c in x) > 3 and len(x) < 90: edge[x].add(i)
    runs = {x: v for x, v in edge.items() if len(v) >= 3}; seen = Counter(t for _, _, t, _ in heads)
    H += [dict(at(i), kind="bookmark", level=l, size="", text=t) for i, l, t in marks]
    H += [dict(at(i), kind="heading", level="", size=z, text=t) for i, z, t, y in heads if t not in runs and seen[t] <= max(3, 0.05 * n)]
    H += [dict(at(min(v)), kind="running header", level="", size="", text=f"{x} (on {len(v)} pages, PDF page {src[min(v)][4]} of {src[min(v)][0]} to {src[max(v)][4]} of {src[max(v)][0]})") for x, v in runs.items() if len(v) < 0.9 * n]
    top = [(i, t) for i, l, t in marks if l == 1]
    if len(top) < 3: top = [(i, t) for i, l, t in marks if l <= 2]
    if len(top) >= 3: D = [dict(at(i), chapter=t, source="bookmark") for i, t in top]
    else:
        good = [h for h in heads if h[2] not in runs and seen[h[2]] <= 3 and h[3] < 0.6]; z = sorted({h[1] for h in good}, reverse=True)
        big = next((q for q in z if sum(h[1] >= q for h in good) >= 3), 99)
        D = [dict(at(i), chapter=t, source="large heading" if q >= big else "chapter word") for i, q, t, y in good if q >= big or (CHAPTER.match(t) and q >= 1.3)]
    kinds = defaultdict(list)
    for i, f in enumerate(found):
        if f != "empty": kinds[f].append(i)
    for f, v in sorted(kinds.items(), key=lambda kv: ("garbled" not in kv[0], -len(kv[1]))):
        for i in v[:12] if "garbled" in f else dict.fromkeys([v[len(v) // 3], v[2 * len(v) // 3]]):
            K.append(dict(at(i), found=f, pages_like_this=len(v), check="letters drawn several times: use OCR for these pages" if "garbled" in f else "table or grid: is it read across?" if "table" in f else "turned text" if "turned" in f else "columns and single lines mixed" if "+" in f else "sample"))
    return H, D, K[:24]

def rules_for(out, r):
    """layout.csv, written by the assistant: path or document or *, pages, order (auto, 1, 2, 3, 4, rows, raw, ocr; add rtl for right to left)"""
    f = Path(out, "layout.csv"); R = {}
    for x in read_csv(f) if f.exists() else []:
        if x["path"] not in ("*", r["path"], r["document"]): continue
        for a in (x.get("pages") or "all").replace(" ", "").split(","):
            lo, _, hi = a.partition("-")
            for k in range(1, int(r["pages"]) + 1):
                if a in ("all", "") or int(lo) <= k <= int(hi or lo): R[k] = x["order"].strip() or "auto"
    return {str(k): v for k, v in R.items() if v != "auto"}

def read_layout(p, rules):
    P, F, H = [], [], []
    with M.open(str(p)) as d:
        for i, pg in enumerate(d):
            u = rules.get(str(i + 1), "auto"); t, f, hd = layout(*words_of(pg), u)
            P.append("" if u.startswith("ocr") else pg.get_text() if u == "raw" else t); F.append(f); H.append(hd)
        return dict(pages=P, found=F, heads=join_heads(H), toc=[x[:3] for x in d.get_toc()])

def ocr_order(rule): return rule[3:].strip() or "auto" if rule.startswith("ocr") else rule

def ocr_text(o, rule):
    """Text of a scanned page from its words (kept in OUT/build), in reading order. Empty if it is only noise from a picture."""
    t, f, _ = layout(o[0], o[1], [tuple(w) for w in o[2]], [], ocr_order(rule))
    return (t, f) if len(re.findall(r"[^\W\d_]{3,}", t)) >= 5 else ("", "empty")

# ---------------------------------------------------------------- build
def candidates(text):
    """{number: weight} for numbers that could be the printed page number: 1 at the top or bottom of the text, less in the middle."""
    L = [y.strip() for x in text.splitlines() for y in re.split(r"\s{3,}", x.strip()) if y.strip()]; c = {}
    for i, x in enumerate(L):
        m = re.fullmatch(r"[-\u2013\u2014|\[(\s]*(\d{1,4})[-\u2013\u2014|\])\s]*", x) or re.fullmatch(r"(\d{1,4})(?:\s+\1)+", x)        # also when it is drawn twice
        if m: c[int(m[1])] = max(c.get(int(m[1]), 0), 1 if i < 3 or i >= len(L) - 3 else 0.5)
    for x in L[:3] + L[-3:]:
        if len(x) < 90:
            for m in (re.match(r"(\d{1,4})\s+\D", x), re.search(r"\D\s(\d{1,4})$", x),
                      re.search(r"(?:page|p\.|\u03c3\u03b5\u03bb\.?|seite|p\u00e1gina)\s*(\d{1,4})", x, re.I)):
                if m: c[int(m[1])] = 1
    return c

def offsets(C, need):
    """Printed number minus position, for each page. Numbers count on from page to page, so the best few unbroken
    stretches over the whole PDF win, and a misread number or a number from a table can't start a stretch of its own."""
    support = Counter(k - i for i, c in enumerate(C) for k in c); states = [o for o, s in support.most_common(80) if s >= need] + [None]
    start = need - 0.5; score = {o: 0 if o is None else -start for o in states}; back = []
    for i, c in enumerate(C):
        best = max(states, key=score.get); top = score[best]; came, new = {}, {}
        for o in states:
            jump = top - (0 if o is None else start); came[o] = o if score[o] >= jump else best
            new[o] = max(score[o], jump) + (0 if o is None else c.get(i + o, 0))
        back.append(came); score = new
    o = max(states, key=score.get); path = []
    for came in reversed(back): path.append(o); o = came[o]
    return path[::-1]

def printed(pages, fixed=()):
    """Printed number per page: 'p12' = seen on the page or set by hand, '~p12' = worked out from its neighbours.
    fixed: (PDF page, number) from page_numbers.csv, valid from that page on."""
    n = len(pages); C = [candidates(t) for t in pages]; need = 2 if n < 8 else 3; off = offsets(C, need); out = ["unnumbered"] * n; i = 0
    while i < n:
        j = i
        while j < n and off[j] == off[i]: j += 1
        seen = [k for k in range(i, j) if off[i] is not None and k + off[i] in C[k]]
        if len(seen) >= need:                                  # many numbers in one stretch: the pages before and after belong to it too
            reach = n if len(seen) >= 10 else 3
            lo = max(i, seen[0] - reach) if i == 0 else seen[0]; hi = min(j, seen[-1] + reach + 1) if j == n else seen[-1] + 1
            for k in range(lo, hi):
                if k + off[i] > 0: out[k] = f"{'' if k in seen else '~'}p{k + off[i]}"
        i = j
    for i in range(n):
        rule = max((x for x in fixed if x[0] <= i + 1), default=None)
        if rule and rule[1] != "auto": out[i] = f"p{rule[1] + i + 1 - rule[0]}" if rule[1] else "unnumbered"
    return out

def number_rules(out):
    """page_numbers.csv, written by the assistant: path, pdf_page, printed (a number, none or auto). {path: [(PDF page, number)]}"""
    f = Path(out, "page_numbers.csv"); R = defaultdict(list)
    for x in read_csv(f) if f.exists() else []:
        v = x["printed"].strip().lower()
        if v not in ("", "none", "auto") and not v.isdigit(): sys.exit(f"page_numbers.csv: '{x['printed']}' isn't a number, none or auto")
        R[x["path"]].append((int(x["pdf_page"]), "auto" if v == "auto" else int(v) if v.isdigit() else 0))
    return R

def number_doubts(path, labels, fixed):
    """What the assistant should check: places where the numbers don't count on, and pages without a number.
    What page_numbers.csv settles is left out."""
    starts = {p for p, _ in fixed}; settled = lambda page: max((x for x in fixed if x[0] <= page), default=(0, "auto"))[1] == 0
    say = []; have = [(i, num(x)) for i, x in enumerate(labels) if num(x)]
    if not have: return [f"page numbers: none found in {path}. If its pages have numbers, set them in page_numbers.csv."] if len(labels) > 12 else []
    jumps = [(i, j) for (i, a), (j, b) in zip(have, have[1:]) if b - a != j - i and not any(i + 1 < p <= j + 1 for p in starts)]
    def why(i, j):                                            # more numbers than pages: usually a page that is missing from the scan
        n = num(labels[j]) - num(labels[i]) - (j - i)
        return f" ({n} printed page{'s' * (n > 1)} may be missing from the PDF there)" if 0 < n < 9 else ""
    if jumps: say.append(f"page numbers: {path} doesn't count on between PDF pages {', '.join(f'{i + 1} and {j + 1}{why(i, j)}' for i, j in jumps[:10])}. Look at the pages in between, find the one where the count changes, and give its number in page_numbers.csv.")
    gap = [i + 1 for i, x in enumerate(labels) if not num(x) and i > have[0][0] and not settled(i + 1)]
    if gap: say.append(f"page numbers: {path} has none on PDF pages {ranges(gap)}. Set them in page_numbers.csv if the pages have numbers.")
    return say

def ocr_data():
    """Folder with the English language file, set to find columns and pictures by themselves. PyMuPDF can't ask for that,
    and without it OCR reads straight across the page. The setting goes into a copy of the language file."""
    src, dest = HOME / "tessdata", HOME / "tessdata" / "columns"
    dest.mkdir(exist_ok=True)
    to = dest / "eng.traineddata"
    if not to.exists():
        b = (src / to.name).read_bytes(); n = struct.unpack_from("<i", b)[0]; off = struct.unpack_from(f"<{n}q", b, 4); ends = sorted(o for o in off if o >= 0) + [len(b)]
        part = [None if o < 0 else b[o:next(e for e in ends if e > o)] for o in off]; part[0] = (part[0] or b"") + b"\ntessedit_pageseg_mode 3\n"; new, at = [], 4 + 8 * n
        for q in part: new.append(-1 if q is None else at); at += len(q or b"")
        t = to.with_suffix(".tmp"); t.write_bytes(struct.pack("<i", n) + struct.pack(f"<{n}q", *new) + b"".join(q or b"" for q in part)); os.replace(t, to)
    return str(dest)

@contextlib.contextmanager
def quiet():
    """The OCR engine writes technical messages straight to the error output. Failures still arrive as exceptions."""
    sys.stderr.flush(); keep = os.dup(2); null = os.open(os.devnull, os.O_WRONLY); os.dup2(null, 2)
    try: yield
    finally: os.dup2(keep, 2); os.close(keep); os.close(null)

def ocr(pdf, i, data, dpi=300):
    """One page read as an image: [width, height, words]. PyMuPDF has the OCR engine (Tesseract) built in."""
    os.environ["OMP_THREAD_LIMIT"] = "1"
    with quiet(), M.open(str(pdf)) as d:
        pg = d[i]; pix = pg.get_pixmap(dpi=dpi, colorspace=M.csGRAY, alpha=False)
        with M.open("pdf", M.Pixmap(M.csRGB, pix).pdfocr_tobytes(language="eng", tessdata=data)) as o:
            q = o[0]; kx, ky = pg.rect.width / q.rect.width, pg.rect.height / q.rect.height; ws = q.get_text("words")
            return [pg.rect.width, pg.rect.height, [[round(v, 1) for v in (w[0] * kx, w[1] * ky, w[2] * kx, w[3] * ky)] + [w[4], round((w[3] - w[1]) * ky, 1), False] for w in ws]]

ENTRY = re.compile(r"(?:\.\s?){3,}\s*\d|[,\s]\d{1,4}(?:\s*[-\u2013]\s*\d{1,4})?(?:,\s*\d{1,4}(?:[-\u2013]\d{1,4})?)*$")
def listlike(t):
    L = [x for x in t.splitlines() if len(x.strip()) > 3]
    return len(L) > 12 and sum(bool(ENTRY.search(x.strip())) for x in L) / len(L) > 0.45

def contents_page(t):
    """A page with the heading Contents near the top."""
    return any(re.fullmatch(r"(table of )?contents|inhalt(sverzeichnis)?|\u03c0\u03b5\u03c1\u03b9\u03b5\u03c7\u03cc\u03bc\u03b5\u03bd\u03b1", x.strip(" .:-|").casefold()) for x in t.splitlines()[:12])

def num(label): return int(re.sub(r"\D", "", label) or 0)

def ranges(ns):
    ns = sorted(set(ns)); o = []; i = 0
    while i < len(ns):
        j = i
        while j + 1 < len(ns) and ns[j + 1] == ns[j] + 1: j += 1
        o.append(str(ns[i]) if i == j else f"{ns[i]}-{ns[j]}"); i = j + 1
    return ", ".join(o)

def own_index(pages):
    """Clean up a printed index: remove dot leaders, join wrapped entries."""
    E, buf = [], ""
    for t in pages:
        for x in t.splitlines():
            x = re.sub(r"(?:\s*\.){2,}\s*", " ", x.strip())
            if len(x) < 2 or re.fullmatch(r"\d+|[A-Z\u0391-\u03a9]|index", x, re.I): continue
            buf = (buf + " " + x).strip()
            if re.search(r"\d$", x): E.append(buf); buf = ""
            elif len(buf) > 160: buf = ""
    return E

SMALL = {"the", "a", "an", "and", "of", "in", "on", "at", "to", "for", "from", "with", "by", "as", "if", "when", "while", "but", "or", "this", "that", "these", "those", "his", "her", "its", "their", "our", "your", "my", "some", "many", "most", "all", "no", "not", "what", "how", "why", "who", "where", "after", "before", "although", "though", "because", "since", "even", "is", "are", "was"}
def made_index(pages, labels, pdf_pages, top=250):
    """No printed index: list recurring capitalised names with their pages."""
    W = r"[^\W\d_a-z\u03b1-\u03c9][^\W\d_]+(?:['\u2019-][^\W\d_]+)*"
    R = re.compile(rf"(?<![.!?:]\s)(?<!^)\b({W}(?:\s(?:of|the|and|de|la|von|\u03c4\u03bf\u03c5|\u03c4\u03b7\u03c2|\u03c4\u03c9\u03bd|\u03ba\u03b1\u03b9)\s{W}|\s{W}){{0,3}})\b")
    where, form, lower = defaultdict(set), defaultdict(Counter), Counter()
    for i, t in enumerate(pages):
        t = re.sub(r"\s+", " ", t); lower.update(norm(x) for x in re.findall(r"\b[^\W\d_]{3,}\b", t) if x.islower())
        for m in R.finditer(t):
            w = m[1].split()
            while w and norm(w[0]) in SMALL: w.pop(0)
            s = re.sub(r"['\u2019]s$", "", " ".join(w))
            if s and not s.isupper(): where[norm(s)].add(i); form[norm(s)][s] += 1
    ordinary = lambda k: " " not in k and lower[k] >= 0.5 * sum(form[k].values())        # mostly written small: no name
    keep = [(k, v) for k, v in where.items() if 2 <= len(v) <= max(3, 0.25 * len(pages)) and len(k) > 3 and not ordinary(k)]
    keep.sort(key=lambda kv: (-(" " in kv[0]), -len(kv[1]))); E = []
    for k, v in sorted(keep[:top]):
        name = form[k].most_common(1)[0][0]; a = [num(labels[i]) for i in v if num(labels[i])]; b = [pdf_pages[i] for i in v if not num(labels[i])]
        E += ([f"{name} {ranges(a)}"] if a else []) + ([f"{name} PDF {ranges(b)}"] if b else [])
    return E

def extract(job):
    """Text of one PDF, kept in OUT/build so that an interrupted build can continue."""
    global DEADLINE
    r, root, out, DEADLINE = job; tick()
    f = Path(out, "build", r["sha1"] + ".json"); c = load_json(f); p = Path(root, r["path"]); rules = rules_for(out, r)
    if (c and c.get("rules") == rules) or not p.exists(): return
    new = dict(read_layout(p, rules), rules=rules, ocr=[], tried=[], words={})
    if c:                                                      # keep what OCR has read
        new["tried"], new["words"] = (c["tried"], c["words"]) if "words" in c else ([], {})       # none in libraries from older versions: OCR again
        for k, o in new["words"].items():
            i = int(k); t, kind = ocr_text(o, rules.get(str(i + 1), "auto"))
            if t and len(new["pages"][i].strip()) < 25: new["pages"][i], new["found"][i] = t, kind; new["ocr"].append(i)
    save_json(f, new)

def extract_all(use, root, out, jobs):
    """Several PDFs at once, each in its own process. Falls back to one at a time where that isn't allowed."""
    J = [(r, str(root), str(out), DEADLINE) for r in use]
    if jobs > 1 and len(J) > 1:
        try:
            with ProcessPoolExecutor(jobs) as ex:
                bar = Progress(out, "Reading", len(J), "PDFs")
                try:
                    for _ in ex.map(extract, J, chunksize=1): bar.step()
                except OutOfTime: bar.show("paused"); raise
                return
        except OutOfTime: raise
        except (OSError, RuntimeError, NotImplementedError): print("  (parallel reading isn't possible here: one PDF at a time)")
    bar = Progress(out, "Reading", len(J), "PDFs")
    try:
        for x in J: extract(x); bar.step()
    except OutOfTime: bar.show("paused"); raise

def ocr_all(use, root, out, jobs):
    """Several pages at once, also from different PDFs. Saves as it goes, so that it can continue later."""
    C, todo, left = {}, [], Counter()
    for r in use:
        f = out / "build" / (r["sha1"] + ".json"); c = load_json(f); p = Path(root, r["path"])
        if not c or not p.exists(): continue
        t = [i for i, x in enumerate(c["pages"]) if len(x.strip()) < 25 and [i, "eng"] not in c["tried"]]
        if t: C[f] = c; left[f] = len(t); todo += [(f, p, i) for i in t]
    if not todo: return
    data = ocr_data()
    print(f"  OCR (English): {len(todo)} pages, {jobs} at a time", flush=True); bar = Progress(out, "OCR", len(todo), "pages", True)
    todo = iter(todo); run_, late, t0, n = {}, False, time.time(), 0
    with ProcessPoolExecutor(jobs) as ex:
        while True:
            late = late or bool(DEADLINE and time.time() > DEADLINE)
            while not late and len(run_) < jobs and (x := next(todo, None)): run_[ex.submit(ocr, str(x[1]), x[2], data)] = x
            if not run_: break
            for q in wait_for(run_, return_when=FIRST_COMPLETED)[0]:
                f, _, i = run_.pop(q); c = C[f]; o = q.result(); c.setdefault("words", {}); x, k = ocr_text(o, c["rules"].get(str(i + 1), "auto")); c["tried"].append([i, "eng"]); left[f] -= 1; n += 1; bar.step()
                if len(x.strip()) >= 25: c["words"][str(i)] = o; c["pages"][i] = x; c["found"][i] = k; c["ocr"].append(i)
                if n % 10 == 0 or not left[f]: save_json(f, c)
    for f, c in C.items(): save_json(f, c)
    if n: print(f"  OCR: {n} pages read, {(time.time() - t0) / n:.1f} seconds per page")
    if late: bar.show("paused"); raise OutOfTime

DATE = re.compile(r"(?<![\w.,/-])(\d{1,5}) ?(BCE?|CE|AD)\b|\b(AD) ?(\d{1,4})\b|\b(\d{1,2})(?:st|nd|rd|th)[ -]centur(?:y|ies)(?: (BCE?))?|\b\d{1,2}[./-]\d{1,2}[./-](1\d{3}|20\d{2})\b|(?<![\d.,])(?<!\d-)(1\d{3}|20\d{2})s?(?![\d%]|[.,]\d)", re.I)
def dates(t, label):
    """Years, decades and centuries on a page: {(sort key, as written): words around it}. A guess: any number from 1000 to 2099 looks like a year."""
    f = flat(t); R = {}
    for m in DATE.finditer(f):
        n = int(m[1] or m[4] or m[5] or m[7] or m[8]); bc = (m[2] or m[6] or "").upper().startswith("B")
        if m[8] and str(n) == re.sub(r"\D", "", label): continue                            # the page number
        k = (n - 1) * 100 if m[5] and not bc else n * 100 if m[5] else n
        R.setdefault((-k if bc else k, m[0]), f[max(0, m.start() - 70):m.end() + 70].strip())
    return R

def build(a):
    out = Path(a.out); root = Path(a.root).resolve(); T = out / "text"; T.mkdir(parents=True, exist_ok=True)
    plan = read_csv(out / "plan.csv"); docs = defaultdict(list); man = []; drop = re.compile(a.drop) if a.drop else None; cut = parts_of(root)
    link = {r["path"]: r.get("link", "") for r in read_csv(out / "links.csv")} if (out / "links.csv").exists() else {}
    left = [r for r in plan if r["status"].startswith(("duplicate", "unreadable", "skip"))]; use = [r for r in plan if r not in left]
    for r in use: docs[r["document"]].append(r)
    late, jobs = False, max(1, a.jobs or 1)
    try:
        extract_all(use, root, out, jobs)
        if a.ocr: ocr_all(use, root, out, jobs)
    except OutOfTime: late = True
    global DEADLINE; DEADLINE = None
    todo = []; secs, idx, short, wait, used, Hs, Ds, Ks = [], [], defaultdict(list), [], set(), [], [], []; chap = defaultdict(list); doubts = []; TL = []
    fixed = number_rules(out)
    if (out / "chapters.csv").exists():
        for x in read_csv(out / "chapters.csv"): chap[x["path"]].append((int(x["pdf_page"]), x["chapter"].strip()))
    for d, rs in docs.items():
        rs.sort(key=lambda r: (natural(r["part"] or "0"), natural(r["path"]))); C = []
        for r in rs:
            c = load_json(out / "build" / (r["sha1"] + ".json"))
            if c and c.get("rules") != rules_for(out, r): c = None
            if c and a.ocr and any(len(x.strip()) < 25 and [i, "eng"] not in c["tried"] for i, x in enumerate(c["pages"])): c = None
            C.append(c)
        name = base = re.sub(r'[<>:"/\\|?*\n]+', "_", d)[:120]; k = 2
        while name.casefold() in used: name = f"{base} {k}"; k += 1
        used.add(name.casefold()); allp, alll, src, rows = [], [], [], []
        if None in C: wait += [r["path"] for r, c in zip(rs, C) if c is None]; continue
        for r, c in zip(rs, C):
            pg = c["pages"]; o, first, _ = cut.get(r["path"], (r["path"], 1, 0))
            if drop: pg = ["\n".join(x for x in p.splitlines() if not drop.search(x)) for p in pg]
            lab = printed(pg, fixed.get(r["path"], ())); doubts += number_doubts(r["path"], lab, fixed.get(r["path"], ())); real = [x for x in lab if x != "unnumbered"]
            rows.append(dict(r, cite=o, text_file=name + ".txt", first=real[0] if real else "", last=real[-1] if real else "",
                             seen=sum(x[0] == "p" for x in lab), inferred=sum(x[0] == "~" for x in lab), unnumbered=lab.count("unnumbered"),
                             empty=sum(len(x.strip()) < 25 for x in pg), ocr=len(c["ocr"]), chars=sum(map(len, pg)),
                             show=o + (f" (PDF pages {first}-{first + len(pg) - 1})" if r["path"] in cut else "")))
            allp += pg; alll += lab; src += [(o, first + i, i in c["ocr"], len(rows) - 1, i + 1) for i in range(len(pg))]
        for q, x in zip((Hs, Ds, Ks), structure(d, C, rs, src, alll, allp)): q += x
        now, inch = "", []
        for x in src:                                         # chapter of each page, from chapters.csv
            for k, t in sorted(chap.get(rs[x[3]]["path"], [])):
                if k == x[4]: now = t
            inch.append(now)
        man += rows; top = rs[0]["path"].split("/")[0] if "/" in rs[0]["path"] else "(main folder)"
        with open(T / (name + ".txt"), "w", encoding="utf-8") as f:
            f.write(NOTE + f"# Text of {len(rs)} PDF file(s), page by page.\n"
                    f"# Marker: ==== [<PDF file> | PDF page <n> | p<printed page>] ====   ~p = worked out from neighbours\n#### DOCUMENT: {d} ####\n")
            for (p, i, o, *_), l, h, t in zip(src, alll, inch, allp): f.write(f"\n==== [{p} | PDF page {i} | {l}{' | OCR' if o else ''}{' | in: ' + h if h else ''}] ====\n{t.strip()}\n")
        L = [i for i, t in enumerate(allp) if listlike(t)]; n = len(allp); skip = set(L)
        TL += [(k, dict(when=w, document=d, path=p, pdf_page=j, printed=l, text=x)) for i, ((p, j, *_), l, t) in enumerate(zip(src, alll, allp)) if i not in skip for (k, w), x in dates(t, l).items()]
        tail = [i for i in L if i > 0.75 * n and n > 20]; head = [i for i, t in enumerate(allp) if i < max(6, 0.12 * n) and (i in L or contents_page(t))]
        if len(rs) == 1 and n <= 12:
            short[top].append(f"| {d} | {rows[0]['show']} | {n} | {flat(' '.join(allp))[:110].replace('|', '/').strip()} | {link.get(rows[0]['cite'], '')} |")
        else:
            m = [f"## {d}", "", "| PDF file | Printed pages | PDF pages | File ID or link |", "| :--- | :--- | :--- | :--- |"]
            m += [f"| {r['show']} | {(r['first'] + ' to ' + r['last']) if r['first'] else 'none printed'} | {r['pages']} | {link.get(r['cite'], '')} |" for r in rows]
            m += ["", "**About:** TODO", "", "**Contents:** TODO" + (f" (contents page: {', '.join(alll[i] + ' / PDF page ' + str(src[i][1]) for i in head[:4])})" if head else " (no contents page found: look at the first pages as images)"), ""]
            secs.append((top, m))
        E = own_index([allp[i] for i in tail]) if tail else []; kind = "the document's own index"
        if len(E) < 15: E = made_index(allp, alll, [x[1] for x in src]); kind = "generated from recurring names, incomplete"
        x = [f"## Index: {d}", "", f"*Source: {kind}*", ""]
        for i in range(0, len(E), 60): x += [f"[{d} index] " + "; ".join(E[i:i + 60]), ""]
        idx.append((top, x)); say = [] if len(docs) > 60 else [f"{d}: {n} pages, {sum(x[0] == 'p' for x in alll)} numbers seen, {sum(x[0] == '~' for x in alll)} inferred, "
            f"{alll.count('unnumbered')} unnumbered, {sum(len(x.strip()) < 25 for x in allp)} empty; index: {kind.split(',')[0]} ({len(E)})"]
        for x, y in zip(rows, rows[1:]):
            if x["last"] and y["first"] and num(y["first"]) != num(x["last"]) + 1: say.append(f"   check page numbers between {x['show']} ({x['last']}) and {y['show']} ({y['first']})")
        rep = Counter(l.strip() for t in allp for l in set(t.splitlines()) if 8 < len(l.strip()) < 120)
        for l, c in rep.most_common(3):
            if n > 9 and c > 0.6 * n: say.append(f"   {d}: repeated on {c} of {n} pages (watermark or header?): {l[:80]!r}. If it carries no content, remove it with --drop")
        if say: print("\n".join(x for x in say if x[0] != " ")); todo += [x.strip() for x in say if x[0] == " "]
    for f in T.glob("*.txt"):                                 # renamed, joined or removed documents
        if f.stem.casefold() not in used: (out / "old").mkdir(exist_ok=True); os.replace(f, out / "old" / f.name)
    write_csv(out / "manifest.csv", man, PLAN + ["cite", "text_file", "first", "last", "seen", "inferred", "unnumbered", "empty", "ocr", "chars"])
    W = ["document", "path", "pdf_page", "printed"]; write_csv(out / "timeline_draft.csv", [x for _, x in sorted(TL, key=lambda y: y[0])], ["when"] + W + ["text"])
    write_csv(out / "headings.csv", Hs, W + ["kind", "level", "size", "text"]); write_csv(out / "chapters_draft.csv", Ds, W + ["chapter", "source"])
    write_csv(out / "layout_check.csv", Ks, W + ["found", "pages_like_this", "check", "image"])
    tops = sorted({t for t, _ in idx}, key=natural); many = len(docs) > 200 and len(tops) > 1        # very large: one draft per top folder
    for t in tops if many else [None]:
        tag = "" if t is None else "_" + re.sub(r"\W+", "_", t); ok = lambda x: t is None or x == t
        m = ["# Library map (draft)", "", NOTE.strip(), "", "Page numbers are printed page numbers; `~` = worked out from neighbouring pages.", ""] + [l for x, s in secs if ok(x) for l in s]
        for x in sorted(short, key=natural):
            if ok(x): m += [f"## Short documents: {x}", "", "| Document | PDF file | Pages | Starts with | File ID or link |", "| :--- | :--- | :--- | :--- | :--- |"] + short[x] + [""]
        m += ["## Files left out", ""] + ([f"* {r['path']}: {r['status']}" for r in left if t is None or (r["path"].split("/")[0] if "/" in r["path"] else "(main folder)") == t] or ["None."]) + [""]
        (out / f"map_draft{tag}.md").write_text("\n".join(m), encoding="utf-8")
        (out / f"indexes_draft{tag}.md").write_text("\n".join(["# Library indexes (draft)", "", NOTE.strip(), ""] + [l for x, s in idx if ok(x) for l in s]), encoding="utf-8")
    tot = sum(int(r["pages"]) for r in man); mb = sum(f.stat().st_size for f in T.glob("*.txt")) / 1e6
    print(f"Done: {len(man)} of {len(plan)} PDFs, {tot} pages, {len({r['document'] for r in man})} text files ({mb:.1f} MB) in {T}; {len(left)} left out")
    todo += doubts
    if not any(TIMELINE.search(f.read_text(encoding="utf-8-sig")) for f in out.glob("Library_map*.md")): todo.append(f"Decide whether the map needs a Timeline (Step 7). timeline_draft.csv has {len(TL)} places that look like dates.")
    empty = [r for r in man if r["empty"]]
    if empty: todo.append(f"{sum(r['empty'] for r in empty)} pages have no text (pictures or blanks), in: {', '.join(r['path'] + ' (' + str(r['empty']) + ')' for r in empty[:15])}. Look at a few.")
    return wait, late, todo, Ks, Ds

def draw(root, out, r, ks, dest, boxes=True):
    """Images of pages, with the reading order drawn on them. Returns {page: file}."""
    dest.mkdir(parents=True, exist_ok=True); rules = rules_for(out, r); c = load_json(Path(out, "build", r["sha1"] + ".json")) or {}; F = {}
    with M.open(str(Path(root, r["path"]))) as d:
        for k in ks:
            pg = d[k - 1]; o = c.get("words", {}).get(str(k - 1)) if k - 1 in c.get("ocr", []) else None; u = ocr_order(rules.get(str(k), "auto"))
            f = dest / f"{Path(r['path']).stem[:80]}-{r['sha1'][:6]}-{k}.png"; F[k] = f
            if boxes:
                W, H, ws, _ = (*o[:2], [tuple(w) for w in o[2]], []) if o else words_of(pg)
                B = [q for _, q in blocks(pieces([w for w in ws if w[4].strip()]), W, u) if q]
                m = pg.derotation_matrix
                for i, q in enumerate(B, 1):
                    b = M.Rect(min(s[0] for s in q), min(s[1] for s in q), max(s[2] for s in q), max(s[3] for s in q))
                    pg.draw_rect(b * m, color=(1, 0, 0), width=1.2); pg.insert_text(M.Point(b.x0 + 2, b.y0 + 16) * m, str(i), fontsize=20, color=(1, 0, 0), rotate=pg.rotation)
            pg.get_pixmap(dpi=100).save(str(f))
    return F

def plan_row(out, pdf):
    r = next((x for x in read_csv(Path(out, "plan.csv")) if x["path"] == pdf), None)
    return r or sys.exit(f"{pdf} isn't in plan.csv. Write the path as it is there.")

def look(a):
    r = plan_row(a.out, a.pdf); bad = [k for k in a.pages if not 1 <= k <= int(r["pages"])]
    if bad: sys.exit(f"{a.pdf} has {r['pages']} pages, so there is no PDF page {bad[0]}")
    for f in draw(a.root, a.out, r, a.pages, Path(a.out, "look")).values(): print(f)

IMAGES = 150
GUIDE = "Initialize_library_project.md"
def make(a):
    """Everything that needs no judgement. What does need it goes to todo.md."""
    root, out = Path(a.root).resolve(), Path(a.out); a.add = a.add or bool(a.remove)
    if not root.is_dir(): sys.exit(f"The PDF folder doesn't exist: {root}")
    out.mkdir(parents=True, exist_ok=True); sf = out / "settings.json"; S = load_json(sf) or {}
    if a.drop is not None: S["drop"] = a.drop
    S["pdfs"] = str(root); S.pop("finished", None)            # 'finish' sets it again
    if S.get("drop"): re.compile(S["drop"])
    save_json(sf, S); a.ocr = (HOME / "tessdata" / "eng.traineddata").exists(); a.drop = S.get("drop") or None; a.out = str(out)
    tool = os.environ.get("LIBRARYHOUND_SCRIPT"); guide = Path(tool or __file__).with_name(GUIDE)
    for f in filter(None, (tool, __file__, guide if guide.exists() else None)):       # later chats search with these
        if not (out / Path(f).name).exists() or not os.path.samefile(f, out / Path(f).name): shutil.copyfile(f, out / Path(f).name)
    again = "NOT FINISHED: time limit reached. Run the same command again to continue."
    todo = scan(a)
    far = lambda: "So far: " + (load_json(out / "build" / "progress.json") or {}).get("text", "?")
    if todo is None: print(again, far()); return 3
    if not read_csv(out / "plan.csv"): sys.exit(f"No PDFs found in {root}")
    wait, late, more, Ks, Ds = build(a); todo += more
    if not a.ocr: todo.append(f"Scanned pages were NOT read: {HOME / 'tessdata' / 'eng.traineddata'} is missing because its download failed. Run the same command again when the internet connection works.")
    if wait and late: print(f"{again} {len(wait)} PDFs are left. {far()}"); return 3
    here = [p for p in wait if Path(root, p).exists()]
    if here: print(f"NOT FINISHED: {len(here)} PDFs could not be read, for example {here[0]}. Run the same command again. If it stays like this, set their status to skip in plan.csv."); return 3
    if wait: todo.append(f"{len(wait)} PDFs aren't in the PDF folder and were never read, for example {wait[0]}. Add them and run make --add.")
    Ks.sort(key=lambda k: k["check"] == "sample"); by = defaultdict(list); rows = {r["path"]: r for r in read_csv(out / "plan.csv")}   # difficult pages first
    for k in Ks:
        if Path(root, k["path"]).exists() and sum(map(len, by.values())) < IMAGES: by[k["path"]].append(k)
    shutil.rmtree(out / "look", ignore_errors=True)
    for p, v in by.items():
        F = draw(root, out, rows[p], sorted({k["pdf_page"] for k in v}), out / "look")
        for k in v: k["image"] = F[k["pdf_page"]].relative_to(out).as_posix()
    write_csv(out / "layout_check.csv", Ks, ["document", "path", "pdf_page", "printed", "found", "pages_like_this", "check", "image"])
    n = sum(map(len, by.values()))
    if Ks and not n: todo.append(f"layout_check.csv: {len(Ks)} pages to check, but their PDFs aren't in the PDF folder.")
    elif Ks: todo.append(f"layout_check.csv: check the reading order on {n} page images in look/, {sum(k['check'] != 'sample' for v in by.values() for k in v)} of them difficult pages. Correct it in layout.csv."
                       + (f" {len(Ks) - n} more rows have no image: use look." if len(Ks) > n else ""))
    if Ds and not (out / "chapters.csv").exists(): todo.append(f"chapters_draft.csv: compare {len(Ds)} possible chapters with the contents pages and save them as chapters.csv.")
    if not list(out.glob("Library_map*.md")): todo.append("Write Library_map.md from map_draft.md.")
    if not list(out.glob("Library_indexes*.md")): todo.append("Write Library_indexes.md from indexes_draft.md.")
    if not (out / "Search_instructions.md").exists(): todo.append("Write Search_instructions.md from the template in the guide.")
    (out / "todo.md").write_text("# Left for the assistant\n\nPoints that you have checked and accepted can stay: this list is made new on every run.\n\n" + "\n".join(f"- {x}" for x in todo) + "\n", encoding="utf-8")
    print(f"\nFINISHED. Left for the assistant, also in {out / 'todo.md'}:"); print("\n".join(f"- {x[:300]}" for x in todo[:40]))
    if len(todo) > 40: print(f"- ... and {len(todo) - 40} more")

# ---------------------------------------------------------------- test and finish
def index_entries(out):
    """(document, entry, [printed page numbers]) from the finished indexes."""
    for f in sorted(Path(out).glob("Library_indexes*.md")):
        for x in f.read_text(encoding="utf-8").splitlines():
            m = re.match(r"\[(.+?) index\]\s*(.*)", x)
            for e in m[2].split(";") if m else []:
                q = re.match(r"\s*(.*?\D)[\s,]+p?(\d{1,4}(?:\s*[-\u2013]\s*\d{1,4})?(?:\s*,\s*p?\d{1,4}(?:\s*[-\u2013]\s*\d{1,4})?)*)\s*$", e)
                if not q: continue
                pdf = re.search(r"\bPDF(?: pages?)?\s*$", q[1]); name = q[1][:pdf.start()] if pdf else q[1]
                ns = []
                for p in re.split(r"\s*,\s*", q[2]):
                    lo, *hi = [int(v) for v in re.findall(r"\d+", p)]; hi = hi[0] if hi else lo
                    if hi < lo: hi = int(str(lo)[:-len(str(hi))] + str(hi)) if len(str(hi)) < len(str(lo)) else lo         # 131-4
                    ns += range(lo, min(hi, lo + 30) + 1)
                yield m[1], name.strip(" ,"), [("PDF", x) for x in ns] if pdf else ns

def test(a):
    out = Path(a.out); T = out / "test"; shutil.rmtree(T, ignore_errors=True); T.mkdir(parents=True); rng = random.Random(a.seed)
    P = list(load(out)); bad = 0; cut = parts_of(a.root); at = {}                       # at: page as it is cited -> PDF file that is really there, page in it
    for r in read_csv(out / "manifest.csv"):
        if Path(a.root, r["path"]).exists():
            o, first, _ = cut.get(r["path"], (r["path"], 1, 0)); at.update({(o, first + i): (r, i + 1) for i in range(int(r["pages"]))})
    # 1 random pages, from as many documents as possible
    here = [x for x in P if (x[1], x[2]) in at]; can = [x for x in here if len(x[4]) > 200] or [x for x in here if len(x[4]) > 25]; by = defaultdict(list); pick = []
    for x in can: by[x[0]].append(x)
    ds = list(by); rng.shuffle(ds)
    for v in by.values(): rng.shuffle(v)
    while len(pick) < min(a.pages, len(can)): pick += [by[d].pop() for d in ds if by[d]][:a.pages - len(pick)]
    R = []
    for d, f, n, l, t in pick:
        q = l.split(" | "); R.append(dict(document=d, path=f, pdf_page=n, printed=q[0], chapter=next((x[4:] for x in q if x.startswith("in: ")), ""),
                 image=draw(a.root, out, at[f, n][0], [at[f, n][1]], T, False)[at[f, n][1]].relative_to(out).as_posix(), begins=flat(t)[:90], ends=flat(t)[-90:]))
    write_csv(T / "pages.csv", R, ["document", "path", "pdf_page", "printed", "chapter", "image", "begins", "ends"])
    if not here: print("PAGES   can't be checked: the PDFs aren't in the PDF folder")
    else: print(f"PAGES   {len(R)} random pages in {T / 'pages.csv'}: compare each image with its printed number, chapter and text")
    # 2 every index entry that has page numbers
    E = list(index_entries(out)); say = defaultdict(lambda: defaultdict(str)); miss = []; n = 0
    for d, f, k, l, t in P:
        say[norm(d)]["PDF", k] += " " + norm(t)
        if num(l.split(" | ")[0]): say[norm(d)][num(l.split(" | ")[0])] += " " + norm(t)
    for d, e, ns in E:
        w = [x for x in re.findall(r"[^\W\d_]{3,}", norm(e)) if x not in ("the", "and", "see", "also")]
        for k in ns if w else []:
            n += 1; t = say[norm(d)].get(k)
            found = sum(x in t for x in w) if t is not None else 0
            if 2 * found < len(w): miss.append(dict(document=d, entry=e, page=k if isinstance(k, int) else f"PDF page {k[1]}", problem="page not found" if t is None else "only some of the words are on the page" if found else "word not on the page"))
    write_csv(T / "index_misses.csv", miss, ["document", "entry", "page", "problem"])
    kinds = Counter(x["problem"] for x in miss)
    print(f"INDEX   {len(E)} entries, {n} page references, {len(miss)} not confirmed" + (f" ({', '.join(f'{v} {k}' for k, v in kinds.items())})" if miss else "") + (f": see {T / 'index_misses.csv'}" if miss else "") if E else "INDEX   nothing to test: no lines of the form [Title index] Entry 12; Entry 14")
    # 3 the same search in the PDFs themselves, page by page, without the text copies
    if not here: print("SEARCH  can't be compared: the PDFs aren't in the PDF folder"); return 0
    skip = {(x[1], x[2]) for x in P if " | OCR" in x[3]}; plain = [x for x in here if (x[1], x[2]) not in skip]
    some = sorted({w for x in rng.sample(plain, min(5, len(plain))) for w in re.findall(r"[^\W\d_]{5,}", x[4])})        # words that do occur there
    terms = a.terms or rng.sample(some, min(3, len(some))); keys = [norm(x) for x in terms]; mine = [set() for _ in keys]; theirs = [set() for _ in keys]
    raw = {}
    if not plain: print("SEARCH  nothing to compare: all pages are scanned")
    elif not terms: print("SEARCH  no words to search for: use --terms")
    for d, f, k, l, t in plain:
        t = norm(t); [mine[i].add((f, k)) for i, y in enumerate(keys) if y in t]
        r, n = at[f, k]
        if r["path"] not in raw: raw = {r["path"]: read_pdf(Path(a.root, r["path"]))[1]}                 # one PDF at a time
        t = norm(raw[r["path"]][n - 1]); [theirs[i].add((f, k)) for i, y in enumerate(keys) if y in t]
    for q, x, y in zip(terms, mine, theirs) if plain else ():
        d = sorted(x ^ y); bad += bool(y - x)
        print(f"SEARCH  {'FAIL' if y - x else 'ok  ' if y else 'none'} {q}: {len(x)} pages in the text copies, {len(y)} in the PDFs" + (f"; different: {', '.join(f'{f} PDF page {k}' for f, k in d[:8])}" if d else ""))
    if skip: print(f"        compared: {len(plain)} pages with text. Not compared: {len(skip)} scanned pages")
    # 4 some scanned pages read a second time, in another size: words that come out differently are doubtful
    scans = [x for x in here if (x[1], x[2]) in skip and len(x[4]) > 200]; scans = rng.sample(scans, min(a.pages, len(scans)))
    if scans and (HOME / "tessdata" / "eng.traineddata").exists():
        share = []; data = ocr_data(); words = lambda t: Counter(re.findall(r"[^\W_]{3,}", norm(t)))
        for d, f, k, l, t in scans:
            r, n = at[f, k]; one, two = words(t), words(" ".join(w[4] for w in ocr(Path(a.root, r["path"]), n - 1, data, 240)[2]))
            share.append((round(100 * (one & two).total() / max(1, one.total())), f, k))
        low = sorted(x for x in share if x[0] < 90)
        print(f"SCANS   {len(share)} scanned pages read a second time: {round(sum(x[0] for x in share) / len(share))}% of the words are the same" + (f"; under 90%, look at them: {', '.join(f'{f} PDF page {k} ({s}%)' for s, f, k in low)}" if low else ""))
    return int(bool(bad))

TIMELINE = re.compile(r"(?m)^#+ .*\bTimeline\b")
LEFTOVERS = ["timeline_draft.csv", "look", "test", "old", "map_draft*.md", "indexes_draft*.md", "chapters_draft.csv", "headings.csv", "layout_check.csv", "todo.md"]
def tidy(out):
    """Remove what was only needed for building. 'make' writes it again."""
    n = 0
    for f in (f for p in LEFTOVERS for f in out.glob(p)):
        n += 1; shutil.rmtree(f, ignore_errors=True) if f.is_dir() else f.unlink()
    if n: print("removed: drafts, check images and test files")
    keep = {r["sha1"] for p in ("plan.csv", "manifest.csv") for r in read_csv(out / p)}      # the stored text of PDFs that were removed or changed
    dead = [f for f in (out / "build").glob("*.json") if re.fullmatch("[0-9a-f]{40}", f.stem) and f.stem not in keep]
    for f in dead: f.unlink()
    if dead: print(f"removed: the stored text of {len(dead)} PDFs that were removed or changed")

def leftovers(out, T, man, gone):
    """What the finished files still say about PDFs that were removed: (must go, look at it)."""
    bad, warn = [], []; plan = read_csv(out / "plan.csv"); docs = {r["document"] for r in man}
    now = sorted({r["path"] for r in plan} | {r["cite"] for r in man}, key=len, reverse=True); names = sorted(docs, key=len, reverse=True)
    def without(t, xs):                                       # so that 'Letter' isn't found in 'New letter'
        for x in xs: t = t.replace(x, "\0")
        return t
    C = {n: {r["path"] for r in read_csv(out / n)} for n in ("chapters.csv", "page_numbers.csv", "layout.csv", "links.csv") if (out / n).exists()}
    P = {n: without(t, now) for n, t in T.items()}; N = {n: without(t, names) for n, t in P.items()}
    for p, d in gone.items():
        bad += [f"{n}: still has the removed PDF {p}" for n, t in P.items() if p in t] + [f"{n}: still has rows for the removed PDF {p}" for n, s in C.items() if p in s]
    for d in sorted(set(gone.values()) - docs):
        e = re.escape(d); entry = re.compile(rf"(?m)^#+ (?:Index: )?{e}\s*$|^\|[ *`]*{e}[ *`]*\||\[{e} index\]")
        for n, t in T.items():
            if entry.search(t): bad.append(f"{n}: still has an entry for the removed document {d}")
            elif re.search(rf"(?<!\w){e}(?!\w)", without(N[n], gone)): warn.append(f"{n} still mentions '{d}', a document that was removed. Take it out if it means that document")
    return bad, warn

def rules_home(out, S):
    """The main PDF folder if the library is inside it: that is the folder that people open or give to the assistant."""
    p = Path(S.get("pdfs") or out); up = out.resolve().parent
    if p.is_dir() and p.resolve() in out.resolve().parents: return p
    return up if any((up / r["path"]).exists() for r in read_csv(out / "manifest.csv")) else out      # built elsewhere and copied here

UNDONE = re.compile(r"(?i)\bnot (?:yet )?(?:made|written|done|filled in) yet\b|\bnot yet (?:made|written|done|filled in)\b|\bstill (?:has |have )?to be (?:made|written|done|added|filled in)\b"
                    r"|\b(?:library|map|index|indexes|glossary) (?:is|are) still being (?:built|made|written)\b|^\W*(?:TODO|TBD|to do)\W*$")
DRAFTS = re.compile(r"\b(?:todo\.md|layout_check\.csv|headings\.csv|\w+_draft\w*\.(?:md|csv))")
def undone(name, t):
    """Places that show that a part of a finished file was put off."""
    bad = []; part, body = None, []
    for l in t.splitlines() + ["# "]:
        if UNDONE.search(l) and not re.match(r"\[.+? index\]", l) and not re.search(r"\bp\d|\bPDF page", l): bad.append(f"{name}: a part is still open: {l.strip()[:120]}")
        if DRAFTS.search(l): bad.append(f"{name}: names {DRAFTS.search(l)[0]}, which is deleted at the end. Write down what it says, such as the pages")
        if re.match(r"#+ ", l):                                # a heading in the indexes with nothing but its source line below it
            if part and name.startswith("Library_indexes") and part.startswith("## ") and not any(x for x in body if not re.fullmatch(r"\*[^*].*\*|_[^_].*_", x)):
                bad.append(f"{name}: nothing below the heading '{part.strip('# ')}'. Fill it in, or take the heading out if the PDFs have nothing for it")
            part, body = l, []
        elif l.strip(): body.append(l.strip())
    return list(dict.fromkeys(bad))

def open_points(out, m):
    """What todo.md still lists, without the points that 'finish' checks by itself."""
    f = out / "todo.md"; X = [l[2:] for l in f.read_text(encoding="utf-8").splitlines() if l.startswith("- ")] if f.exists() else []
    return [x for x in X if not x.startswith("Write ") and not (x.startswith("Decide whether the map needs a Timeline") and TIMELINE.search(m))
            and not (x.startswith("chapters_draft.csv") and (out / "chapters.csv").exists())]

def finish(a):
    out = Path(a.out); bad, warn = [], []; T = {}
    for n in ("Library_map", "Library_indexes", "Search_instructions"):
        if n == "Library_indexes" and a.no_index and not list(out.glob(n + "*.md")): continue
        fs = sorted(out.glob(n + "*.md"))
        if not fs: bad.append(f"{n}.md is missing")
        for f in fs:
            T[f.name] = t = f.read_text(encoding="utf-8-sig")
            for w in re.findall(r"\{\{[^}\n]{0,60}|:\*\* TODO", t)[:3]: bad.append(f"{f.name}: not filled in: {w}")
            if n != "Search_instructions" and "Search_instructions.md" not in t[:1500]: bad.append(f"{f.name}: the note to the assistant is missing at the top")
            bad += undone(f.name, t)
    man = read_csv(out / "manifest.csv"); m, x = ("\n".join(t for n, t in T.items() if n.startswith(p)) for p in ("Library_map", "Library_indexes"))
    pages = Counter()
    for r in man: pages[r["document"]] += int(r["pages"]) - int(r["empty"] or 0)
    for d in pages:
        if d not in m: bad.append(f"the map doesn't have the document: {d}")
        if d not in x and x: (bad if pages[d] >= 20 else warn).append(f"the indexes don't have the document: {d}")
    if m and not TIMELINE.search(m): warn.append("the map has no Timeline. That's fine if the PDFs don't tell what happened when")
    for f in {r["text_file"] for r in man}:
        if not (out / "text" / f).exists(): bad.append(f"text copy missing: {f}")
    for r in read_csv(out / "plan.csv"):
        if not r["status"].startswith(("duplicate", "unreadable", "skip")) and r["path"] not in {x["path"] for x in man}: bad.append(f"never read: {r['path']}. Run make")
    more, look_at = leftovers(out, T, man, (load_json(out / "settings.json") or {}).get("gone", {})); bad += more; warn = look_at + warn
    for x in warn[:20]: print("note:", x)
    points = [] if a.checked else open_points(out, m)
    if points: bad.append(f"todo.md still has {len(points)} points. Go through them one by one. What can't be settled goes into the map under Known problems, with its pages. Only then run this again with --checked:\n" + "\n".join(f"    - {x[:300]}" for x in points[:40]))
    if bad: print("NOT COMPLETE:\n" + "\n".join(f"- {x}" for x in bad[:40])); return 1
    # the search instructions under the name that the assistant's tool reads by itself
    S = load_json(out / "settings.json") or {}; S.setdefault("id", os.urandom(4).hex()); save_json(out / "settings.json", S); base = Path(a.rules_dir or rules_home(out, S)); stop = 0
    first, last = (f"<!-- PDF library {S['id']}: {x} -->" for x in ("start, written by Library_tools.ps1, changes in here are lost", "end"))
    block = f"{first}\n{T['Search_instructions.md'].strip()}\n{last}"
    for n in a.rules or ["CLAUDE.md"]:
        if Path(n).name != n or not n.lower().endswith(".md"): sys.exit(f"--rules takes file names such as CLAUDE.md, not {n}")
        f = (base / n).resolve(); old = ""
        if f.exists():
            try: old = f.read_bytes().decode("utf-8")
            except UnicodeDecodeError: print(f"NOT WRITTEN: {f} isn't UTF-8 text. Add the text by hand."); stop = 1; continue
        nl = "\r\n" if "\r\n" in old else "\n"; b = block.replace("\n", nl); i, k = old.find(first), old.find(last)
        if 0 <= i < k: new, what = old[:i] + b + old[k + len(last):], "updated"
        elif not old.strip(): new, what = b + nl, "written"
        elif a.append: new, what = old.rstrip() + nl * 2 + b + nl, "added to"
        else: print(f"NOT WRITTEN: {f} exists and has other text. Ask the person whether the search instructions may be added to it. If yes, run this again with --append: it keeps what is there."); stop = 1; continue
        base.mkdir(parents=True, exist_ok=True); f.write_bytes(new.encode("utf-8")); print(f"{what}: {f}")
    if not (out / GUIDE).exists(): print(f"note: {GUIDE} isn't in the library. Copy it there: it says how to add PDFs later.")
    if not stop: tidy(out); S.pop("gone", None); S["finished"] = time.strftime("%Y-%m-%d"); save_json(out / "settings.json", S)
    if a.copy:
        to = Path(a.copy)
        if to.resolve() == out.resolve() or out.resolve() in to.resolve().parents: sys.exit("The copy can't be inside the library")
        if to.exists() and any(to.iterdir()) and not (to / "manifest.csv").exists(): sys.exit(f"{to} holds other files. Choose a new folder.")
        fs = [f for f in out.rglob("*") if f.is_file() and f.relative_to(out).parts[0] not in ("build", "look", "test", "old")]
        for f in fs: q = to / f.relative_to(out); q.parent.mkdir(parents=True, exist_ok=True); shutil.copyfile(f, q)
        for f in (to / "text").glob("*.txt"):                      # documents that were removed or renamed
            if not (out / "text" / f.name).exists(): f.unlink()
        wrong = [f.name for f in fs if sha1(f) != sha1(to / f.relative_to(out))]
        print(f"copy: {len(fs)} files -> {to}, {'all identical' if not wrong else 'DIFFERENT: ' + ', '.join(wrong)}"); stop = stop or int(bool(wrong))
    print(f"{'COMPLETE' if not stop else 'NOT COMPLETE'}: {len(man)} PDFs, {len({r['document'] for r in man})} documents"); return stop

# ---------------------------------------------------------------- limits
def pack(a):
    """Library files that respect a size limit and a file limit. Splits only between pages or sections."""
    big = 10 ** 12; mb = (a.max_mb or big) * 1e6; ch = a.max_chars or big; dest = Path(a.dest); out = []; bad = []
    fits = lambda t: len(t.encode("utf-8")) <= mb and len(t) <= ch
    def fill(units, head=""):
        """units: [(heading to repeat, text)] -> list of texts within the limit"""
        res, cur, last = [], head, None
        for h, t in units:
            add = ("" if h == last and cur != head else h) + t
            if cur != head and not fits(cur + add): res.append(cur); cur = head; add = h + t
            if not fits(head + add): bad.append(t[:80].strip().replace("\n", " "))
            cur += add; last = h
        return res + [cur] if cur != head else res
    for f in sorted(Path(a.out).glob("Library_*.md")):
        t = f.read_text(encoding="utf-8")
        P = [t] if fits(t) else fill([("", x) for s in re.split(r"(?m)^(?=## )", t) for x in ([s] if fits(s) else re.split(r"(?<=\n)", s))], NOTE)
        if len(P) > 1 and "Search_instructions.md" in t[:900]: P[0] = P[0][len(NOTE):]       # it has the note already
        out += [(f"{f.stem}{f' {i + 1} of {len(P)}' if len(P) > 1 else ''}.md", x) for i, x in enumerate(P)]
    docs = []
    for f in sorted(Path(a.out, "text").glob("*.txt"), key=lambda p: natural(p.name)):
        t = f.read_text(encoding="utf-8"); d = MARK.search(t)[4] or f.stem
        docs.append((f.stem, [(f"#### DOCUMENT: {d} ####\n", x) for x in re.split(r"(?m)^(?===== \[)", t[MARK.search(t).end():]) if x.strip()]))
    one = [(f"{n}{f' ({i + 1} of {len(P)})' if len(P) > 1 else ''}.txt", x) for n, u in docs for P in [fill(u, NOTE)] for i, x in enumerate(P)]
    room = (a.max_files or big) - len(out)
    if len(one) > room:                                       # too many files: several documents per file
        bad.clear(); P = fill([x for _, u in docs for x in u], NOTE); one = [(f"Library text {i + 1:03d}.txt", x) for i, x in enumerate(P)]
    need = len(out) + len(one); size = sum(len(x.encode("utf-8")) for _, x in out + one)
    if bad: sys.exit(f"NOT POSSIBLE: {len(bad)} single pages or lines are larger than the limit, for example: {bad[0]!r}")
    if len(one) > room:
        sys.exit(f"NOT POSSIBLE: the library is {size / 1e6:.1f} MB and needs {need} files at this size limit, but only {a.max_files} are allowed.\n"
                 f"It would fit with about {size / 1e6 / max(1, a.max_files) * 1.1:.1f} MB per file, or with {need} files.")
    if dest.exists() and any(dest.iterdir()): sys.exit(f"{dest} is not empty. Choose a new folder.")
    dest.mkdir(parents=True, exist_ok=True); rows = []
    for n, x in out + one:
        (dest / n).write_text(x, encoding="utf-8")
        for d in dict.fromkeys(m[4] for m in MARK.finditer(x) if m[4]): rows.append(dict(file=n, document=d))
    write_csv(Path(a.out, "packed_files.csv"), rows, ["file", "document"])
    print(f"{need} files, {size / 1e6:.1f} MB, largest {max(len(x.encode('utf-8')) for _, x in out + one) / 1e6:.2f} MB -> {dest}\nWhich file holds which document: {a.out}/packed_files.csv")

def cut(a):
    root = Path(a.root).resolve(); dest = Path(a.dest); lim = a.max_mb * 1e6; rows = []
    def write(p, i, j, to):
        with M.open(str(p)) as s, M.open() as d: d.insert_pdf(s, from_page=i, to_page=j - 1); d.save(str(to), garbage=4, deflate=True)
        return to.stat().st_size
    for p in find_pdfs(root, dest):
        if p.stat().st_size <= lim: continue
        rel = p.relative_to(root); n = read_pdf(p, 1)[0]
        if not n: print("  ! can't be opened:", rel); continue
        step = max(1, int(n * lim / p.stat().st_size * 0.9)); i = k = 0; (dest / rel.parent).mkdir(parents=True, exist_ok=True)
        while i < n:
            j = min(n, i + step); k += 1; to = dest / rel.parent / f"{rel.stem} part {k}.pdf"
            if to.exists(): sys.exit(f"{to} already exists. Choose a new folder.")
            while write(p, i, j, to) > lim and j - i > 1: j = i + max(1, (j - i) // 2)
            if to.stat().st_size > lim: print(f"  ! NOT POSSIBLE: page {i + 1} of {rel} alone is {to.stat().st_size / 1e6:.1f} MB")
            rows.append(dict(path=to.relative_to(dest).as_posix(), original=rel.as_posix(), first_page=i + 1, part=k)); i = j
        print(f"  {rel}: {n} pages in {k} parts")
    if not rows: print("No PDF is over the limit."); return
    write_csv(dest / "parts.csv", rows, ["path", "original", "first_page", "part"])
    print(f"{len(rows)} parts -> {dest}. Keep parts.csv in the top folder of the PDFs that you scan, and leave the originals out of that folder.")

# ---------------------------------------------------------------- use
def load(out, doc=""):
    """Every page: (document, PDF file, PDF page, printed page, text). OUT can be a library or a packed folder."""
    d = Path(out, "text") if Path(out, "text").is_dir() else Path(out)
    for f in sorted(d.glob("*.txt"), key=lambda p: natural(p.name)):
        t = f.read_text(encoding="utf-8"); m = list(MARK.finditer(t)); name = f.stem
        for i, x in enumerate(m):
            if x[4]: name = x[4]; continue
            if norm(doc) in norm(name): yield name, x[1], int(x[2]), x[3], t[x.end():m[i + 1].start() if i + 1 < len(m) else len(t)].strip()

def search(a):
    P = [(d, f, n, l, t, norm(t)) for d, f, n, l, t in load(a.out, a.doc or "")]
    for group in ([a.terms] if a.all else [[q] for q in a.terms]):
        ks = [norm(q) for q in group]; k = ks[0]; q = " + ".join(group)
        hits = [(d, f, n, l, t) for d, f, n, l, t, x in P if all(where(y, x, a.word) >= 0 for y in ks)]; by = Counter(h[0] for h in hits)
        print(f"\n## {q}: {len(hits)} pages in {len({h[1] for h in hits})} PDFs, {len(by)} documents (searched {len(P)} pages)")
        if a.count:
            for d, c in by.most_common(): print(f"  {c:4} {d}")
            continue
        for d, f, n, l, t in hits: print(f"- {d} | {f} | PDF page {n} | {l} | ...{snippet(t, k, a.width, a.word)}...")

def page(a):
    lo, _, hi = a.pages.partition("-"); hi = hi or lo
    for d, f, n, l, t in load(a.out, a.doc):
        if int(lo) <= (n if a.pdf else num(l.split("|")[0])) <= int(hi): print(f"\n==== [{f} | PDF page {n} | {l}] ====\n{t}")

def check(a):
    old = {r["path"]: r["sha1"] for r in read_csv(Path(a.out, "plan.csv"))}; root = Path(a.root).resolve()
    new = {p.relative_to(root).as_posix(): sha1(p) for p in find_pdfs(a.root, a.out)}
    add, off = new.keys() - old.keys(), old.keys() - new.keys(); at = {new[x]: x for x in add}; moved = {x: at[old[x]] for x in off if old[x] in at}       # same content, other place
    print(f"moved or renamed: {len(moved)}"); [print("  ", x, "->", moved[x]) for x in sorted(moved, key=natural)]
    for k, v in (("added", add - set(moved.values())), ("removed", off - moved.keys()), ("changed", {x for x in new.keys() & old.keys() if new[x] != old[x]})):
        print(f"{k}: {len(v)}"); [print("  ", x) for x in sorted(v, key=natural)]

def main(argv):
    p = argparse.ArgumentParser(prog="Library_tools.ps1", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); s = p.add_subparsers(dest="cmd", required=True)
    q = s.add_parser("make"); q.add_argument("root"); q.add_argument("out"); q.add_argument("--drop", metavar="REGEX"); q.add_argument("--max-minutes", type=float); q.add_argument("--jobs", type=int); q.add_argument("--add", action="store_true"); q.add_argument("--remove", nargs="+", metavar="PDF")
    q = s.add_parser("look"); q.add_argument("root"); q.add_argument("out"); q.add_argument("pdf"); q.add_argument("pages", type=int, nargs="+")
    q = s.add_parser("test"); q.add_argument("root"); q.add_argument("out"); q.add_argument("--pages", type=int, default=10); q.add_argument("--terms", nargs="+"); q.add_argument("--seed", type=int, default=1)
    q = s.add_parser("finish"); q.add_argument("out"); q.add_argument("--checked", action="store_true"); q.add_argument("--rules", nargs="+", metavar="NAME"); q.add_argument("--rules-dir", metavar="DIR"); q.add_argument("--append", action="store_true"); q.add_argument("--no-index", action="store_true"); q.add_argument("--copy", metavar="DIR")
    q = s.add_parser("search"); q.add_argument("out"); q.add_argument("terms", nargs="+"); q.add_argument("--doc"); q.add_argument("--all", action="store_true"); q.add_argument("--word", action="store_true"); q.add_argument("--count", action="store_true"); q.add_argument("--width", type=int, default=90)
    q = s.add_parser("page"); q.add_argument("out"); q.add_argument("doc"); q.add_argument("pages"); q.add_argument("--pdf", action="store_true")
    q = s.add_parser("pack"); q.add_argument("out"); q.add_argument("dest"); q.add_argument("--max-mb", type=float); q.add_argument("--max-chars", type=int); q.add_argument("--max-files", type=int)
    q = s.add_parser("cut"); q.add_argument("root"); q.add_argument("dest"); q.add_argument("--max-mb", type=float, required=True)
    q = s.add_parser("check"); q.add_argument("root"); q.add_argument("out")
    a = p.parse_args(argv); global DEADLINE
    if a.cmd in ("make", "look", "test", "cut") and not M: sys.exit("PyMuPDF is missing: pip install pymupdf")
    if a.cmd == "make":
        if a.max_minutes: DEADLINE = time.time() + 60 * a.max_minutes
        n = os.cpu_count() or 1; a.jobs = min(a.jobs or (max(1, n - 1) if sys.platform in ("win32", "darwin") else n), 60)       # leaves a core free on a personal computer
    return globals()[a.cmd](a)

if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8"); sys.stderr.reconfigure(encoding="utf-8")
    if M: M.TOOLS.mupdf_display_errors(False)
    args = sys.argv[1:] or json.loads(os.environ.get("LIBRARYHOUND_ARGS") or "[]")          # the PowerShell script passes them this way: no trouble with quotes
    try: sys.exit(main(args))
    except BrokenPipeError: os.dup2(os.open(os.devnull, os.O_WRONLY), 1)
PYTHON#>
