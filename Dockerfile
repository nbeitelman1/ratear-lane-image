# RatEar champion pipeline image for the RunPod lane.
#
# WHY THIS IMAGE EXISTS (profiling-2026-12-31.md, fix #4): on the Colab lane
# every fresh runtime pays a full pip install of the stack (~4-10 min) plus
# first-load model downloads, and measured provisioning overhead ran 30-36 min
# per tape on the Dec 29-30 runs - all inside a connected, billing session.
# This image bakes the dependencies AND the models in, so a pod boots ready:
# the anti-provisioning measure. Build checklist + what is unverified:
# see README.md in this folder.
#
# Stack pins reproduce the PROVEN Dec 30, 2026 Colab runtime exactly:
#   torch 2.8.0 (cu128), whisperx 3.8.6, pyannote.audio 4.2.0,
#   speechbrain 1.1.2, shazamio 0.9.0
# RUNBOOK CUDA rule: do NOT pip-install explicit nvidia-cublas/cudnn-cuXX
# packages - they clobber the torch build's lib dirs. The launcher (run.sh
# from the harness) already points LD_LIBRARY_PATH at the pip nvidia libs.

# Base tag: verify the exact current tag at build time (README checklist #1).
# Alternative: runpod/pytorch equivalent tag if SSH conventions are preferred
# over the self-contained entrypoint below.
FROM pytorch/pytorch:2.8.0-cuda12.8-cudnn9-runtime

ENV DEBIAN_FRONTEND=noninteractive \
    HF_HOME=/opt/hf-cache \
    TORCH_HOME=/opt/torch-cache \
    PYTHONUNBUFFERED=1

# ffmpeg: harness audio work + song-ID sampling. rclone: Drive in/out.
# openssh-server: the controller drives the pod over SSH, as with gputty.
RUN apt-get update && apt-get install -y --no-install-recommends \
      ffmpeg \
      rclone \
      openssh-server \
      curl \
      ca-certificates \
      procps \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /var/run/sshd /root/.ssh \
    && sed -i 's/#PermitRootLogin prohibit-password/PermitRootLogin prohibit-password/' /etc/ssh/sshd_config

# Python stack (pins above). --no-cache-dir keeps the image lean.
RUN pip install --no-cache-dir \
      whisperx==3.8.6 \
      pyannote.audio==4.2.0 \
      speechbrain==1.1.2 \
      shazamio==0.9.0

# ---- model bake -------------------------------------------------------------
# Whisper large-v3 (faster-whisper weights) + wav2vec2 alignment model.
RUN python3 - <<'PYEOF'
from faster_whisper.utils import download_model
download_model("large-v3")
import whisperx
whisperx.load_align_model(language_code="en", device="cpu")
print("baked: faster-whisper large-v3 + wav2vec2 align model")
PYEOF

# ECAPA speaker embedder. WORKDIR matters: SpeechBrain's default cache path
# is relative to the process working directory, and the harness runs from
# /content/work - so bake from the same directory the harness will run in.
WORKDIR /content/work
RUN python3 - <<'PYEOF'
from speechbrain.inference.speaker import EncoderClassifier
EncoderClassifier.from_hparams(source="speechbrain/spkrec-ecapa-voxceleb",
                               run_opts={"device": "cpu"})
print("baked: ECAPA-TDNN embedder")
PYEOF

# pyannote diarization is a GATED Hugging Face model - baking it needs the
# owner's HF token as a BuildKit secret (never an ARG/ENV, never in a layer):
#   docker build --secret id=hf_token,src=<path-to-hf_token.txt> .
# Without the secret the build still succeeds; the model then downloads on
# the first pod run and persists in the volume-backed HF cache path only if
# HF_HOME is volume-mounted - see README checklist #4 for the warm-up step.
RUN --mount=type=secret,id=hf_token \
    if [ -f /run/secrets/hf_token ]; then \
      HF_TOKEN="$(cat /run/secrets/hf_token)" python3 -c \
        "from pyannote.audio import Pipeline; Pipeline.from_pretrained('pyannote/speaker-diarization-community-1'); print('baked: pyannote speaker-diarization-community-1')"; \
    else \
      echo "BUILD NOTE: no hf_token secret supplied - pyannote NOT baked (see README checklist #4)"; \
    fi

# ---- pod entrypoint -----------------------------------------------------------
# RunPod passes the owner's PUBLIC_KEY env var; install it and serve SSH.
# The pod idles on `sleep infinity` between controller commands - and the
# controller TERMINATES the pod when the run ends, so this idle is bounded
# by the run, never open-ended.
COPY pod-entrypoint.sh /usr/local/bin/pod-entrypoint.sh
RUN chmod +x /usr/local/bin/pod-entrypoint.sh

EXPOSE 22
WORKDIR /content/work
ENTRYPOINT ["/usr/local/bin/pod-entrypoint.sh"]
