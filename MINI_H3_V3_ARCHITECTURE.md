# Mini-H3 v3 — architecture draft 1

## Goal

A video-only, first-frame-conditioned latent video generator that can process H3 VAE patch sequences up to 102 latent frames without dense self-attention over the complete spatiotemporal sequence.

## Inputs

- Noisy target video patches: `[B, T*H*W, 96]`.
- First-frame H3 VAE condition patches: `[B, H*W, 96]`.
- Prompt-free Qwen3-VL hidden states at index 29: `[B, H*W, 4096]`.
- One flow-matching timestep per sample.
- Dynamic `T`, `H`, and `W`; current plan is batch size 1 / same-geometry batches.

The VAE patch size remains `(1,2,2)`, with 24 latent channels, so the patch dimension is 96.

## Core block

Each of the 8 transformer blocks performs three residual branches:

1. **Spatial attention:** independent full attention for each latent frame over `H*W` patches.
2. **Temporal attention:** independent full attention for each spatial coordinate over `T` latent frames.
3. **SwiGLU FFN:** token-wise feed-forward processing.

Each branch has its own RMSNorm and timestep-conditioned AdaLN shift/scale/gate. Both attention operations use Q/K RMSNorm, 3-axis H3 RoPE, and PyTorch SDPA. Gradient checkpointing is enabled for training.

This is factorized global spatiotemporal attention, not a local-window approximation: a token can communicate across space within a frame and across time at a fixed spatial coordinate. Alternating the two axes allows global spatiotemporal information to propagate without a dense `(T*H*W)^2` matrix.

## Conditioning

The first-frame VAE condition and Qwen visual features are aligned to the same `H*W` coordinate grid. They are projected to the model width, fused per spatial coordinate, and injected into every video frame through a learned gated side path in every block.

The Qwen suffix test established that visual-prefix hidden states are unchanged when text is appended, so the conditioner can remain prompt-free. H3's dynamic condition noise augmentation at `t=0.999` remains a training-time operation; it is not baked into a static cache.

## Preserved conventions

- H3 VAE latent channels: 24.
- H3 patch size: `(1,2,2)`.
- Qwen layer index: 29 (after decoder block 28).
- H3 3-axis RoPE coordinate conventions: aspect-normalized spatial positions and nonuniform temporal pattern `(5/3)*(1,4,4,4,4)`.
- Flow path: `x_t = t*x0 + (1-t)*epsilon`.
- Velocity target: `x0 - epsilon`.
- Condition timestep: `0.999`.
- Output predicts target video velocity only.

## Attention complexity

Let `T` be latent time and `S=H*W` patches per frame.

- Dense full attention: `O((T*S)^2)` pairwise query-key interactions per head.
- v3 factorized attention: `O(T*S^2 + S*T^2)` per head.

For 576 patches/frame and 102 latent frames, this is 39,833,856 factorized pairs versus 3,451,797,504 dense pairs (about 86.65x fewer; exact ratio is printed by the smoke-test). The attention maps are never formed explicitly; SDPA handles each axis independently.

## Initial scale

- 8 blocks.
- Hidden size 768.
- 8 attention heads; head dimension 96.
- SwiGLU inner dimension 2048.
- Qwen feature width 4096.
- FP32 master parameters with CUDA BF16 autocast.
- Batch size 1.
- Gradient checkpointing on.

This is a candidate configuration, not yet validated on the user's GPU at full 102-frame length. The CUDA smoke-test must establish actual memory and step time before training.

## Compatibility

The v3 architecture is not checkpoint-compatible with Mini-H3 v2. Existing v2 checkpoints, cache shards, model files and scripts must remain untouched. v3 starts from random initialization unless a separate, carefully tested weight-transfer utility is designed later.

## Acceptance criteria before training

1. Tiny CPU forward/backward test passes.
2. CUDA BF16 forward/backward and AdamW step pass on RTX 3060.
3. 57-frame and 102-frame shape tests pass without OOM.
4. Spatial and temporal Q/K RoPE shapes match each geometry.
5. Gradients are finite and reach video, anchor and Qwen projections.
6. Measured peak VRAM and step time are recorded.
7. Only then connect real H3 VAE/Qwen caches and start overfit training.
