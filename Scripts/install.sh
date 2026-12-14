#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
support="$HOME/Library/Application Support/FlowType"
mkdir -p "$support"
chmod 700 "$support"
[[ $(uname -m) == arm64 ]] || { echo "Apple Silicon required" >&2; exit 1; }
if [[ "${1:-}" != --app-only ]]; then
    if [[ ! -x "$support/venv/bin/python" ]]; then uv venv --python 3.12 "$support/venv"; fi
    uv pip sync --python "$support/venv/bin/python" Service/requirements.lock
    if [[ ! -s "$support/model/model.safetensors" ]]; then
        "$support/venv/bin/hf" download mlx-community/Qwen3-ASR-1.7B-8bit --revision a8379a2e2f9e313c9292cdf1af4055ab56d50d55 --local-dir "$support/model"
    fi
    echo "bf304b009cc7eca79283056f787b44c952d24ac22cec787b39732bba3c23c13c  $support/model/model.safetensors" | shasum -a 256 -c -
fi
Scripts/build.sh
"$support/venv/bin/python" Scripts/agents.py "$@"
