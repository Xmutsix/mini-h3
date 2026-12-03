# Mini-H3 AV v1

This is a separate audio/video model branch. It does not modify the existing
`mini_h3_v3` video-only model.

## Architecture

- Video uses the existing v3 `MiniH3V3Block`: factorized spatial attention per
  latent frame, temporal attention per spatial coordinate, and SwiGLU FFN.
- Audio consumes the original H3 stereo Audio-VAE latent layout `[B,2,32,A]`.
  The two channels are concatenated per audio time position and processed by a
  compact temporal DiT branch.
- Every AV block exchanges information in both directions. Each video frame is
  spatially pooled to one temporal summary; those summaries attend to the audio
  sequence, and audio tokens attend back to the frame summaries. The returned
  video context is broadcast across that frame's spatial grid.
- Cross-modal attention therefore scales with `T*A`, not the square of the full
  video-plus-audio token count. The video pathway never builds dense attention
  across `T*H*W` tokens.
- Video and audio have independent flow timesteps and independent Gaussian
  noise. The model predicts both velocity fields in the same forward pass.
- The first-frame VAE patches and prompt-free Qwen3-VL features condition video
  in the same coordinate-aligned way as v3. Audio is conditioned jointly through
  the learned video/audio exchange.

## Files

- `src/mini_h3_av_v1/model.py` — AV model and flow-matching input helper.
- `configs/mini_h3_av_v1.json` — initial RTX 3060 12 GB training candidate.
- `scripts/smoke_test_mini_h3_av_v1.py` — small synthetic forward/backward smoke test.
- `scripts/profile_mini_h3_av_v1.py` — one full-geometry synthetic forward/backward/AdamW step with CUDA memory reporting.

## Import requirement

The model imports the existing v3 primitives from `mini_h3_v3.model`. Keep the
current `src/mini_h3_v3/model.py` in place. From the project root, run scripts
with `PYTHONPATH=src` (PowerShell example below).

```powershell
$env:PYTHONPATH = "src"
python .\scripts\smoke_test_mini_h3_av_v1.py --device cpu --layers 2
```

The small synthetic test verifies shape flow, finite outputs/gradients and that
both AV exchange directions are trainable. It is not a GPU memory benchmark or
evidence of generation quality.

For the target 14.375-second geometry on the RTX 3060, run this single-step
memory profile from the project root:

```powershell
$env:PYTHONPATH = "src"
python .\scripts\profile_mini_h3_av_v1.py --layers 12 --latent-frames 102 --grid-h 32 --grid-w 18 --audio-tokens 575
```

This executes one full-size synthetic forward, backward and AdamW update using
BF16 autocast. It tests model memory fit, not the real latent-cache pipeline.

## Current scale choice

The config starts at 12 shared AV blocks, video width 768 and audio width 384
(267,055,300 parameters). This deliberately does not inherit the 30-layer
video-only depth: the AV branch adds audio self-attention and bidirectional
cross-modal attention. Full-geometry RTX 3060 memory fit must be measured on the
target machine before a long run.

## Flow convention

For each modality independently:

`x_t = t * x_clean + (1 - t) * epsilon`

`target_velocity = x_clean - epsilon`

The audio and video timesteps are sampled separately. The helper
`make_av_flow_matching_inputs(...)` constructs the noised inputs and targets.

## Deliberate non-goals in this first code drop

- Dataset decoding/caching is not included yet.
- No separate text-caption encoder is introduced; image conditioning remains
  the already-validated first-frame VAE + Qwen visual feature path.
- This model branch does not claim that synchronized audiovisual generation
  quality has been demonstrated. That requires training and actual sampling.
