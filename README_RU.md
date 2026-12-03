# Mini-H3 v2 — Transformer core starter

Этот пакет содержит первый масштабированный video-only Transformer core и smoke-test на одном shard `h3_packed_v1`.

## Архитектурные решения

Модель повторяет структурные принципы MiniMax H3 из официальной реализации Diffusers:

- одна packed sequence: `[Qwen context | keyframe condition | target video]`;
- полный self-attention по общей последовательности, без cross-attention;
- отдельные `context_embedder` и `proj_in` для Qwen context и VAE video rows;
- двухслойный Token Refiner без RoPE и AdaLN;
- трёхосевая RoPE по `(t,h,w)`;
- Q/K RMSNorm;
- pre-norm Transformer block с modality-aware AdaLN;
- SwiGLU FFN;
- timestep embedding и отдельный final AdaLN norm;
- единственная video output head; audio pathway пока отсутствует.

Modality IDs оставлены H3-совместимыми: video=0, text=1, audio=2. AdaLN содержит три modality slots, хотя audio сейчас не подаётся.

## Размер модели v2 (предварительный профиль для RTX 3060 12 GB)

- 8 Transformer blocks
- approximately 117.75M trainable parameters
- hidden size 768
- 8 attention heads × 96 head dim
- FFN 2048
- 2 Token Refiner blocks
- Qwen context dim 4096, выбранный слой `hidden_states[29]`
- VAE patch input/output dim 96 (`24 × 1 × 2 × 2`)
- patch `(1,2,2)`
- RoPE frequency dim 16, theta 10000
- полный sequence length 6516
- BF16 autocast + FP32 master parameters в smoke-test
- gradient checkpointing
- PyTorch SDPA (автоматический выбор Flash / memory-efficient backend)

Это уменьшенная архитектура для обучения с нуля, не checkpoint-compatible копия исходного H3. Существующие H3 weights не загружаются.

## Поток данных

- condition rows: 108, всегда первые в `video_indices`;
- target rows: 6156, идут после condition rows;
- text context: 252 строки;
- packed sequence: 252 + 108 + 6156 = 6516.

Для одной обучающей выборки:

```text
condition_t = 0.999
condition_xt = 0.999 * condition_x0 + 0.001 * condition_noise

target_t is supplied by the caller (smoke-test uses fixed t=0.5)
target_xt = target_t * target_x0 + (1-target_t) * target_noise
target_velocity = target_x0 - target_noise
```

Это H3 timestep convention: `t=1` — чистые данные, `t=0` — чистый шум. Текстовые строки наследуют target video timestep. Keyframe rows используют 0.999. Loss рассчитывается только по 6156 target video rows, не по 108 condition rows. Распределение целевого `t` для настоящего обучения пока не зафиксировано: значение 0.5 используется только в одношаговом smoke-test и не выдаётся за официальный H3 training sampler.

## Установка файлов в существующий проект

Распаковать содержимое архива так, чтобы появились:

```text
mini-h3/
  src/mini_h3_v2/model.py
  src/mini_h3_v2/__init__.py
  configs/mini_h3_v2.json
  scripts/smoke_test_transformer_v2.py
  README_RU.md
```

Существующие каталоги и кэши не заменять.

## Smoke-test

Сначала можно проверить модуль на CPU на крошечной синтетической конфигурации (без пользовательских кэшей):

```powershell
python scripts\test_model_core_cpu.py
```

Полный GPU-тест использует segment A и production geometry.

Зависимости уже используются в проекте: PyTorch, safetensors. Запуск из корня проекта:

```powershell
python scripts\smoke_test_transformer_v2.py --segment A --qwen-layer 29
```

Скрипт загружает только shard A, делает один flow-matching forward, backward, gradient check и один временный AdamW step. Веса модели не сохраняются. Никакие VAE/Qwen/packed cache files не изменяются.

Полезные параметры:

```powershell
python scripts\smoke_test_transformer_v2.py --segment B --qwen-layer 28
python scripts\smoke_test_transformer_v2.py --segment C --qwen-layer 30
python scripts\smoke_test_transformer_v2.py --skip-optimizer-step
```

Если тест упирается в память, сначала запустить `--skip-optimizer-step` и сохранить лог. Не уменьшать sequence length: это меняет задачу, а не только профиль памяти.

## Ограничения

- Не реализованы аудио-токены, audio projection/head и аудио scheduler.
- Не реализована inference pipeline и Euler scheduler; текущая цель — проверить обучение одного forward/backward.
- Не реализовано multi-sample batching.
- Это Dataset v1 из трёх 8-секундных клипов одного источника; тест демонстрирует работу кода и способность переобучаться на малом наборе, но не доказывает generalization.
- Перед первым длительным обучением нужно проверить точность packed RoPE/timestep indices на сохранённых shard, затем провести ablation Qwen layers 28/29/30.
