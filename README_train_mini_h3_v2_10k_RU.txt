MINI-H3 V2 — 10 000 TRAINING STEPS + PERIODIC MP4
=================================================

1) Copy this file to:
   C:\Users\Dmitriy\Desktop\mini-h3\scripts\train_mini_h3_v2_10k_with_video.py

2) Make sure these already-existing scripts remain in the same scripts folder:
   - generate_mini_h3_v2_video.py
   - sample_mini_h3_v2_euler.py
   - decode_mini_h3_v2_reference.py

3) Run from the project root:

   cd C:\Users\Dmitriy\Desktop\mini-h3
   python scripts\train_mini_h3_v2_10k_with_video.py

DEFAULTS
--------
- 10,000 additional optimizer steps from:
  outputs\transformer_v2\overfit_v2_continue\model_latest.safetensors
- 117.75M parameters, Qwen layer 29
- AdamW is re-created at the start because the V2 checkpoint contains model weights only.
- LR 1e-5, cosine decay to 1e-6, warmup 100 steps
- Fixed validation every 250 steps
- Model + complete optimizer/RNG state saved every 1,000 steps
- At every 1,000 steps, generate MP4s for A, B, and C
- Euler 50 steps, fixed initial-noise seed 12345, condition seed 42
- All 3 samples at every checkpoint use the same sampling settings for visual comparison.

OUTPUTS
-------
Training:
  outputs\transformer_v2\overfit_v3_10k\
    model_latest.safetensors
    training_state.pt
    training_log.csv
    validation_history.json
    training_config.json
    checkpoint_metrics.json
    run_summary.json

Videos (three MP4s at each checkpoint):
  outputs\transformer_v2\generation_v2\videos\

Each filename includes the training step, for example:
  segment_A_overfit_v3_10k_step_001000_seed12345_euler50_decoded.mp4

The same folder also receives contact sheets, first/middle/last frames,
anchor comparisons and decoder metrics.

RESUME AFTER INTERRUPTION
-------------------------
A durable training_state.pt is written at every checkpoint boundary.
To resume the same run, use:

  python scripts\train_mini_h3_v2_10k_with_video.py `
    --resume-state "outputs\transformer_v2\overfit_v3_10k\training_state.pt"

Keep the default --run-name (overfit_v3_10k) and --steps (10000).
The script restores model weights, AdamW moments and RNG states. CSV rows
beyond the last saved checkpoint are truncated before resuming.

NOTES
-----
- Default sample-segments is A B C. To generate only A each checkpoint:
  add --sample-segments A
- To generate only one video at each checkpoint saves GPU time and disk space.
- If reference decoder FP32 weights do not fit because another application
  occupies VRAM, add --mixed-linear-storage.
- If you want training without MP4 generation, add --no-generation.
- The script offloads model, optimizer moments and training tensors to CPU
  while separate sampler/decoder processes generate each checkpoint's MP4s.
- Existing VAE/Qwen/packed caches and the V2 starting checkpoint are read-only.
- This is an overfit experiment on three related clips, not general-purpose
  video-generator training.
