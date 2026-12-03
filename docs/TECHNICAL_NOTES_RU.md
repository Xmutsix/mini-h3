# Mini-H3 AV v1 — технические заметки

- Максимальная временная геометрия: 345 кадров при 24 FPS = 14.375 s; выход Video VAE — T=102.
- Audio VAE: 32 kHz, stereo batch size 2, hop length 800; максимальное окно соответствует 575 аудиопозициям.
- Video VAE posterior: сэмплирование CPU epsilon; image anchor использует тот же epsilon, что и video t=0.
- Audio VAE posterior: mode/mean.
- Qwen: H3-совместимая последовательность без chat template, BOS/EOS и текстового prompt. Кэшируются только `hidden_states[29]` на позициях image_pad.
- Промежуточные MP4/WAV не записываются: декодированные RGB и PCM находятся в RAM.
- Отсутствующий звук отмечается через metadata `has_audio=false`; искусственная тишина не создаётся.
