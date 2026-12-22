#!/bin/bash
# Local, per-user runtime. Only setup needs network access.
set -euo pipefail
cd "$(dirname "$0")"
export VIRTUAL_ENV="$HOME/Library/Application Support/FluidVoice-GigaAM/venv"
if [[ ! -x "$VIRTUAL_ENV/bin/python" ]]; then
    uv venv --python 3.12 "$VIRTUAL_ENV"
fi
uv pip install --python "$VIRTUAL_ENV/bin/python" 'torch==2.8.0' 'torchaudio==2.8.0' \
    'gigaam @ git+https://github.com/salute-developers/GigaAM.git@e9bbf2e773eedd217c6f0d3b89b9728c41332b7d'
"$VIRTUAL_ENV/bin/python" -I worker.py setup
