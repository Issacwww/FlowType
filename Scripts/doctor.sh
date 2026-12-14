#!/bin/bash
# Non-mutating checks. Never open the microphone or print user content.
set -eu
cd "$(dirname "$0")/.."
support="$HOME/Library/Application Support/FlowType"
domain="gui/$(id -u)"
fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || fail "Use a native Apple Silicon macOS shell"
version=$(sw_vers -productVersion)
[[ ${version%%.*} -ge 15 ]] || fail "macOS 15+ required"
[[ $EUID -ne 0 ]] && launchctl print "$domain" >/dev/null 2>&1 || fail "Run as the signed-in desktop user"
case "${1:-}" in
  preflight)
    for f in Scripts/{build,sign,install}.sh; do
      [[ -x "$f" ]] || fail "Restore executable bit for $f"
    done
    xcode-select -p >/dev/null 2>&1 && xcrun --find swiftc >/dev/null || fail "Install Xcode Command Line Tools"
    command -v uv >/dev/null || fail "Install uv and reopen the terminal"
    uv --version
    if /usr/sbin/lsof -nP -iTCP:49361 -sTCP:LISTEN >/dev/null 2>&1; then
      fail "Port 49361 in use. Try verify first and identify the listener before installing."
    fi
    echo "PASS local prerequisites. Check available disk space and network separately."
    df -h "$HOME" | tail -1 | awk '{print "Available space:", $4}'
    ;;
  verify)
    codesign --verify --strict "$HOME/Applications/FlowType.app" || fail "App signature"
    for job in input service review; do
      launchctl print "$domain/local.flowtype.$job" >/dev/null 2>&1 || fail "Missing LaunchAgent $job"
    done
    [[ -x "$support/venv/bin/python" ]] || fail "Missing installed Python"
    "$support/venv/bin/python" -I - <<'PY'
import http.client, json, os, re, subprocess, sys, time
from pathlib import Path
root = Path.home() / ".config/flowtype"
try:
    token = (root / ".token").read_text().strip()
except OSError:
    sys.exit("FAIL local token unavailable")
if len(token) != 64 or any(c not in "0123456789abcdef" for c in token):
    sys.exit("FAIL invalid local token")
deadline = time.monotonic() + 90
def job_pid(job):
    proc = subprocess.run(["/bin/launchctl", "print", f"gui/{os.getuid()}/local.flowtype.{job}"],
                          capture_output=True, text=True)
    match = re.search(r"^\s*pid = (\d+)$", proc.stdout, re.M)
    return int(match.group(1)) if match else None

while True:
    conn = http.client.HTTPConnection("127.0.0.1", 49361, timeout=2)
    try:
        conn.connect()
        owner = subprocess.run(["/usr/sbin/lsof", "-nP", "-t", "-iTCP:49361", "-sTCP:LISTEN"],
                               capture_output=True, text=True).stdout.split()
        if owner != [str(job_pid("service"))]:
            raise OSError("Unverified listener")
        conn.request("GET", "/health", headers={"Authorization": "Bearer " + token})
        reply = conn.getresponse()
        if reply.status == 200 and json.loads(reply.read(4096)).get("ready") is True:
            status = json.loads((root / "status.json").read_text())
            pid = status.get("pid")
            if status.get("service") and isinstance(pid, int) and pid == job_pid("input"):
                os.kill(pid, 0)
                break
    except (OSError, ValueError, http.client.HTTPException, AttributeError):
        pass
    finally:
        conn.close()
    if time.monotonic() >= deadline:
        sys.exit("FAIL service or app unavailable after 90s. Check FlowType logs locally.")
    time.sleep(1)
print("PASS signature, jobs, app and local model")
for key in ("accessibility", "microphone", "hotkey", "audioActive", "screenCapture"):
    print(key, status.get(key) is True)
if not all(status.get(k) is True for k in ("accessibility", "microphone", "hotkey")):
    sys.exit(2)
PY
    ;;
  *) echo "Usage: bash Scripts/doctor.sh preflight|verify" >&2; exit 64 ;;
esac
