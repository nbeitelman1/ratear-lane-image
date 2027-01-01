# ratear-lane-image

The RunPod GPU lane image for [RatEar v2](https://github.com/nbeitelman1/ratear-v2).

RatEar transcribes all-day recordings hands-off. This repo is not the
transcriber itself — it is the container image that runs on a rented GPU pod:

1. A controller rents a GPU pod with this image.
2. The pod boots ready — dependencies and models are already baked in.
3. The controller connects over SSH, the harness downloads audio, transcribes
   it with Whisper large-v3, diarizes and identifies speakers, and returns a
   transcript.
4. The controller terminates the pod. You pay only for the minutes used.

In production runs, a 2 h 53 m tape transcribed in about 9 minutes of GPU
time. Cost per tape in the Dec 31, 2026 runs was roughly $0.04–$0.29,
depending on tape length and GPU.

## Why bake an image at all?

On the earlier Colab lane, every fresh runtime paid a full `pip install`
(about 4–10 minutes) plus first-load model downloads. Measured provisioning
overhead was 30–36 minutes per tape — inside a connected, billing session.

This image removes that overhead: the stack and the models are in the image,
so a pod boots ready to work.

## What's inside

Base: `pytorch/pytorch:2.8.0-cuda12.8-cudnn9-runtime`

Pinned Python stack — the exact stack proven on Dec 30, 2026:

| Package | Version |
| --- | --- |
| torch | 2.8.0 (cu128, from the base image) |
| whisperx | 3.8.6 |
| pyannote.audio | 4.2.0 |
| speechbrain | 1.1.2 |
| shazamio | 0.9.0 |

System packages: `ffmpeg`, `rclone`, `openssh-server`, `curl`,
`ca-certificates`, `procps`.

Models baked at build time:

- faster-whisper **large-v3** (Whisper)
- wav2vec2 alignment model (via WhisperX, English)
- ECAPA-TDNN speaker embedder (`speechbrain/spkrec-ecapa-voxceleb`)
- pyannote speaker diarization (`pyannote/speaker-diarization-community-1`) —
  **only if** a Hugging Face token is supplied as a BuildKit secret at build
  time (see below). It is gated, so it is never baked from a token passed as
  an `ARG` or `ENV`, and no token ever lands in an image layer.

Do not `pip install` explicit `nvidia-cublas` / `nvidia-cudnn-cuXX` packages
on top of this stack — they clobber the torch build's library directories.
The harness launcher points `LD_LIBRARY_PATH` at the pip nvidia libs.

## Configuration — env vars only, nothing baked in

This image contains **no** credentials, no `rclone.conf`, no API keys, no
account / pod / volume IDs, and no personal paths. All configuration is
supplied at runtime:

| Variable | Required | Purpose |
| --- | --- | --- |
| `PUBLIC_KEY` | Yes, for SSH control | Your SSH public key. The entrypoint writes it to `/root/.ssh/authorized_keys`, starts `sshd`, then holds with `sleep infinity` until the controller terminates the pod. |
| `HF_TOKEN` | Only on first run if pyannote was not baked | Downloads the gated pyannote model at runtime. If `HF_HOME` is on a persistent volume, that download persists. |
| `HF_HOME` | No (default `/opt/hf-cache`) | Hugging Face cache location in the image. Mount a volume here to persist models downloaded at runtime. |
| `TORCH_HOME` | No (default `/opt/torch-cache`) | Torch cache location in the image. |

For file transfer, the harness supplies its own `rclone` configuration at
runtime (for example from environment variables or a mounted file). Never
commit an `rclone.conf`, a token file, or a RunPod API key to this repo, and
never bake one into the image.

## Build

Locally:

```bash
docker build -t ghcr.io/nbeitelman1/ratear-lane:latest .
```

To also bake the gated pyannote model, supply your Hugging Face token as a
BuildKit secret (a local file containing only the token — do not commit it):

```bash
docker build --secret id=hf_token,src=<path-to-hf_token.txt> \
  -t ghcr.io/nbeitelman1/ratear-lane:latest .
```

Without the secret the build still succeeds; pyannote then downloads on the
first pod run (see `HF_TOKEN` above).

Before a build, verify the exact current base-image tag — the Dockerfile
pins `pytorch/pytorch:2.8.0-cuda12.8-cudnn9-runtime` to reproduce the proven
runtime. An alternative is the equivalent `runpod/pytorch` tag if you prefer
RunPod's SSH conventions over the self-contained entrypoint here.

### GitHub Actions build

`.github/workflows/build-image.yml` builds and pushes to GHCR on every push
to `main` and on manual dispatch:

- Tags: `ghcr.io/nbeitelman1/ratear-lane:latest` and `:<commit-sha>`
- It first frees runner disk space — the stock runner's ~14 GB free disk
  cannot hold the CUDA base image plus this stack.
- If the `HF_TOKEN` repository secret is set, it is passed to the build as
  a BuildKit secret so pyannote is baked. If it is not set, the workflow
  warns and builds without baking pyannote. No secret value is printed.

## Use on RunPod

1. Create a GPU pod using the built image
   (`ghcr.io/nbeitelman1/ratear-lane:latest`).
2. Pass your public key as the `PUBLIC_KEY` environment variable.
3. Optionally mount a persistent volume at `/opt/hf-cache` if you rely on
   runtime model downloads.
4. Connect over SSH from your controller, run your transcription harness
   from `/content/work` (the image's working directory — the ECAPA model
   was baked from that directory, and SpeechBrain's cache path depends on
   it), and fetch the transcript out (for example with `rclone`, configured
   at runtime).
5. Terminate the pod when the run ends. The entrypoint's `sleep infinity`
   idle is bounded by the run — it is not an open-ended server.

## Files

- `Dockerfile` — the lane image: stack, baked models, entrypoint wiring.
- `pod-entrypoint.sh` — installs `PUBLIC_KEY`, generates SSH host keys,
  starts `sshd`, holds the pod open.
- `.github/workflows/build-image.yml` — Buildx build and GHCR push.

## Related

- [ratear-v2](https://github.com/nbeitelman1/ratear-v2) — the public RatEar
  v2 project: Rust supervisor, durable queue, and the RunPod lane controller
  that uses this image.

## License

MIT — see [LICENSE](LICENSE). Copyright (c) 2026-2027 Nathan Beitelman.
