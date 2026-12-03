MINI-H3 LATENT INTERPOLATION DIAGNOSTIC

1) Copy the contents of this bundle into the mini-h3 project root.
   Merge the included scripts folder with your existing scripts folder.

2) The default PowerShell scenario uses this generated Euler latent file:
   outputs\h3_sampler_full_compare_20261120_123752_272\run_20261120_123756\euler\generated_latents.safetensors

3) Run from PowerShell in the project root:
   powershell.exe -ExecutionPolicy Bypass -File .\run_h3_latent_interpolation.ps1

The scenario creates alpha values 0, 0.05, 0.10, 0.25, 0.50, 0.75 and 1.0.
It decodes each video variant, decodes the generated audio once, and muxes the same
WAV audio into each MP4. Original caches and checkpoints are not modified.

To use another generated latent path:
   powershell.exe -ExecutionPolicy Bypass -File .\run_h3_latent_interpolation.ps1 -GeneratedLatents "relative\path\to\generated_latents.safetensors"
