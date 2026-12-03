# Mini-H3 v0.5 — motion-focused overfit experiment

This stage keeps the tested v0.3 Unified Transformer architecture unchanged. It changes the one-clip test data and the training objective to investigate the motion breakup seen in the v0.4 GIF.

## What changed

1. A fresh synthetic clip is prepared at 128x128 with the same static scene layout, a larger 32px red ball, and 8px horizontal movement per frame (v0.4 used a 22px ball and 5px movement).
2. FLUX.2 VAE tokens are cached with the existing, validated `scripts/test_vae.py` loader and patchification functions.
3. Qwen3.5 embeddings are cached for a caption that matches the new scene.
4. Training continues from `outputs/v04_overfit/checkpoint_best.safetensors` by default, using a lower learning rate.
5. The objective combines ordinary Flow Matching MSE, motion-weighted token MSE, and a small temporal-delta loss.

This is still a single synthetic clip experiment. It does not establish general video generation.

## Required existing project files

The archive is designed to be merged into the existing `mini-h3` folder. It expects:

```text
mini-h3/
  vae/flux2-vae.safetensors
  scripts/test_vae.py
  src/mini_h3_transformer.py          # tested v0.3 Transformer
  src/mini_h3_text_encoder.py         # tested Qwen text encoder
  outputs/v04_overfit/checkpoint_best.safetensors
  outputs/v04_overfit/checkpoint_best.json
```

Do not overwrite the tested Transformer, VAE helper, or Qwen encoder with this archive. The v0.5 scripts import them from the existing project.

## Step 1 — prepare the v0.5 sample and caches

```powershell
Set-Location "C:\Users\Dmitriy\Desktop\mini-h3"
python .\scripts\prepare_motion_clip_v05.py
```

The preparation script creates `outputs/v05_motion/` before writing the contact sheet (this also works on a clean project folder).

This writes:

- `datasets/clips/v05_motion/frame_00.png` ... `frame_08.png`
- `datasets/captions/v05_motion.txt`
- `cache/vae_latents/v05_motion_clip.safetensors`
- `cache/text_embeddings/v05_motion_caption.safetensors`
- `outputs/v05_motion/source_contact_sheet.png`

The old v0.4 caches are not overwritten.

The preparation script loads the VAE first, releases it, then loads Qwen, reducing simultaneous GPU memory use. Qwen weights are expected to be available from the existing Hugging Face cache or the network.

## Step 2 — train v0.5

```powershell
python .\scripts\train_mini_h3_v05.py
```

Defaults:

- 1,500 fine-tuning steps
- FP16 autocast with FP32 master weights
- AdamW, learning rate 1e-5
- motion weights computed from consecutive target/reference latent token differences
- total loss = `0.35 * uniform_flow + 0.65 * motion_weighted_flow + 0.05 * temporal_delta`
- fixed-noise validation at t = 0.1, 0.3, 0.5, 0.7, 0.9
- checkpoints every 500 steps
- best checkpoint selected by the same combined validation objective
- generation preview from the best checkpoint at the end

Useful options:

```powershell
python .\scripts\train_mini_h3_v05.py --steps 300 --no-sample
python .\scripts\train_mini_h3_v05.py --precision fp32 --steps 300
python .\scripts\train_mini_h3_v05.py --fresh
python .\scripts\train_mini_h3_v05.py --init-checkpoint .\outputs\v04_overfit\checkpoint_best.safetensors --steps 1500
```

`--fresh` starts from random model weights; by default the script fine-tunes the v0.4 best checkpoint. The optimizer state is new; v0.4 did not save optimizer state.

## Step 3 — generate again

```powershell
python .\scripts\generate_mini_h3_v05.py
```

Optional sampling controls:

```powershell
python .\scripts\generate_mini_h3_v05.py --steps 50 --seed 2027
python .\scripts\generate_mini_h3_v05.py --steps 100 --seed 2027
```

## Outputs

`outputs/v05_motion/` contains:

- `training_log.csv` — train and fixed-validation total/uniform/motion/temporal components
- `training_summary.json`
- `checkpoint_best.safetensors` and config sidecar
- `checkpoint_final.safetensors` and config sidecar
- periodic checkpoints
- `sample_best/mini_h3_v05_generation.gif`
- `sample_best/target_vs_generated.png`
- `sample_best/generation_summary.json`

The target-vs-generated contact sheet and pixel PSNR are diagnostics for this synthetic overfit clip only.

## Interpretation

Euler 25/50/100 step similarity indicates that numerical integration is probably not the main limitation above 25 steps. The v0.5 experiment instead tests whether the model benefits from a more visible motion target and a loss that pays more attention to changing spatial-temporal tokens.

The motion map is derived only from known clean training targets. It is a loss weight; it is not supplied to the model during inference.

The temporal term compares consecutive-frame differences. It does not penalize frames for being different; it penalizes the model when its predicted changes disagree with the training clip's changes.

The v0.5 combined loss is not directly comparable with v0.4's plain MSE because the dataset and objective have changed.
