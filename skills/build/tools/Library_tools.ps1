# Library_tools.ps1 - builds and searches a text library from a folder of PDFs.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File Library_tools.ps1 make "C:\My PDFs" "C:\My PDFs\Library"
#
# It gets its own Python, PDF reader and OCR, always the same versions, in the folder .lib-hound in the
# user's home folder. It needs no administrator rights and changes nothing else on the computer: to remove
# everything, delete that folder. Then it runs lib_hound.py, which must be in the same folder as this file.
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
$Tools = if ($env:LIBHOUND_HOME) { $env:LIBHOUND_HOME }
    elseif ($OnWindows -and $HOME -match '[^\x20-\x7E]') { Join-Path $env:ProgramData 'lib-hound' }     # OCR can't open its files under such a name
    else { Join-Path $HOME '.lib-hound' }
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
public static class LibHoundFolderWindow {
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
        try { Add-Type -TypeDefinition $FolderWindow; return [LibHoundFolderWindow]::Show($front.Handle, $Title) }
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
    $program = Join-Path $PSScriptRoot 'lib_hound.py'
    if (-not (Test-Path -LiteralPath $program)) { throw "lib_hound.py is missing. It must be in the same folder as this script: $PSScriptRoot" }
    if ($OnWindows) { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 }
    New-Item -ItemType Directory -Force -Path $Tools | Out-Null
    $env:PYTHONHOME = $null; $env:PYTHONPATH = $null; $env:PYTHONNOUSERSITE = '1'
    if ($OnWindows) { $Python = Get-PrivatePython }
    else { $Python = Get-SystemPython; $Packages = Join-Path $Tools "packages-$PyMuPdfVersion" }
    if ('setup', 'make', 'look', 'test', 'cut' -contains $Action) { Install-Packages $Python }
    if ('setup', 'make' -contains $Action) { Install-OcrData }

    if ($Action -eq 'setup') {
        $drive = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot((Resolve-Path -LiteralPath $Tools).ProviderPath))
        Say "ready: Python and PyMuPDF $PyMuPdfVersion in $Tools"
        Say "$([Environment]::ProcessorCount) processor cores, $([math]::Round($drive.AvailableFreeSpace / 1GB, 1)) GB free"
        exit 0
    }
    $env:LIBHOUND_HOME = $Tools
    $env:LIBHOUND_SCRIPT = $PSCommandPath
    $env:LIBHOUND_ARGS = ConvertTo-Json -Compress -InputObject ([string[]]$Words)
}
catch {
    Write-Host "[setup] STOPPED: $($_.Exception.Message)"
    exit 1
}
$ErrorActionPreference = 'Continue'
& $Python $program
exit $LASTEXITCODE
