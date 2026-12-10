# Earth textures (Earth mode globe)

| File | Source | License |
|---|---|---|
| `day.jpg` | NASA Visible Earth, Blue Marble: Next Generation ("Whole world - land and oceans", via Wikimedia Commons), scaled to 4096×2048 | Public domain (NASA) |
| `night.jpg` | NASA Earth Observatory, Black Marble "The earth at night" (via Wikimedia Commons), greyscale, 2048×1024 | Public domain (NASA) |
| `clouds.jpg` | Solar System Scope, "8k earth clouds" (https://www.solarsystemscope.com/textures/, via Wikimedia Commons), greyscale, 2048×1024 | CC BY 4.0 — credit: Solar System Scope |
| `night_clouds.png` | Lossless channel packing of the two grayscale sources above: R = NASA night lights, G = Solar System Scope clouds, B = 0, implicit alpha = 255; 2048×1024 RGB | NASA public domain + CC BY 4.0 — credit: Solar System Scope |

Rendered by `shaders/earth.frag`; the ocean colour of `day.jpg` (RGB 11,10,50) is detected and replaced by the shader's own ocean. The original `night.jpg` and `clouds.jpg` remain reproducible source inputs in the repository; `pubspec.yaml` bundles only `day.jpg`, `night_clouds.png`, and this attribution file.

Generate or verify the packed asset with Python 3 and Pillow 13.0.0:

```sh
python3 tools/pack_earth_textures.py
python3 tools/pack_earth_textures.py --check
```

The generator does not resize or recolour either grayscale input. It checks every decoded R/G pixel against the corresponding source, writes opaque RGB PNG (so Flutter's premultiplied alpha cannot corrupt the masks), and verifies the encoded output. Night and clouds retain independent UV coordinates in the shader, including the original cloud drift speed. With Pillow 13.0.0, the generated file is 2,411,511 bytes and its SHA-256 is `24e353ff2bfa3695619b53776ab0d86a45db0605972b5b613493e7de47720600`.

The runtime decodes day at 2048×1024 and the packed texture at 2048×1024. Their RGBA8888 storage is approximately 8 MiB each, 16 MiB combined (previously 32 + 8 + 8 = 48 MiB). Original day texel spacing is retained for the shader's coastal shelf offsets. The packed PNG increases compressed application assets by about 1.6 MB compared with the two grayscale JPEGs; it removes one resident GPU texture and does not reduce the two samples needed for independently drifting clouds and stationary night lights.
