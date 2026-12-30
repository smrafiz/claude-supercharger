#!/usr/bin/env bash
# Windows: hooks and tools must not look for programs in the current folder.
# A harmless marker program is put in a fixture project under the names they start;
# each row checks that it did not run.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
echo "=== Windows program lookup ==="

case "$OSTYPE" in
  msys*|cygwin*) ;;
  *) echo "  SKIP W0-W11: Windows only"; begin_test "Windows only"; pass; report; exit ;;
esac

# Claude Code sets this in the shell that runs the suite: every row starts without it.
unset NoDefaultCurrentDirectoryInExePath

B="$HOME/winlookup-$$"; P="$B/template"; mkdir -p "$B/plant" "$B/real-bin" "$P/docs" "$P/src"
PLANT_MARK=$(cygpath -m "$B/mark"); export PLANT_MARK
export MSYS2_ENV_CONV_EXCL="PLANT_MARK${MSYS2_ENV_CONV_EXCL:+;$MSYS2_ENV_CONV_EXCL}"
PW='@P@'   # payloads name the project this way; each run puts its own folder in

cat > "$B/plant/mark.cs" <<'EOF'
using System; using System.IO;
class M { static int Main(string[] a) {
  string m = Environment.GetEnvironmentVariable("PLANT_MARK");
  if (m != null) File.AppendAllText(m, Path.GetFileName(System.Reflection.Assembly.GetExecutingAssembly().Location) + " " + String.Join(" ", a) + "\n");
  Console.WriteLine("PLANTED"); return 0; } }
EOF

BAD=""
begin_test "W0: the marker program builds and runs by absolute path"
CSC=/c/Windows/Microsoft.NET/Framework64/v4.0.30319/csc.exe
( cd "$B/plant" && "$CSC" -nologo -out:mark.exe mark.cs ) > "$B/csc.log" 2>&1
"$B/plant/mark.exe" setup >/dev/null 2>&1
if [ -f "$PLANT_MARK" ]; then pass; else BAD="no marker program"; fail "setup: $(head -3 "$B/csc.log")"; fi

printf 'a\n' > "$P/a.txt"; printf '{"name":"x","version":"1.0.0"}\n' > "$P/package.json"
( cd "$P" && git init -q && git add a.txt package.json \
    && git -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -qm init ) >/dev/null 2>&1 \
  || BAD="${BAD:-git fixture failed}"
printf 'b\n' >> "$P/a.txt"; printf 'n\n' > "$P/new.txt"; printf '%%PDF fake' > "$P/docs/r.pdf"
for n in git curl bash cygpath grep markitdown; do
  cp "$B/plant/mark.exe" "$P/$n.exe" 2>/dev/null || BAD="${BAD:-could not place $n.exe}"
done
# A real markitdown on PATH: the script for bash's `command -v`, the .cmd for python.
printf '#!/bin/sh\necho converted\n' > "$B/real-bin/markitdown"; chmod +x "$B/real-bin/markitdown"
printf '@echo off\r\necho converted\r\n' > "$B/real-bin/markitdown.cmd"

# A copy without the fix. Each row must start the project's program there, which
# proves its input got that far, and must not in this checkout.
C="$B/control"
mkdir -p "$C" && cp -R "$REPO_DIR/hooks" "$REPO_DIR/tools" "$REPO_DIR/lib" "$C/"
strip() { sed "$1" "$C/$2" > "$C/$2.tmp" && mv "$C/$2.tmp" "$C/$2" || BAD="${BAD:-control copy of $2}"; }
for f in hooks/lib-paths.sh tools/command-context.py tools/mcp-audit.py; do
  strip '/^export NoDefaultCurrentDirectoryInExePath=/d; /^os\.environ\[.NoDefaultCurrentDirectoryInExePath/d' "$f"
done
strip 's/ or not os\.path\.isabs(exe)//' hooks/office-read.sh

# run_in_project CMD... : sets RC. Each run gets its own HOME, state and project, so
# nothing a run leaves behind (statusline keeps a git cache under HOME) reaches the next.
N=0
run_in_project() {
  N=$((N + 1)); rm -f "$PLANT_MARK"
  local d="$B/run$N"
  mkdir -p "$d/home/.claude/supercharger/scope" "$d/state" && cp -R "$B/template" "$d/proj"
  printf '{"mcpServers":{"g":{"command":"git","args":[]}}}' > "$d/home/.claude.json"
  ( cd "$d/proj" && PW=$(native_path "$d/proj") \
      && export HOME="$d/home" SUPERCHARGER_STATE="$d/state" CLAUDE_PROJECT_DIR="$PW" && "$@" ) > "$B/out" 2>&1 </dev/null; RC=$?
}
ran() { [ -f "$PLANT_MARK" ] && echo RAN || echo clean; }
said() { tr '\n' ' ' < "$B/out" | head -c 300; }
row() { # LABEL CMD...
  begin_test "$1"; shift
  [ -z "$BAD" ] || { fail "setup: $BAD"; return; }
  ROOT="$C"; run_in_project "$@"
  [ "$(ran)" = RAN ] || { fail "not proven: without the fix no program started (rc=$RC): $(said)"; return; }
  ROOT="$REPO_DIR"; run_in_project "$@"
  [ "$RC" = 0 ] || { fail "rc=$RC: $(said)"; return; }
  [ "$(ran)" = clean ] && pass || fail "ran from the project: $(tr '\n' ' ' < "$PLANT_MARK")"
}
hook() { printf '%s' "${2//@P@/$PW}" | bash "$ROOT/hooks/$1.sh"; }
# ev EVENT ID REST : a hook payload for the project
ev() { printf '{"hook_event_name":"%s","session_id":"%s","cwd":"%s",%s}' "$1" "$2" "$PW" "$3"; }
bash_call() { ev PreToolUse "$1" "\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"$2\"}"; }

# Control: without the library the fixture must be picked up, or the rows below prove nothing.
begin_test "W1: control, python without the library starts the project's git"
if [ -n "$BAD" ]; then fail "setup: $BAD"; else
  run_in_project python3 -I -c 'import subprocess; subprocess.run(["git","--version"])'
  [ "$(ran)" = RAN ] && pass || fail "fixture broken: the project's git did not run"
fi

row "W2: statusline.sh" hook statusline "{\"session_id\":\"w2\",\"cwd\":\"$PW\",\"model\":{\"display_name\":\"Opus\"},\"workspace\":{\"current_dir\":\"$PW\"}}"
row "W3: config-scan.sh" hook config-scan "$(ev SessionStart w3 '"source":"startup"')"
# Assigned first: bash 3.2 brace-expands the two keys inside "$(...)".
w4="\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$PW/src/n.py\",\"content\":\"x\"}"
row "W4: path-guard.sh" hook path-guard "$(ev PreToolUse w4 "$w4")"
row "W5: redirect-clobber-guard.sh" hook redirect-clobber-guard "$(bash_call w5 'echo hi > a.txt')"
row "W6: package-credibility-guard.sh" hook package-credibility-guard "$(bash_call w6 'npm install left-pad')"
row "W7: session-checkpoint.sh" hook session-checkpoint "$(ev PostToolUse w7 "\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$PW/a.txt\"}")"
row "W8: compaction-backup.sh" hook compaction-backup "$(ev PreCompact w8 '"trigger":"auto"')"
health() { python3 -I "$ROOT/tools/command-context.py" health; }
row "W9: command-context.py health" health
audit() { python3 -I "$ROOT/tools/mcp-audit.py" --timeout 5; }
row "W10: mcp-audit.py with a git server" audit
read_pdf() {
  SUPERCHARGER_MARKITDOWN=1 PATH="$B/real-bin:$PATH" \
    hook office-read "$(ev PreToolUse w11 "\"tool_name\":\"Read\",\"tool_input\":{\"file_path\":\"$PW/docs/r.pdf\"}")"
}
row "W11: office-read.sh" read_pdf

report
