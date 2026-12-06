# notebook-exec-guard detector: reads the hook JSON on stdin, prints <len>\t<shell-payload-json-or-dash>\t<install-reason-or-dash>.
# Own file (not env, not fd 3, not read -d ''): Linux caps one env string at 128 KB, native Windows python does not inherit fd 3.
import os, sys, json, re, bisect

try:
    d = json.loads(sys.stdin.buffer.read().decode('utf-8', 'replace'))
except Exception:
    sys.exit(0)

if (d.get("tool_name") or "") != "NotebookEdit":
    sys.exit(0)

ti = d.get("tool_input") or {}
src = ti.get("new_source") or ti.get("source") or ti.get("content") or ""
if not isinstance(src, str) or not src.strip():
    sys.exit(0)
cwd = d.get("cwd") or (d.get("workspace") or {}).get("current_dir") or ""
# a lone surrogate (JSON "\ud800") cannot be encoded below and jq rejects it downstream: replace it, keep scanning
fix = lambda s: s.encode("utf-8", "surrogatepass").decode("utf-8", "replace") if isinstance(s, str) else ""
src, cwd = fix(src), fix(cwd)

lines = src.split("\n")

# Extract shell snippets from the cell.
shell_parts = []
# %%bash / %%sh / %%script bash -> the whole rest of the cell body is shell.
if lines and re.match(r"^\s*%%\s*(bash|sh|script\s+\S*sh)\b", lines[0]):
    shell_parts.append("\n".join(lines[1:]))
else:
    for ln in lines:
        m = re.match(r"^\s*!(.+)$", ln)          # !command  (line shell-escape)
        if m:
            shell_parts.append(m.group(1))
# os.system("...") / os.popen("...") and subprocess.X(...): linear scans. The old lazy regexes
# rescanned to the end of the line/cell from every start (315 KB cell: 16.9 s).
ends = [(e.start(), e.end()) for e in re.finditer(r'["\x27]\s*\)', src)]
nls = [m.start() for m in re.finditer(r"\n", src)]
pos = 0
for m in re.finditer(r'os\.(?:system|popen)\(\s*["\x27]', src):
    if m.start() < pos:
        continue
    i = bisect.bisect_left(ends, (m.end() + 1,))
    j = bisect.bisect_left(nls, m.end())
    eol = nls[j] if j < len(nls) else len(src)
    if i < len(ends) and ends[i][0] < eol:   # the closing quote is on the same line, as `.+?` required
        shell_parts.append(src[m.end():ends[i][0]])
        pos = ends[i][1]
# subprocess.run/call/Popen/check_output/getoutput(...) - capture the command,
# whether a "string" or a ["list", "of", "args"]. Same span as `\(\s*(.+?)\)` with re.S.
pos = 0
for m in re.finditer(r'subprocess\.(?:run|call|check_output|check_call|Popen|getoutput)\(\s*', src):
    if m.start() < pos:
        continue
    c = src.find(")", m.end() + 1)
    if c < 0:
        break
    pos = c + 1
    strs = re.findall(r'["\x27]([^"\x27]+)["\x27]', src[m.end():c])
    if strs:
        shell_parts.append(" ".join(strs))

shell = "\n".join(p for p in shell_parts if p and p.strip()).strip()

# Detect package installs (ask, even if safety.sh does not block).
install = ""
im = None
for ln in lines:   # per line: `(?:^|\n)\s*` over the whole cell was quadratic on blank lines
    im = re.match(r'\s*[!%]\s*(pip3?|conda|mamba|uv\s+pip|poetry|npm|pnpm|yarn|npx|gem|cargo)\s+(install|add|i)\b(.*)', ln)
    if im:
        break
if im:
    tool = im.group(1).strip()
    pkgs = (im.group(3) or "").strip()[:120]
    install = "notebook cell installs packages via %s (%s) - runs on cell execution, bypassing enforce-pkg-manager. Confirm the source is trusted." % (tool, pkgs or "unpinned")

if not shell and not install:
    sys.exit(0)

payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": shell}, "cwd": cwd}) if shell else "-"
# length-prefixed: bash splitting a 128 KB string at a tab with %%/# is quadratic (timeout)
# bytes, not text: native Windows python defaults a pipe to cp1252 and a non-ASCII install reason would crash here
sys.stdout.buffer.write(("%d\t%s\t%s" % (len(payload), payload, install or "-")).encode("utf-8"))
