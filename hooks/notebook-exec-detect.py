# notebook-exec-guard detector: reads the hook JSON on stdin, prints <len>\t<shell-payload-json-or-dash>\t<install-reason-or-dash>.
# Own file (not env, not fd 3, not read -d ''): Linux caps one env string at 128 KB, native Windows python does not inherit fd 3.
import os, sys, json, re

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
# os.system("...") / os.popen("...")
for m in re.finditer(r'os\.(?:system|popen)\(\s*["\x27](.+?)["\x27]\s*\)', src):
    shell_parts.append(m.group(1))
# subprocess.run/call/Popen/check_output/getoutput(...) - capture the command,
# whether a "string" or a ["list", "of", "args"].
for m in re.finditer(r'subprocess\.(?:run|call|check_output|check_call|Popen|getoutput)\(\s*(.+?)\)', src, re.S):
    arg = m.group(1)
    strs = re.findall(r'["\x27]([^"\x27]+)["\x27]', arg)
    if strs:
        shell_parts.append(" ".join(strs))

shell = "\n".join(p for p in shell_parts if p and p.strip()).strip()

# Detect package installs (ask, even if safety.sh does not block).
install = ""
im = re.search(
    r'(?:^|\n)\s*[!%]\s*(pip3?|conda|mamba|uv\s+pip|poetry|npm|pnpm|yarn|npx|gem|cargo)\s+(install|add|i)\b(.*)',
    src)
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
