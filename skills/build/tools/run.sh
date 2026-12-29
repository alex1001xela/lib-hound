#!/usr/bin/env bash
# Runs the Python program inside Library_tools.ps1 on Linux or macOS without PowerShell.
#   bash run.sh make "PDF_FOLDER" "LIBRARY_FOLDER"      same commands and options as Library_tools.ps1
# Its tools go into the folder .library-hound in the home folder. The OCR language file comes with this plugin.
set -eu
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export LIBRARYHOUND_HOME="${LIBRARYHOUND_HOME:-$HOME/.library-hound}" LIBRARYHOUND_SCRIPT="$here/Library_tools.ps1" PYTHONNOUSERSITE=1
version="$(sed -n "s/^\$PyMuPdfVersion *= *'\([^']*\)'.*/\1/p" "$LIBRARYHOUND_SCRIPT")"
packages="$LIBRARYHOUND_HOME/packages-$version"
stop() { echo "[setup] STOPPED: $1" >&2; exit 1; }
if [ "${1:-}" = pick ]; then stop "pick works only on Windows. Ask for the folder instead."; fi

python=""
for p in python3 python3.14 python3.13 python3.12 python3.11 python3.10; do
  if command -v "$p" >/dev/null && "$p" -c 'import sys; sys.exit(sys.version_info < (3, 10))'; then python="$p"; break; fi
done
[ -n "$python" ] || stop "Python 3.10 or later is needed."

mkdir -p "$LIBRARYHOUND_HOME/tessdata"
[ -s "$LIBRARYHOUND_HOME/tessdata/eng.traineddata" ] || cp "$here/eng.traineddata" "$LIBRARYHOUND_HOME/tessdata/eng.traineddata"
"$python" - "$LIBRARYHOUND_SCRIPT" "$LIBRARYHOUND_HOME/library_hound.py" <<'PY'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
open(sys.argv[2], "w", encoding="utf-8").write(t[t.rindex("\n<#PYTHON\n") + 10:t.rindex("\nPYTHON#>") + 1])
PY

export PYTHONPATH="$packages"
case "${1:-}" in setup|make|look|test|cut)          # the others need nothing but Python
  if ! "$python" -c 'import pymupdf' 2>/dev/null; then
    echo "[setup] getting the PDF reader with OCR, PyMuPDF $version (20 MB)"
    "$python" -m pip install --quiet --disable-pip-version-check --no-input --only-binary :all: --no-deps --target "$packages" "pymupdf==$version" ||
      stop "PyMuPDF could not be installed. This place needs access to pypi.org and files.pythonhosted.org."
  fi ;;
esac
if [ "${1:-}" = setup ]; then echo "[setup] ready: PyMuPDF $version in $LIBRARYHOUND_HOME"; exit 0; fi
exec "$python" "$LIBRARYHOUND_HOME/library_hound.py" "${@:---help}"
