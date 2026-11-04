#!/usr/bin/env bash
set -euo pipefail
libraries=/opt/den-tts/venv/lib/python3.12/site-packages/nvidia
export LD_LIBRARY_PATH="$libraries/cuda_runtime/lib:$libraries/cublas/lib:$libraries/cudnn/lib:$libraries/curand/lib:$libraries/cufft/lib:$libraries/cuda_nvrtc/lib"
export NUMBA_CACHE_DIR="${NUMBA_CACHE_DIR:-/srv/den/audiobooks/state/numba-cache}"
exec /opt/den-tts/venv/bin/python /opt/den-tts/audiobooks.py "$@"
