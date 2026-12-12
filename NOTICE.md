# Notices

The localization incorporates software and dictionaries from the projects linked in README.md. Their license texts are in localization/upstream. Acorn and Node.js are distributed under their own licenses. Acorn is installed with npm; the Node.js license is included in licenses/NODE-LICENSE.txt and in releases that bundle Node.js.

The regional patch changes occurrences of a byte string in an existing local installation. Releases do not include Google Antigravity application binaries.

## iOS 27 Liquid Glass Shaders & Design Mathematics

The installer UI renderer (`installer/Install.ps1` and `installer/Conflicts.ps1`) implements CPU optical shaders, superellipse curvature (`sdRR` / `SdSquircleBox`), Snell refraction formulas, two-kernel blur mixing, OKLab glare lifting, Dark Mode `outerContour` tone calibration, and spring-physics animation curves inspired by and adapted from the following open-source repositories:

- **lzq20121022-tech/the-best-liquid-glass** (MIT License, Copyright (c) 2026 lzq20121022-tech) — superellipse corner SDF, quartic rim elevation slope, Snell refraction shift, chromatic dispersion bands, OKLab specular glare
- **shayann07/liquidglass** (Apache License 2.0, Copyright (c) 2026) — two-kernel blur composition (`two-kernel` / `DetailCross4`), `BevelSlope4` + `SnellShift`, internal thickness fold, Dark Mode `outerContour`, two-pass `through` composite
- **iyinchao/liquid-glass-studio** (MIT License, Copyright (c) 2024 Charles Yin) — Dark edge directional contour phase and Fresnel rim reflection
- **onlymoein/liquidglass** (MIT License, Copyright (c) 2026 Kelvin Zhang, Moein Saharkhiz) — Dark Mode luminance lift, pointer-tracked radial spotlight decay, and spring/press interaction curves
- **renocrypt/ios27-duo-kit** (Apache License 2.0) — Dark Mode saturation, tonal calibration, and hairline rim contour weights
- **seunghan91/ios27-design-system** (MIT License, Copyright (c) 2026 Dcode Labs / Seunghan Kim) — iOS 27 spring curves and dark glass material tokens

