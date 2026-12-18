# llm

- Models arrive without a manual step:
    - vLLM's `model-fetch` step downloads its pinned model into the service's cache at apply, as the cold download would
      miss the first request's ready timeout. vLLM is set up only beside an AMD GPU of 12 GiB or more (its own
      `VRAM_MIN`).
    - `llm/ollama` runs `ollama-ensure-models` once per pin set and script version (its `--key`), only with
      `pull_models` and beside a GPU of 8 GiB or more (`VRAM_MIN`). With `prune_unpinned` (default on) it removes every
      model it does not pin: a model pulled by hand is gone on the next run.
    - `llm/comfyui` downloads its image and 3D checkpoints in its `models` step, only with an AMD GPU of 12 GiB or more
      (`VRAM_MIN`).
    - `llm/alpaca` fetches whisper's speech model.
- Models are pinned: vLLM by hub commit (`model_revision`), ollama by manifest sha256 in `ollama-ensure-models.nu`,
  ComfyUI by hub commit and file sha256 (`MODELS`). ComfyUI's venv is `uv.lock`'s, torch from the ROCm index.
- `llm/comfyui` is a user service: the editor at http://127.0.0.1:8188 (socket-activated, stops `idle_min` minutes, 10,
  after the last tab closes), outputs in `~/pictures/comfyui`.
- `comfy-gen` (`llm/comfyui/scripts/comfy-gen.nu`) drives ComfyUI's API without the editor; `--json` for scripts:
    - `texture <prompt>`: Flux, then `pbr-maps.py` in ComfyUI's venv makes it seamless and derives normal, roughness and
      height.
    - `3d <image|prompt>`: Hunyuan3D 2.1, shape only, as core ComfyUI has no texture stage. A prompt's reference is
      drawn on a green screen; `object-prep.py` keys it out, crops and centres the object on white, else a shadow or
      floor comes back as geometry and a light object on a light background vanishes. ComfyUI's models are unloaded
      first, as flux still loaded makes its memory manager fail loading hunyuan.
    - `image <prompt>`.
    - Blender's `comfy_generate` extension (`creating/blender`) is a sidebar over it: texture the selection, generate a
      mesh.
- Models are not backed up. GPU access comes from `rocm/compute`.
