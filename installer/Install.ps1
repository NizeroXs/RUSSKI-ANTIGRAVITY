param(
    [switch]$WithRussian,
    [switch]$NoGui,
    [switch]$SkipConflictScan,
    [ValidateSet('gui', 'install', 'restore', 'status')][string]$Action = 'gui',
    [string]$AppPath
)

$ErrorActionPreference = 'Stop'

$glassCs = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;

public class Win32WindowOwner : System.Windows.Forms.IWin32Window {
    private readonly IntPtr _hwnd;
    public Win32WindowOwner(IntPtr hwnd) { _hwnd = hwnd; }
    public IntPtr Handle { get { return _hwnd; } }
}

public static class LiquidGlassRenderer {
    private static double Clamp01(double v) { return v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v); }
    private static double SmoothStep(double e0, double e1, double x) {
        double t = Clamp01((x - e0) / (e1 - e0));
        return t * t * (3.0 - 2.0 * t);
    }

    // Continuous-curvature squircle-blended rounded box SDF (Apple iOS 26/27 corner geometry)
    private static double SdSquircleBox(double px, double py, double cx, double cy, double hw, double hh, double r) {
        double ax = Math.Abs(px - cx);
        double ay = Math.Abs(py - cy);
        double ix = hw - r;
        double iy = hh - r;
        double qx = ax - ix;
        double qy = ay - iy;
        if (qx > 0.0 && qy > 0.0) {
            double circ = Math.Sqrt(qx * qx + qy * qy) - r;
            double sx = Math.Pow(qx / r, 3.6);
            double sy = Math.Pow(qy / r, 3.6);
            double sq = Math.Pow(sx + sy, 1.0 / 3.6) * r - r;
            return circ * 0.55 + sq * 0.45;
        }
        double edge = qx > qy ? qx : qy;
        return edge - r;
    }

    private static void SquircleNormal(double px, double py, double cx, double cy, double hw, double hh, double r, out double nx, out double ny) {
        const double eps = 0.70;
        double dx = SdSquircleBox(px + eps, py, cx, cy, hw, hh, r) - SdSquircleBox(px - eps, py, cx, cy, hw, hh, r);
        double dy = SdSquircleBox(px, py + eps, cx, cy, hw, hh, r) - SdSquircleBox(px, py - eps, cx, cy, hw, hh, r);
        double len = Math.Sqrt(dx * dx + dy * dy);
        if (len < 1e-6) { nx = 0.0; ny = -1.0; return; }
        nx = dx / len;
        ny = dy / len;
    }

    private static ParallelOptions ParallelOpts() {
        var opts = new ParallelOptions();
        opts.MaxDegreeOfParallelism = Math.Max(1, Environment.ProcessorCount);
        return opts;
    }

    private static void BoxBlurH(float[] src, float[] dst, int w, int h, int radius) {
        double inv = 1.0 / (radius + radius + 1);
        Parallel.For(0, h, ParallelOpts(), y => {
            int row = y * w * 3;
            double sr = 0, sg = 0, sb = 0;
            for (int i = -radius; i <= radius; i++) {
                int cx = i < 0 ? 0 : (i >= w ? w - 1 : i);
                int idx = row + cx * 3;
                sr += src[idx]; sg += src[idx + 1]; sb += src[idx + 2];
            }
            for (int x = 0; x < w; x++) {
                int o = row + x * 3;
                dst[o] = (float)(sr * inv);
                dst[o + 1] = (float)(sg * inv);
                dst[o + 2] = (float)(sb * inv);
                int xAdd = x + radius + 1; if (xAdd >= w) xAdd = w - 1;
                int xSub = x - radius; if (xSub < 0) xSub = 0;
                int iAdd = row + xAdd * 3;
                int iSub = row + xSub * 3;
                sr += src[iAdd] - src[iSub];
                sg += src[iAdd + 1] - src[iSub + 1];
                sb += src[iAdd + 2] - src[iSub + 2];
            }
        });
    }

    private static void BoxBlurV(float[] src, float[] dst, int w, int h, int radius) {
        double inv = 1.0 / (radius + radius + 1);
        int stride = w * 3;
        Parallel.For(0, w, ParallelOpts(), x => {
            int col = x * 3;
            double sr = 0, sg = 0, sb = 0;
            for (int i = -radius; i <= radius; i++) {
                int cy = i < 0 ? 0 : (i >= h ? h - 1 : i);
                int idx = cy * stride + col;
                sr += src[idx]; sg += src[idx + 1]; sb += src[idx + 2];
            }
            for (int y = 0; y < h; y++) {
                int o = y * stride + col;
                dst[o] = (float)(sr * inv);
                dst[o + 1] = (float)(sg * inv);
                dst[o + 2] = (float)(sb * inv);
                int yAdd = y + radius + 1; if (yAdd >= h) yAdd = h - 1;
                int ySub = y - radius; if (ySub < 0) ySub = 0;
                int iAdd = yAdd * stride + col;
                int iSub = ySub * stride + col;
                sr += src[iAdd] - src[iSub];
                sg += src[iAdd + 1] - src[iSub + 1];
                sb += src[iAdd + 2] - src[iSub + 2];
            }
        });
    }

    private static void SampleRgb(float[] buf, int w, int h, double x, double y, out double r, out double g, out double b) {
        if (x < 0) x = 0; if (x > w - 1.001) x = w - 1.001;
        if (y < 0) y = 0; if (y > h - 1.001) y = h - 1.001;
        int x0 = (int)x; int y0 = (int)y;
        int x1 = x0 + 1; int y1 = y0 + 1;
        double fx = x - x0; double fy = y - y0;
        int i00 = (y0 * w + x0) * 3;
        int i10 = (y0 * w + x1) * 3;
        int i01 = (y1 * w + x0) * 3;
        int i11 = (y1 * w + x1) * 3;
        double w00 = (1 - fx) * (1 - fy), w10 = fx * (1 - fy), w01 = (1 - fx) * fy, w11 = fx * fy;
        r = buf[i00] * w00 + buf[i10] * w10 + buf[i01] * w01 + buf[i11] * w11;
        g = buf[i00 + 1] * w00 + buf[i10 + 1] * w10 + buf[i01 + 1] * w01 + buf[i11 + 1] * w11;
        b = buf[i00 + 2] * w00 + buf[i10 + 2] * w10 + buf[i01 + 2] * w01 + buf[i11 + 2] * w11;
    }

    public static float[] BuildWallpaper(int w, int h, string kitRoot) {
        string[] candidates = new string[] {
            Path.Combine(kitRoot, "oled-planet.jpg"),
            Path.Combine(kitRoot, "..\\assets\\oled-planet.jpg")
        };
        foreach (string p in candidates) {
            if (!File.Exists(p)) continue;
            try {
                using (var src = new Bitmap(p))
                using (var dst = new Bitmap(w, h, System.Drawing.Imaging.PixelFormat.Format24bppRgb)) {
                    using (var g = Graphics.FromImage(dst)) {
                        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                        g.SmoothingMode = SmoothingMode.HighQuality;
                        double scale = Math.Max((double)w / src.Width, (double)h / src.Height);
                        float dw = (float)(src.Width * scale);
                        float dh = (float)(src.Height * scale);
                        float dx = (w - dw) * 0.5f;
                        float dy = (h - dh) * 0.5f;
                        g.Clear(System.Drawing.Color.Black);
                        g.DrawImage(src, dx, dy, dw, dh);
                    }
                    var rect = new Rectangle(0, 0, w, h);
                    BitmapData bd = dst.LockBits(rect, ImageLockMode.ReadOnly, System.Drawing.Imaging.PixelFormat.Format24bppRgb);
                    try {
                        int stride = bd.Stride;
                        byte[] raw = new byte[stride * h];
                        Marshal.Copy(bd.Scan0, raw, 0, raw.Length);
                        float[] bg = new float[w * h * 3];
                        Parallel.For(0, h, ParallelOpts(), y => {
                            int rOff = y * stride;
                            int dOff = y * w * 3;
                            for (int x = 0; x < w; x++) {
                                byte b = raw[rOff + x * 3];
                                byte gr = raw[rOff + x * 3 + 1];
                                byte r = raw[rOff + x * 3 + 2];
                                // Pure OLED black crush for near-black pixels, soft-knee cloud compression + readability vignette
                                if (r <= 4 && gr <= 4 && b <= 5) {
                                    bg[dOff + x * 3] = 0f;
                                    bg[dOff + x * 3 + 1] = 0f;
                                    bg[dOff + x * 3 + 2] = 0f;
                                    continue;
                                }
                                double rf = r, gf = gr, bf = b;
                                if (rf > 0.0 || gf > 0.0 || bf > 0.0) {
                                    double lum = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf;
                                    double exp = 0.90;
                                    if (lum > 180.0) {
                                        exp /= (1.0 + ((lum - 180.0) / 95.0) * 0.42);
                                    }
                                    rf *= exp; gf *= exp; bf *= exp;

                                    double l2 = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf;
                                    rf = l2 + (rf - l2) * 1.14;
                                    gf = l2 + (gf - l2) * 1.14;
                                    bf = l2 + (bf - l2) * 1.14;

                                    double vNorm = (double)y / Math.Max(1, h - 1);
                                    double topDim = (1.0 - SmoothStep(0.0, 0.16, vNorm)) * 0.18;
                                    double botDim = SmoothStep(0.82, 1.0, vNorm) * 0.44;
                                    double keep = 1.0 - (0.04 + topDim + botDim);
                                    rf *= keep; gf *= keep; bf *= keep;
                                }
                                bg[dOff + x * 3]     = (float)(rf < 0.0 ? 0.0 : (rf > 255.0 ? 255.0 : rf));
                                bg[dOff + x * 3 + 1] = (float)(gf < 0.0 ? 0.0 : (gf > 255.0 ? 255.0 : gf));
                                bg[dOff + x * 3 + 2] = (float)(bf < 0.0 ? 0.0 : (bf > 255.0 ? 255.0 : bf));
                            }
                        });
                        return bg;
                    } finally {
                        dst.UnlockBits(bd);
                    }
                }
            } catch {}
        }

        // Fallback procedural OLED #000000 + classic blue Earth horizon limb
        float[] fb = new float[w * h * 3];
        for (int y = 0; y < h; y++) {
            double v = (double)y / h;
            for (int x = 0; x < w; x++) {
                double u = (double)x / w;
                double dx = u - 0.92;
                double dy = v - 0.98;
                double rad = Math.Sqrt(dx * dx + dy * dy);
                double r = 0.0, g = 0.0, b = 0.0;
                if (rad < 0.78) {
                    double t = (0.78 - rad) / 0.78;
                    r = 8.0 + 48.0 * t;
                    g = 52.0 + 130.0 * t;
                    b = 148.0 + 107.0 * t;
                }
                double atmo = Math.Exp(-Math.Abs(rad - 0.78) * 32.0);
                r += 24.0 * atmo; g += 195.0 * atmo; b += 255.0 * atmo;
                int idx = (y * w + x) * 3;
                fb[idx] = (float)(r > 255.0 ? 255.0 : r);
                fb[idx + 1] = (float)(g > 255.0 ? 255.0 : g);
                fb[idx + 2] = (float)(b > 255.0 ? 255.0 : b);
            }
        }
        return fb;
    }

    public static float[] MicroBlurWallpaper(float[] bg, int w, int h, int radius) {
        float[] a = (float[])bg.Clone();
        float[] b = new float[bg.Length];
        for (int pass = 0; pass < 3; pass++) {
            BoxBlurH(a, b, w, h, radius);
            BoxBlurV(b, a, w, h, radius);
        }
        return a;
    }

    // Crystal-clear iOS 27 Liquid Glass shader: convex optical bevel, adaptive scrim, TIR rim, diagonal catchlights & bottom caustic
    private static void RenderGlassPixel(float[] rawBg, float[] microBg, int pw, int ph, double x, double y,
        double d, double nx, double ny, double vy, double scale,
        double bevel, double refract, double chroma,
        double tintR, double tintG, double tintB,
        double botTintR, double botTintG, double botTintB, double tintAlpha,
        double specBoost, double minCrisp, double satBoost, double causticStrength,
        out double rOut, out double gOut, out double bOut) {

        double edge = Clamp01(1.0 + d / bevel);
        double slope = Math.Pow(edge, 1.85);
        double disp = refract * slope;
        double chEdge = edge > 0.50 ? Math.Pow((edge - 0.50) / 0.50, 1.7) : 0.0;
        double ch = chroma * chEdge;

        double sx = x - nx * disp;
        double sy = y - ny * disp;
        double dummy1, dummy2;

        // Crisp background in refracted lens meniscus; silky blur in body under text
        double rRaw, gRaw, bRaw;
        SampleRgb(rawBg, pw, ph, sx - nx * ch, sy - ny * ch, out rRaw, out dummy1, out dummy2);
        SampleRgb(rawBg, pw, ph, sx, sy, out dummy1, out gRaw, out dummy2);
        SampleRgb(rawBg, pw, ph, sx + nx * ch, sy + ny * ch, out dummy1, out dummy2, out bRaw);

        double rMicro, gMicro, bMicro;
        SampleRgb(microBg, pw, ph, sx - nx * ch * 0.5, sy - ny * ch * 0.5, out rMicro, out dummy1, out dummy2);
        SampleRgb(microBg, pw, ph, sx, sy, out dummy1, out gMicro, out dummy2);
        SampleRgb(microBg, pw, ph, sx + nx * ch * 0.5, sy + ny * ch * 0.5, out dummy1, out dummy2, out bMicro);

        double crispWeight = minCrisp + (1.0 - minCrisp) * slope;
        double rr = rMicro * (1.0 - crispWeight) + rRaw * crispWeight;
        double gg = gMicro * (1.0 - crispWeight) + gRaw * crispWeight;
        double bb = bMicro * (1.0 - crispWeight) + bRaw * crispWeight;

        // Apple Vibrancy optical saturation boost
        double lum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
        rr = lum + (rr - lum) * satBoost;
        gg = lum + (gg - lum) * satBoost;
        bb = lum + (bb - lum) * satBoost;
        if (rr < 0.0) rr = 0.0; if (gg < 0.0) gg = 0.0; if (bb < 0.0) bb = 0.0;

        double effR = tintR * (1.0 - vy) + botTintR * vy;
        double effG = tintG * (1.0 - vy) + botTintG * vy;
        double effB = tintB * (1.0 - vy) + botTintB * vy;
        double localTint = tintAlpha * (1.0 - 0.78 * Math.Pow(edge, 1.35));

        double gr, gg2, gb;
        if (tintR < 60.0 && tintB < 80.0 && tintAlpha > 0.01) {
            double bodyLum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
            double centerMask = 1.0 - slope;
            double darkSpace = 1.0 - SmoothStep(15.0, 75.0, bodyLum);
            double glassBodyLift = darkSpace * (8.0 + (1.0 - vy) * 5.0) * (0.45 + 0.55 * (1.0 - edge * 0.5));
            double maxCenterLum = (satBoost > 1.42) ? 112.0 : 98.0;
            if (bodyLum > 115.0) {
                double tOver = (bodyLum - 115.0) / 140.0;
                double targetLum = 115.0 - (115.0 - maxCenterLum) * Math.Min(1.0, tOver * 1.15);
                double compLum = bodyLum * (1.0 - centerMask * 0.88) + Math.Min(bodyLum, targetLum) * (centerMask * 0.88);
                double sc = compLum / Math.Max(1.0, bodyLum);
                rr *= sc; gg *= sc; bb *= sc;
            }
            double minDarkTint = (tintAlpha >= 0.55) ? 0.55 : 0.28;
            double adaptedTint = localTint * (minDarkTint + (1.0 - minDarkTint) * SmoothStep(35.0, 150.0, bodyLum));
            gr  = rr * (1.0 - adaptedTint) + effR * adaptedTint + glassBodyLift * 0.72;
            gg2 = gg * (1.0 - adaptedTint) + effG * adaptedTint + glassBodyLift * 0.88;
            gb  = bb * (1.0 - adaptedTint) + effB * adaptedTint + glassBodyLift * 1.12;
        } else {
            gr  = rr * (1.0 - localTint) + effR * localTint;
            gg2 = gg * (1.0 - localTint) + effG * localTint;
            gb  = bb * (1.0 - localTint) + effB * localTint;
        }

        // 3D TIR dark internal refraction rim + top meniscus reflection
        double dirSpec = Clamp01((-nx - ny) * 0.70710678);
        double bounceSpec = Clamp01((nx + ny) * 0.70710678);
        double tirBand = SmoothStep(-6.0 * scale, -3.8 * scale, d) * (1.0 - SmoothStep(-2.6 * scale, -1.6 * scale, d));
        double tirShade = tirBand * (0.10 + 0.12 * (1.0 - dirSpec));
        gr *= (1.0 - tirShade); gg2 *= (1.0 - tirShade); gb *= (1.0 - tirShade);

        double dome = Math.Exp(-vy * 5.0) * (0.045 + 0.04 * specBoost);
        if (dome > 0.0) {
            gr  += (255.0 - gr) * dome;
            gg2 += (255.0 - gg2) * dome;
            gb  += (255.0 - gb) * dome;
        }

        // Bottom inner caustic arc
        if (causticStrength > 0.01 && vy > 0.62) {
            double botArc = SmoothStep(0.62, 0.96, vy) * (0.35 + 0.65 * SmoothStep(0.15, 0.85, edge));
            double glow = botArc * causticStrength;
            if (tintB > 180.0 || botTintB > 180.0) {
                gr += glow * 14.0; gg2 += glow * 52.0; gb += glow * 72.0;
            } else {
                gr += glow * 26.0; gg2 += glow * 34.0; gb += glow * 44.0;
            }
        }

        // Soft 4.5px inner specular bloom near bright corners
        double innerBloom = SmoothStep(-4.8 * scale, -0.4 * scale, d) * (0.18 * Math.Pow(dirSpec, 2.0) + 0.05 * Math.Pow(bounceSpec, 2.2));
        gr  = gr * (1.0 - innerBloom) + 255.0 * innerBloom;
        gg2 = gg2 * (1.0 - innerBloom) + 255.0 * innerBloom;
        gb  = gb * (1.0 - innerBloom) + 255.0 * innerBloom;

        // Sharp 1.1px Apple diagonal catchlights (135° primary + 315° secondary)
        double rimLine = SmoothStep(-1.35 * scale, -0.10 * scale, d);
        double rimWeight = rimLine * (0.08 + (0.82 + 0.10 * specBoost) * Math.Pow(dirSpec, 2.4) + 0.50 * Math.Pow(bounceSpec, 2.8));
        if (rimWeight > 0.92) rimWeight = 0.92;
        gr  = gr * (1.0 - rimWeight) + 255.0 * rimWeight;
        gg2 = gg2 * (1.0 - rimWeight) + 255.0 * rimWeight;
        gb  = gb * (1.0 - rimWeight) + 255.0 * rimWeight;

        // Subtle refractive dispersion glint strictly on the outer bevel
        if (chroma > 0.01) {
            double prismLine = SmoothStep(-2.1 * scale, -0.5 * scale, d) * (1.0 - SmoothStep(-0.4 * scale, 0.25 * scale, d));
            gr += prismLine * (Math.Max(0.0, -nx) * 11.0 + Math.Max(0.0, -ny) * 6.0);
            gb += prismLine * (Math.Max(0.0, nx) * 13.0 + Math.Max(0.0, ny) * 7.0);
        }

        rOut = gr; gOut = gg2; bOut = gb;
    }

    public static BitmapSource RenderScene(int width, int height, double scale,
        float[] rawBg, float[] microBg,
        double winX, double winY, double winW, double winH, double winR,
        double cardX, double cardY, double cardW, double cardH, double cardR,
        double pathX, double pathY, double pathW, double pathH, double pathR,
        double statusX, double statusY, double statusW, double statusH, double statusR,
        double vpnX, double vpnY, double vpnW, double vpnH, double vpnR) {

        int pw = (int)Math.Round(width * scale);
        int ph = (int)Math.Round(height * scale);
        byte[] outBytes = new byte[pw * ph * 4];

        double wCx = (winX + winW * 0.5) * scale, wCy = (winY + winH * 0.5) * scale;
        double wHw = winW * 0.5 * scale, wHh = winH * 0.5 * scale, wRad = winR * scale;

        double cCx = (cardX + cardW * 0.5) * scale, cCy = (cardY + cardH * 0.5) * scale;
        double cHw = cardW * 0.5 * scale, cHh = cardH * 0.5 * scale, cRad = cardR * scale;

        double pCx = (pathX + pathW * 0.5) * scale, pCy = (pathY + pathH * 0.5) * scale;
        double pHw = pathW * 0.5 * scale, pHh = pathH * 0.5 * scale, pRad = pathR * scale;

        double sCx = (statusX + statusW * 0.5) * scale, sCy = (statusY + statusH * 0.5) * scale;
        double sHw = statusW * 0.5 * scale, sHh = statusH * 0.5 * scale, sRad = statusR * scale;

        double vCx = (vpnX + vpnW * 0.5) * scale, vCy = (vpnY + vpnH * 0.5) * scale;
        double vHw = vpnW * 0.5 * scale, vHh = vpnH * 0.5 * scale, vRad = vpnR * scale;

        Parallel.For(0, ph, ParallelOpts(), y => {
            for (int x = 0; x < pw; x++) {
                double dw = SdSquircleBox(x, y, wCx, wCy, wHw, wHh, wRad);
                int pIdx = (y * pw + x) * 4;
                if (dw > 16.0 * scale) {
                    outBytes[pIdx] = 0; outBytes[pIdx + 1] = 0; outBytes[pIdx + 2] = 0; outBytes[pIdx + 3] = 0;
                    continue;
                }
                if (dw > 0.5) {
                    double sh = Math.Exp(-dw / (6.0 * scale)) * 0.62;
                    outBytes[pIdx] = 0; outBytes[pIdx + 1] = 0; outBytes[pIdx + 2] = 0;
                    outBytes[pIdx + 3] = (byte)Math.Round(Clamp01(sh) * 255.0);
                    continue;
                }

                double winMask = Clamp01(0.5 - dw);
                int bIdx = (y * pw + x) * 3;
                double r = rawBg[bIdx];
                double g = rawBg[bIdx + 1];
                double b = rawBg[bIdx + 2];

                // Delicate outer glass bevel on the monolithic window plate
                if (dw > -8.0 * scale) {
                    double nx, ny;
                    SquircleNormal(x, y, wCx, wCy, wHw, wHh, wRad, out nx, out ny);
                    double winEdge = Clamp01(1.0 + dw / (7.0 * scale));
                    double winSlope = Math.Pow(winEdge, 2.1);
                    if (winSlope > 0.001) {
                        double wsx = x - nx * (4.5 * scale * winSlope);
                        double wsy = y - ny * (4.5 * scale * winSlope);
                        double wch = 0.75 * scale * winSlope;
                        double rW, gW, bW, dmy;
                        SampleRgb(rawBg, pw, ph, wsx - nx * wch, wsy - ny * wch, out rW, out dmy, out dmy);
                        SampleRgb(rawBg, pw, ph, wsx, wsy, out dmy, out gW, out dmy);
                        SampleRgb(rawBg, pw, ph, wsx + nx * wch, wsy + ny * wch, out dmy, out dmy, out bW);
                        r = r * (1.0 - winSlope) + rW * winSlope;
                        g = g * (1.0 - winSlope) + gW * winSlope;
                        b = b * (1.0 - winSlope) + bW * winSlope;
                    }
                    double winDir = Clamp01((-nx - ny) * 0.70710678);
                    double winBounce = Clamp01((nx + ny) * 0.70710678);
                    double winBloom = SmoothStep(-4.2 * scale, -0.3 * scale, dw) * (0.12 * Math.Pow(winDir, 2.2) + 0.04 * Math.Pow(winBounce, 2.5));
                    double winRim = SmoothStep(-1.3 * scale, -0.05 * scale, dw);
                    double rimAlpha = Clamp01(winBloom + winRim * (0.07 + 0.62 * Math.Pow(winDir, 2.2) + 0.34 * Math.Pow(winBounce, 2.6)));
                    r = r * (1.0 - rimAlpha) + 255.0 * rimAlpha;
                    g = g * (1.0 - rimAlpha) + 255.0 * rimAlpha;
                    b = b * (1.0 - rimAlpha) + 255.0 * rimAlpha;
                }

                // Optional inner card frame (disabled when cardW == 0 to avoid nested frame)
                if (cardW > 0.0 && cardH > 0.0) {
                    double dc = SdSquircleBox(x, y, cCx, cCy, cHw, cHh, cRad);
                    if (dc > 0.0 && dc < 11.0 * scale) {
                        double cardShadow = Math.Exp(-dc / (4.2 * scale)) * 0.35;
                        r *= (1.0 - cardShadow); g *= (1.0 - cardShadow); b *= (1.0 - cardShadow);
                    }
                    if (dc < 0.6) {
                        double cardMask = Clamp01(0.5 - dc);
                        double nx, ny;
                        SquircleNormal(x, y, cCx, cCy, cHw, cHh, cRad, out nx, out ny);
                        double vy = Clamp01((y - (cCy - cHh)) / (2.0 * cHh));
                        double gr, gg2, gb;
                        RenderGlassPixel(rawBg, microBg, pw, ph, x, y, dc, nx, ny, vy, scale,
                            12.0 * scale, 14.0 * scale, 1.4 * scale, 14.0, 20.0, 34.0, 14.0, 20.0, 34.0, 0.16, 0.02, 0.22, 1.38, 0.15,
                            out gr, out gg2, out gb);
                        r = r * (1.0 - cardMask) + gr * cardMask;
                        g = g * (1.0 - cardMask) + gg2 * cardMask;
                        b = b * (1.0 - cardMask) + gb * cardMask;
                    }
                }

                // Tinted Liquid Glass Content Cards (path bar, status card, VPN card)
                double dp = SdSquircleBox(x, y, pCx, pCy, pHw, pHh, pRad);
                double ds = SdSquircleBox(x, y, sCx, sCy, sHw, sHh, sRad);
                double dIn = dp;
                double iCx = pCx, iCy = pCy, iHw = pHw, iHh = pHh, iRad = pRad;
                if (ds < dIn) { dIn = ds; iCx = sCx; iCy = sCy; iHw = sHw; iHh = sHh; iRad = sRad; }
                if (vpnW > 0.0 && vpnH > 0.0) {
                    double dv = SdSquircleBox(x, y, vCx, vCy, vHw, vHh, vRad);
                    if (dv < dIn) { dIn = dv; iCx = vCx; iCy = vCy; iHw = vHw; iHh = vHh; iRad = vRad; }
                }
                if (dIn > 0.0 && dIn < 7.0 * scale) {
                    double inSh = Math.Exp(-dIn / (3.0 * scale)) * 0.22;
                    r *= (1.0 - inSh); g *= (1.0 - inSh); b *= (1.0 - inSh);
                }
                if (dIn < 0.6) {
                    double m = Clamp01(0.5 - dIn);
                    double nx, ny;
                    SquircleNormal(x, y, iCx, iCy, iHw, iHh, iRad, out nx, out ny);
                    double vyIn = Clamp01((y - (iCy - iHh)) / (2.0 * iHh));
                    double ir, ig, ib;
                    RenderGlassPixel(rawBg, microBg, pw, ph, x, y, dIn, nx, ny, vyIn, scale,
                        11.5 * scale, 9.5 * scale, 0.85 * scale, 12.0, 18.0, 32.0, 12.0, 18.0, 32.0, 0.34, 0.04, 0.14, 1.38, 0.18,
                        out ir, out ig, out ib);
                    r = r * (1.0 - m) + ir * m;
                    g = g * (1.0 - m) + ig * m;
                    b = b * (1.0 - m) + ib * m;
                }

                if (dw > -0.5) {
                    double shA = Math.Exp(-Math.Max(0.0, dw) / (6.0 * scale)) * 0.62;
                    double totA = winMask + (1.0 - winMask) * shA;
                    if (totA <= 0.001) {
                        outBytes[pIdx] = 0; outBytes[pIdx + 1] = 0; outBytes[pIdx + 2] = 0; outBytes[pIdx + 3] = 0;
                        continue;
                    }
                    double invA = winMask / totA;
                    int bi = (int)Math.Round(b * invA); if (bi < 0) bi = 0; if (bi > 255) bi = 255;
                    int gi = (int)Math.Round(g * invA); if (gi < 0) gi = 0; if (gi > 255) gi = 255;
                    int ri = (int)Math.Round(r * invA); if (ri < 0) ri = 0; if (ri > 255) ri = 255;
                    outBytes[pIdx] = (byte)bi;
                    outBytes[pIdx + 1] = (byte)gi;
                    outBytes[pIdx + 2] = (byte)ri;
                    outBytes[pIdx + 3] = (byte)Math.Round(Clamp01(totA) * 255.0);
                    continue;
                }

                int bi2 = (int)Math.Round(b); if (bi2 < 0) bi2 = 0; if (bi2 > 255) bi2 = 255;
                int gi2 = (int)Math.Round(g); if (gi2 < 0) gi2 = 0; if (gi2 > 255) gi2 = 255;
                int ri2 = (int)Math.Round(r); if (ri2 < 0) ri2 = 0; if (ri2 > 255) ri2 = 255;
                outBytes[pIdx] = (byte)bi2;
                outBytes[pIdx + 1] = (byte)gi2;
                outBytes[pIdx + 2] = (byte)ri2;
                outBytes[pIdx + 3] = 255;
            }
        });

        var bmp = BitmapSource.Create(pw, ph, 96.0 * scale, 96.0 * scale, PixelFormats.Bgra32, null, outBytes, pw * 4);
        bmp.Freeze();
        return bmp;
    }

    public static BitmapSource RenderGlassCardAt(float[] rawBg, float[] microBg, int sceneW, int sceneH,
        double sceneX, double sceneY, int width, int height, double cornerRadius, double scale) {
        int pw = (int)Math.Round(width * scale);
        int ph = (int)Math.Round(height * scale);
        int sw = (int)Math.Round(sceneW * scale);
        int sh = (int)Math.Round(sceneH * scale);
        double offX = sceneX * scale;
        double offY = sceneY * scale;

        byte[] buf = new byte[pw * ph * 4];
        double cx = pw * 0.5, cy = ph * 0.5;
        double pad = 8.0 * scale;
        double hw = cx - pad, hh = cy - pad, rad = cornerRadius * scale;

        Parallel.For(0, ph, ParallelOpts(), y => {
            for (int x = 0; x < pw; x++) {
                double d = SdSquircleBox(x, y, cx, cy, hw, hh, rad);
                int idx = (y * pw + x) * 4;
                if (d > 8.0 * scale) {
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0; buf[idx + 3] = 0;
                    continue;
                }
                if (d > 0.5) {
                    double shVal = Math.Exp(-d / (3.4 * scale)) * 0.58;
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0;
                    buf[idx + 3] = (byte)Math.Round(shVal * 255.0);
                    continue;
                }
                double mask = Clamp01(0.5 - d);
                double nx, ny;
                SquircleNormal(x, y, cx, cy, hw, hh, rad, out nx, out ny);
                double vy = Clamp01(y / (double)ph);

                double gr, gg2, gb;
                RenderGlassPixel(rawBg, microBg, sw, sh, offX + x, offY + y, d, nx, ny, vy, scale,
                    11.5 * scale, 8.5 * scale, 0.75 * scale,
                    9.0, 14.0, 26.0, 9.0, 14.0, 26.0, 0.64, 0.06, 0.08, 1.32, 0.15, out gr, out gg2, out gb);

                if (d > -0.5) {
                    double shA = Math.Exp(-Math.Max(0.0, d) / (3.4 * scale)) * 0.58;
                    double totA = mask + (1.0 - mask) * shA;
                    if (totA <= 0.001) {
                        buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0; buf[idx + 3] = 0;
                        continue;
                    }
                    double invA = mask / totA;
                    int ri = (int)Math.Round(gr * invA); if (ri < 0) ri = 0; if (ri > 255) ri = 255;
                    int gi = (int)Math.Round(gg2 * invA); if (gi < 0) gi = 0; if (gi > 255) gi = 255;
                    int bi = (int)Math.Round(gb * invA); if (bi < 0) bi = 0; if (bi > 255) bi = 255;
                    buf[idx] = (byte)bi;
                    buf[idx + 1] = (byte)gi;
                    buf[idx + 2] = (byte)ri;
                    buf[idx + 3] = (byte)Math.Round(Clamp01(totA) * 255.0);
                    continue;
                }

                int ri2 = (int)Math.Round(gr); if (ri2 < 0) ri2 = 0; if (ri2 > 255) ri2 = 255;
                int gi2 = (int)Math.Round(gg2); if (gi2 < 0) gi2 = 0; if (gi2 > 255) gi2 = 255;
                int bi2 = (int)Math.Round(gb); if (bi2 < 0) bi2 = 0; if (bi2 > 255) bi2 = 255;
                buf[idx] = (byte)bi2;
                buf[idx + 1] = (byte)gi2;
                buf[idx + 2] = (byte)ri2;
                buf[idx + 3] = 255;
            }
        });
        var bmp = BitmapSource.Create(pw, ph, 96.0 * scale, 96.0 * scale, PixelFormats.Bgra32, null, buf, pw * 4);
        bmp.Freeze();
        return bmp;
    }

    public static BitmapSource RenderGlassPillAt(float[] rawBg, float[] microBg, int sceneW, int sceneH,
        double sceneX, double sceneY, int width, int height, double scale, int variant) {
        // variant: 0..2=pri, 3..5=sec, 6..8=mini, 9..11=modalPri, 12..14=modalSec
        int pw = (int)Math.Round(width * scale);
        int ph = (int)Math.Round(height * scale);
        int sw = (int)Math.Round(sceneW * scale);
        int sh = (int)Math.Round(sceneH * scale);
        double offX = sceneX * scale;
        double offY = sceneY * scale;

        byte[] buf = new byte[pw * ph * 4];
        double cx = pw * 0.5, cy = ph * 0.5;
        double pad = 2.6 * scale;
        double hw = cx - pad, hh = cy - pad, rad = hh;
        int group = variant / 3;
        int state = variant % 3; // 0=normal, 1=hover, 2=pressed
        bool isPri = (group == 0 || group == 3);
        double bevel, tR, tG, tB, bR, bG, bB, tA, boost, minCrisp, refractPx, chromaPx, causticSt;
        if (group == 0) { // Primary CTA ("Установить") — Translucent Sapphire Liquid Glass + cyan caustic arc
            bevel = Math.Min(13.5 * scale, hh * 0.58);
            tR = 48.0; tG = 168.0; tB = 255.0;
            bR = 6.0;  bG = 102.0; bB = 240.0;
            tA = (state == 1 ? 0.52 : (state == 2 ? 0.38 : 0.44));
            boost = (state == 1 ? 0.38 : (state == 2 ? -0.14 : 0.12));
            minCrisp = 0.22; refractPx = 14.5 * scale; chromaPx = 1.6 * scale; causticSt = 0.90;
        } else if (group == 1) { // Secondary ("Восстановить") — Clear/Tinted Liquid Glass
            bevel = Math.Min(12.5 * scale, hh * 0.56);
            tR = 14.0; tG = 22.0; tB = 38.0;
            bR = tR; bG = tG; bB = tB;
            tA = (state == 1 ? 0.22 : (state == 2 ? 0.34 : 0.28));
            boost = (state == 1 ? 0.40 : (state == 2 ? -0.12 : 0.10));
            minCrisp = 0.28; refractPx = 13.5 * scale; chromaPx = 1.7 * scale; causticSt = 0.55;
        } else if (group == 2) { // Mini / Toolbar / VPN / Close pills — Crystal Drops
            bevel = Math.Min(10.5 * scale, hh * 0.56);
            tR = 16.0; tG = 24.0; tB = 42.0;
            bR = tR; bG = tG; bB = tB;
            tA = (state == 1 ? 0.20 : (state == 2 ? 0.34 : 0.24));
            boost = (state == 1 ? 0.42 : (state == 2 ? -0.12 : 0.10));
            minCrisp = 0.28; refractPx = 10.5 * scale; chromaPx = 1.6 * scale; causticSt = 0.48;
        } else if (group == 3) { // Modal Primary
            bevel = Math.Min(13.0 * scale, hh * 0.56);
            tR = 44.0; tG = 160.0; tB = 255.0;
            bR = 6.0;  bG = 98.0;  bB = 235.0;
            tA = (state == 1 ? 0.56 : (state == 2 ? 0.40 : 0.48));
            boost = (state == 1 ? 0.36 : (state == 2 ? -0.12 : 0.10));
            minCrisp = 0.20; refractPx = 13.5 * scale; chromaPx = 1.5 * scale; causticSt = 0.85;
        } else { // Modal Secondary
            bevel = Math.Min(12.0 * scale, hh * 0.54);
            tR = 18.0; tG = 26.0; tB = 44.0;
            bR = tR; bG = tG; bB = tB;
            tA = (state == 1 ? 0.24 : (state == 2 ? 0.38 : 0.30));
            boost = (state == 1 ? 0.36 : (state == 2 ? -0.10 : 0.06));
            minCrisp = 0.24; refractPx = 11.5 * scale; chromaPx = 1.5 * scale; causticSt = 0.45;
        }

        Parallel.For(0, ph, ParallelOpts(), y => {
            for (int x = 0; x < pw; x++) {
                double d = SdSquircleBox(x, y, cx, cy, hw, hh, rad);
                int idx = (y * pw + x) * 4;
                if (d > 2.5 * scale) {
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0; buf[idx + 3] = 0;
                    continue;
                }
                if (d > 0.5) {
                    double shVal = Math.Exp(-d / (1.8 * scale)) * (isPri ? 0.30 : 0.22);
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0;
                    buf[idx + 3] = (byte)Math.Round(shVal * 255.0);
                    continue;
                }
                double mask = Clamp01(0.5 - d);
                double nx, ny;
                SquircleNormal(x, y, cx, cy, hw, hh, rad, out nx, out ny);
                double vy = Clamp01(y / (double)ph);

                double gr, gg2, gb;
                RenderGlassPixel(rawBg, microBg, sw, sh, offX + x, offY + y, d, nx, ny, vy, scale,
                    bevel, refractPx, chromaPx,
                    tR, tG, tB, bR, bG, bB, tA, boost, minCrisp, 1.48, causticSt, out gr, out gg2, out gb);

                if (d > -0.5) {
                    double shA = Math.Exp(-Math.Max(0.0, d) / (1.8 * scale)) * (isPri ? 0.30 : 0.22);
                    double totA = mask + (1.0 - mask) * shA;
                    if (totA <= 0.001) {
                        buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0; buf[idx + 3] = 0;
                        continue;
                    }
                    double invA = mask / totA;
                    int ri = (int)Math.Round(gr * invA); if (ri < 0) ri = 0; if (ri > 255) ri = 255;
                    int gi = (int)Math.Round(gg2 * invA); if (gi < 0) gi = 0; if (gi > 255) gi = 255;
                    int bi = (int)Math.Round(gb * invA); if (bi < 0) bi = 0; if (bi > 255) bi = 255;
                    buf[idx] = (byte)bi;
                    buf[idx + 1] = (byte)gi;
                    buf[idx + 2] = (byte)ri;
                    buf[idx + 3] = (byte)Math.Round(Clamp01(totA) * 255.0);
                    continue;
                }

                int ri2 = (int)Math.Round(gr); if (ri2 < 0) ri2 = 0; if (ri2 > 255) ri2 = 255;
                int gi2 = (int)Math.Round(gg2); if (gi2 < 0) gi2 = 0; if (gi2 > 255) gi2 = 255;
                int bi2 = (int)Math.Round(gb); if (bi2 < 0) bi2 = 0; if (bi2 > 255) bi2 = 255;
                buf[idx] = (byte)bi2;
                buf[idx + 1] = (byte)gi2;
                buf[idx + 2] = (byte)ri2;
                buf[idx + 3] = 255;
            }
        });
        var bmp = BitmapSource.Create(pw, ph, 96.0 * scale, 96.0 * scale, PixelFormats.Bgra32, null, buf, pw * 4);
        bmp.Freeze();
        return bmp;
    }

    public static BitmapSource[] RenderPillTriple(float[] rawBg, float[] microBg, int sceneW, int sceneH,
        double sceneX, double sceneY, int width, int height, double scale, int baseVariant) {
        var res = new BitmapSource[3];
        Parallel.For(0, 3, ParallelOpts(), k => {
            res[k] = RenderGlassPillAt(rawBg, microBg, sceneW, sceneH, sceneX, sceneY, width, height, scale, baseVariant + k);
        });
        return res;
    }

    private static object[] LoadOrRenderTexturesCore(string cachePath, int totalCount, int pillGroups, double scale, Func<object[]> renderer) {
        if (!string.IsNullOrEmpty(cachePath) && File.Exists(cachePath)) {
            try {
                using (var fs = File.OpenRead(cachePath))
                using (var br = new BinaryReader(fs)) {
                    int magic = br.ReadInt32();
                    double cachedScale = br.ReadDouble();
                    int count = br.ReadInt32();
                    if (magic == 0x41474C33 && Math.Abs(cachedScale - scale) < 1e-4 && count == totalCount) {
                        var bmps = new BitmapSource[totalCount];
                        double dpi = 96.0 * scale;
                        for (int i = 0; i < totalCount; i++) {
                            int bw = br.ReadInt32();
                            int bh = br.ReadInt32();
                            int blen = br.ReadInt32();
                            if (bw <= 0 || bh <= 0 || blen != bw * bh * 4) throw new InvalidDataException();
                            byte[] buf = br.ReadBytes(blen);
                            if (buf.Length != blen) throw new EndOfStreamException();
                            var b = BitmapSource.Create(bw, bh, dpi, dpi, PixelFormats.Bgra32, null, buf, bw * 4);
                            b.Freeze();
                            bmps[i] = b;
                        }
                        var packed = new object[2 + pillGroups];
                        packed[0] = bmps[0];
                        packed[1] = bmps[1];
                        for (int i = 0; i < pillGroups; i++) {
                            packed[2 + i] = new BitmapSource[] { bmps[2 + i * 3], bmps[3 + i * 3], bmps[4 + i * 3] };
                        }
                        return packed;
                    }
                }
            } catch {}
        }

        object[] rendered = renderer();
        if (!string.IsNullOrEmpty(cachePath)) {
            var snap = new BitmapSource[totalCount];
            snap[0] = (BitmapSource)rendered[0];
            snap[1] = (BitmapSource)rendered[1];
            for (int i = 0; i < pillGroups; i++) {
                var tri = (BitmapSource[])rendered[2 + i];
                snap[2 + i * 3] = tri[0];
                snap[3 + i * 3] = tri[1];
                snap[4 + i * 3] = tri[2];
            }
            Task.Run(() => {
                try {
                    string dir = Path.GetDirectoryName(cachePath);
                    if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                    string tmp = cachePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
                    try {
                        using (var fs = File.Create(tmp))
                        using (var bw = new BinaryWriter(fs)) {
                            bw.Write((int)0x41474C33);
                            bw.Write(scale);
                            bw.Write(totalCount);
                            for (int i = 0; i < totalCount; i++) {
                                var b = snap[i];
                                int pw2 = b.PixelWidth;
                                int ph2 = b.PixelHeight;
                                byte[] pbuf = new byte[pw2 * ph2 * 4];
                                b.CopyPixels(pbuf, pw2 * 4, 0);
                                bw.Write(pw2);
                                bw.Write(ph2);
                                bw.Write(pbuf.Length);
                                bw.Write(pbuf);
                            }
                        }
                        if (File.Exists(cachePath)) File.Delete(cachePath);
                        File.Move(tmp, cachePath);
                    } finally {
                        if (File.Exists(tmp)) { try { File.Delete(tmp); } catch {} }
                    }
                } catch {}
            });
        }
        return rendered;
    }

    public static object[] LoadOrRenderAllGuiTextures(int W, int H, double scale, string kitRoot, string cachePath) {
        return LoadOrRenderTexturesCore(cachePath, 35, 11, scale, () => RenderAllGuiTextures(W, H, scale, kitRoot));
    }

    public static object[] LoadOrRenderConflictsTextures(int W, int H, double scale, string kitRoot, string cachePath) {
        return LoadOrRenderTexturesCore(cachePath, 29, 9, scale, () => RenderConflictsGuiTextures(W, H, scale, kitRoot));
    }

    public static void WarmConflictsCacheAsync(int W, int H, double scale, string kitRoot, string cachePath) {
        if (string.IsNullOrEmpty(cachePath) || File.Exists(cachePath)) return;
        Task.Run(() => {
            try { LoadOrRenderConflictsTextures(W, H, scale, kitRoot, cachePath); } catch {}
        });
    }

    public static void PruneStaleCacheAsync(string cacheDir, string activeTag) {
        if (string.IsNullOrEmpty(cacheDir) || string.IsNullOrEmpty(activeTag) || !Directory.Exists(cacheDir)) return;
        Task.Run(() => {
            try {
                string[] files = Directory.GetFiles(cacheDir);
                for (int i = 0; i < files.Length; i++) {
                    string f = files[i];
                    string name = Path.GetFileName(f);
                    bool isEngine = name.StartsWith("GlassEngine_", StringComparison.OrdinalIgnoreCase) && name.EndsWith(".dll", StringComparison.OrdinalIgnoreCase);
                    bool isTex = name.StartsWith("TexCache_", StringComparison.OrdinalIgnoreCase) && name.EndsWith(".bin", StringComparison.OrdinalIgnoreCase);
                    if ((isEngine || isTex) && name.IndexOf(activeTag, StringComparison.OrdinalIgnoreCase) < 0) {
                        try { File.Delete(f); } catch {}
                    }
                }
            } catch {}
        });
    }

    public static object[] RenderAllGuiTextures(int W, int H, double scale, string kitRoot) {
        int pw = (int)Math.Round(W * scale);
        int ph = (int)Math.Round(H * scale);
        float[] rawBg = BuildWallpaper(pw, ph, kitRoot);
        float[] microBg = null;
        float[] pillBg = null;
        int microRad = Math.Max(5, (int)Math.Round(6.0 * scale));
        int pillRad = Math.Max(2, (int)Math.Round(2.8 * scale));
        Parallel.Invoke(ParallelOpts(),
            () => { microBg = MicroBlurWallpaper(rawBg, pw, ph, microRad); },
            () => { pillBg = MicroBlurWallpaper(rawBg, pw, ph, pillRad); }
        );

        // 0: scene, 1: resultCard, 2..12: pill triples (Install, Restore, Browse, Conflicts, Close, VpnTg, VpnWeb, ResultOk, ResultYes, ResultNo, ResultClose)
        var outArr = new object[13];
        int[] xs = new int[]   { 46,  337, 494, 226, 580, 352, 494, 226, 140, 360, 522 };
        int[] ys = new int[]   { 192, 192, 126, 50,  50,  362, 362, 324, 324, 324, 130 };
        int[] ws = new int[]   { 277, 277, 108, 346, 34,  134, 108, 208, 208, 160, 32 };
        int[] hs = new int[]   { 52,  52,  36,  34,  34,  34,  34,  44,  44,  44,  32 };
        int[] vars = new int[] { 0,   3,   6,   6,   6,   6,   6,   9,   9,   12,  12 };

        var jobs = new Action[13];
        jobs[0] = () => {
            outArr[0] = RenderScene(W, H, scale, rawBg, microBg,
                18, 18, 624, 468, 30,
                0,  0,  0,   0,   1,
                46, 112, 568, 64, 18,
                46, 260, 568, 76, 18,
                46, 350, 568, 58, 18);
        };
        jobs[1] = () => {
            outArr[1] = RenderGlassCardAt(rawBg, microBg, W, H, 90, 114, 480, 276, 26, scale);
        };
        for (int i = 0; i < 11; i++) {
            int idx = i;
            jobs[2 + idx] = () => {
                outArr[2 + idx] = RenderPillTriple(rawBg, pillBg, W, H, xs[idx], ys[idx], ws[idx], hs[idx], scale, vars[idx]);
            };
        }
        Parallel.For(0, jobs.Length, ParallelOpts(), j => jobs[j]());
        return outArr;
    }

    public static object[] RenderConflictsGuiTextures(int W, int H, double scale, string kitRoot) {
        int pw = (int)Math.Round(W * scale);
        int ph = (int)Math.Round(H * scale);
        float[] rawBg = BuildWallpaper(pw, ph, kitRoot);
        float[] microBg = null;
        float[] pillBg = null;
        int microRad = Math.Max(5, (int)Math.Round(6.0 * scale));
        int pillRad = Math.Max(2, (int)Math.Round(2.8 * scale));
        Parallel.Invoke(ParallelOpts(),
            () => { microBg = MicroBlurWallpaper(rawBg, pw, ph, microRad); },
            () => { pillBg = MicroBlurWallpaper(rawBg, pw, ph, pillRad); }
        );

        // 0: scene, 1: resultCard, 2..10: pills (apply, selectAll, closeFooter, elevate, winClose, rOk, rYes, rNo, rCls)
        var outArr = new object[11];
        int[] xs = new int[] { 56, 232, 394, 500, 692, 286, 193, 419, 592 };
        int[] ys = new int[] { 462, 462, 462, 462, 58, 357, 357, 357, 151 };
        int[] ws = new int[] { 166, 152, 96, 224, 32, 208, 212, 168, 32 };
        int[] hs = new int[] { 42, 42, 42, 42, 32, 46, 46, 46, 32 };
        int[] vars = new int[] { 9, 12, 12, 6, 6, 9, 9, 12, 12 };

        var jobs = new Action[11];
        jobs[0] = () => {
            outArr[0] = RenderScene(W, H, scale, rawBg, microBg,
                18, 18, 744, 524, 30,
                0, 0, 0, 0, 1,
                56, 134, 668, 254, 18,
                56, 398, 668, 48, 16,
                0, 0, 0, 0, 1);
        };
        jobs[1] = () => {
            outArr[1] = RenderGlassCardAt(rawBg, microBg, W, H, 140, 135, 500, 290, 28, scale);
        };
        for (int i = 0; i < 9; i++) {
            int idx = i;
            jobs[2 + idx] = () => {
                outArr[2 + idx] = RenderPillTriple(rawBg, pillBg, W, H, xs[idx], ys[idx], ws[idx], hs[idx], scale, vars[idx]);
            };
        }
        Parallel.For(0, jobs.Length, ParallelOpts(), j => jobs[j]());
        return outArr;
    }
}

public sealed class LiquidWaterSession {
    public readonly Button Btn;
    private readonly System.Windows.Controls.Image _waterImg;
    private readonly int _w;
    private readonly int _h;
    private readonly float _scale;
    private readonly byte[] _normPx;
    private readonly byte[] _hovPx;
    private readonly byte[] _pressPx;
    private readonly byte[] _mask;
    private readonly int[] _safeMinX;
    private readonly int[] _safeMaxX;
    private readonly int _safeMinY;
    private readonly int _safeMaxY;
    private float[] _h1;
    private float[] _h2;
    private readonly byte[] _frame;
    private readonly WriteableBitmap _wb;
    private double _lastX;
    private double _lastY;
    private bool _hasLast;
    private float _hoverGlow;
    private float _ptrX = -1000.0f;
    private float _ptrY = -1000.0f;
    private float _renderedPtrX = -1000.0f;
    private float _renderedPtrY = -1000.0f;
    private float _renderedGlow = -1.0f;
    private bool _hadWavesLastFrame;
    private bool _wasPressed;
    private double _physAccum;
    private int _prevDirtyMinY = -1;
    private int _prevDirtyMaxY = -1;
    public bool IsActive;
    internal Action UnbindEvents;

    private static readonly ParallelOptions _waterParOpts = new ParallelOptions {
        MaxDegreeOfParallelism = Math.Min(4, Math.Max(1, Environment.ProcessorCount))
    };

    public LiquidWaterSession(Button btn, System.Windows.Controls.Image waterImg,
        BitmapSource normBmp, BitmapSource hovBmp, BitmapSource pressBmp) {
        Btn = btn;
        _waterImg = waterImg;
        _w = normBmp.PixelWidth;
        _h = normBmp.PixelHeight;
        _scale = (float)(normBmp.DpiX / 96.0);
        if (_scale < 1.0f) _scale = 1.0f;

        int len = _w * _h * 4;
        _normPx = new byte[len];
        _hovPx = new byte[len];
        _pressPx = new byte[len];
        int stride = _w * 4;
        normBmp.CopyPixels(_normPx, stride, 0);
        hovBmp.CopyPixels(_hovPx, stride, 0);
        pressBmp.CopyPixels(_pressPx, stride, 0);

        _mask = new byte[_w * _h];
        for (int i = 0, p = 3; i < _mask.Length; i++, p += 4) {
            _mask[i] = _normPx[p];
        }
        _safeMinX = new int[_h];
        _safeMaxX = new int[_h];
        int sMinY = _h, sMaxY = -1;
        for (int y = 0; y < _h; y++) {
            int rMin = _w, rMax = -1;
            int row = y * _w;
            for (int x = 2; x < _w - 2; x++) {
                if (_mask[row + x] >= 245) {
                    if (x < rMin) rMin = x;
                    rMax = x;
                }
            }
            if (rMax >= rMin && y >= 2 && y < _h - 2) {
                if (y < sMinY) sMinY = y;
                sMaxY = y;
                _safeMinX[y] = Math.Min(rMax, rMin + 1);
                _safeMaxX[y] = Math.Max(_safeMinX[y], rMax - 1);
            } else {
                _safeMinX[y] = _w / 2;
                _safeMaxX[y] = _w / 2;
            }
        }
        _safeMinY = sMaxY >= sMinY ? sMinY : 2;
        _safeMaxY = sMaxY >= sMinY ? sMaxY : _h - 3;

        _h1 = new float[_w * _h];
        _h2 = new float[_w * _h];
        _frame = new byte[len];
        _wb = new WriteableBitmap(_w, _h, normBmp.DpiX, normBmp.DpiY, PixelFormats.Bgra32, null);
        _waterImg.Source = _wb;
    }

    private void InjectWavelet(double ux, double uy, double radius, float amp) {
        if (!Btn.IsEnabled) return;
        double aw = Btn.ActualWidth > 1 ? Btn.ActualWidth : Btn.Width;
        double ah = Btn.ActualHeight > 1 ? Btn.ActualHeight : Btn.Height;
        if (aw <= 1 || ah <= 1) return;

        float cx = (float)(ux * _w / aw);
        float cy = (float)(uy * _h / ah);
        float r = (float)radius;
        int minX = Math.Max(2, (int)Math.Floor(cx - r * 2.1f));
        int maxX = Math.Min(_w - 3, (int)Math.Ceiling(cx + r * 2.1f));
        int minY = Math.Max(2, (int)Math.Floor(cy - r * 2.1f));
        int maxY = Math.Min(_h - 3, (int)Math.Ceiling(cy + r * 2.1f));
        float invR2 = 1.0f / (r * r);

        for (int y = minY; y <= maxY; y++) {
            float dy = y - cy;
            int row = y * _w;
            for (int x = minX; x <= maxX; x++) {
                int idx = row + x;
                if (_mask[idx] < 64) continue;
                float dx = x - cx;
                float d2 = (dx * dx + dy * dy) * invR2;
                if (d2 > 3.8f) continue;
                float env = (float)Math.Exp(-d2 * 1.40f);
                _h1[idx] += amp * env;
            }
        }
        WakeUp();
    }

    private void InjectSplash(double ux, double uy, double radius, float amp) {
        if (!Btn.IsEnabled) return;
        double aw = Btn.ActualWidth > 1 ? Btn.ActualWidth : Btn.Width;
        double ah = Btn.ActualHeight > 1 ? Btn.ActualHeight : Btn.Height;
        if (aw <= 1 || ah <= 1) return;

        float cx = (float)(ux * _w / aw);
        float cy = (float)(uy * _h / ah);
        float r = (float)radius;
        int minX = Math.Max(2, (int)Math.Floor(cx - r * 2.4f));
        int maxX = Math.Min(_w - 3, (int)Math.Ceiling(cx + r * 2.4f));
        int minY = Math.Max(2, (int)Math.Floor(cy - r * 2.4f));
        int maxY = Math.Min(_h - 3, (int)Math.Ceiling(cy + r * 2.4f));
        float invR2 = 1.0f / (r * r);

        for (int y = minY; y <= maxY; y++) {
            float dy = y - cy;
            int row = y * _w;
            for (int x = minX; x <= maxX; x++) {
                int idx = row + x;
                if (_mask[idx] < 64) continue;
                float dx = x - cx;
                float d2 = (dx * dx + dy * dy) * invR2;
                if (d2 > 4.6f) continue;
                // Smooth concentric Gaussian drop with gentle displaced rim (no harsh chrome crater)
                float core = (float)Math.Exp(-d2 * 1.45f);
                float ring = (float)Math.Exp(-(d2 - 1.25f) * (d2 - 1.25f) * 1.6f);
                _h1[idx] += amp * (core - 0.30f * ring);
            }
        }
        WakeUp();
    }

    private void WakeUp() {
        if (!IsActive) {
            IsActive = true;
            _waterImg.Visibility = Visibility.Visible;
            LiquidWaterManager.EnsureRunning();
        }
    }

    private void UpdatePointerCoords(double ux, double uy) {
        double aw = Btn.ActualWidth > 1 ? Btn.ActualWidth : Btn.Width;
        double ah = Btn.ActualHeight > 1 ? Btn.ActualHeight : Btn.Height;
        if (aw > 1 && ah > 1) {
            _ptrX = (float)(ux * _w / aw);
            _ptrY = (float)(uy * _h / ah);
        }
    }

    public void OnEnter(double x, double y) {
        if (!Btn.IsEnabled) return;
        _lastX = x; _lastY = y; _hasLast = true;
        _hoverGlow = 1.0f;
        UpdatePointerCoords(x, y);
        InjectWavelet(x, y, 8.2f * _scale, -4.4f);
    }

    public void OnMove(double x, double y) {
        if (!Btn.IsEnabled) return;
        if (!_hasLast) { OnEnter(x, y); return; }
        _hoverGlow = 1.0f;
        UpdatePointerCoords(x, y);
        double dx = x - _lastX;
        double dy = y - _lastY;
        double dist = Math.Sqrt(dx * dx + dy * dy);
        if (dist < 2.6) {
            WakeUp();
            return;
        }
        int steps = Math.Min(6, Math.Max(1, (int)(dist / 5.0)));
        float amp = (float)Math.Min(5.2, 2.8 + dist * 0.095);
        for (int s = 1; s <= steps; s++) {
            double t = (double)s / steps;
            InjectWavelet(_lastX + dx * t, _lastY + dy * t, 7.2f * _scale, -amp);
        }
        _lastX = x; _lastY = y;
    }

    public void OnLeave() {
        _hasLast = false;
        if (_hoverGlow > 0.01f || _hadWavesLastFrame) WakeUp();
    }

    public void OnDown(double x, double y) {
        if (!Btn.IsEnabled) return;
        _lastX = x; _lastY = y; _hasLast = true;
        _hoverGlow = 1.0f;
        UpdatePointerCoords(x, y);
        InjectSplash(x, y, 10.2f * _scale, -11.5f);
    }

    public void OnUp() {
        if (_wasPressed || _waterImg.Visibility == Visibility.Visible) WakeUp();
    }

    internal void ReleaseSource() {
        IsActive = false;
        _waterImg.Visibility = Visibility.Collapsed;
        _waterImg.Source = null;
        if (UnbindEvents != null) {
            try { UnbindEvents(); } catch {}
            UnbindEvents = null;
        }
    }

    private static float SampleChan(byte[] src, int w, int h, float fx, float fy, int chan) {
        if (fx < 0.0f) fx = 0.0f; else if (fx > w - 1.001f) fx = w - 1.001f;
        if (fy < 0.0f) fy = 0.0f; else if (fy > h - 1.001f) fy = h - 1.001f;
        int x0 = (int)fx; int y0 = (int)fy;
        float tx = fx - x0; float ty = fy - y0;
        int i00 = (y0 * w + x0) * 4 + chan;
        int i10 = i00 + 4;
        int i01 = i00 + w * 4;
        int i11 = i01 + 4;
        float r0 = src[i00] + (src[i10] - src[i00]) * tx;
        float r1 = src[i01] + (src[i11] - src[i01]) * tx;
        return r0 + (r1 - r0) * ty;
    }

    public bool StepAndRender() {
        return StepAndRender(12.0);
    }

    public bool StepAndRender(double dtMs) {
        int w = _w, h = _h;
        byte[] mask = _mask;
        const double physDt = 12.0;
        _physAccum += dtMs;
        if (_physAccum > 36.0) _physAccum = 36.0;

        bool stepped = false;
        float maxEnergy = 0.0f;
        int dMinY = h, dMaxY = -1;

        while (_physAccum >= physDt) {
            _physAccum -= physDt;
            stepped = true;
            float[] c = _h1;
            float[] pBuf = _h2;
            float damping = 0.985f;
            maxEnergy = 0.0f;
            dMinY = h; dMaxY = -1;

            for (int y = 1; y < h - 1; y++) {
                int row = y * w;
                float rowMax = 0.0f;
                for (int x = 1; x < w - 1; x++) {
                    int i = row + x;
                    if (mask[i] < 16) {
                        pBuf[i] = 0.0f;
                        continue;
                    }
                    float sum = (c[i - 1] + c[i + 1] + c[i - w] + c[i + w]) * 0.38f
                              + (c[i - w - 1] + c[i - w + 1] + c[i + w - 1] + c[i + w + 1]) * 0.12f;
                    float next = (sum - pBuf[i]) * damping;
                    if (mask[i - 1] < 128 || mask[i + 1] < 128 || mask[i - w] < 128 || mask[i + w] < 128) {
                        next *= 0.88f;
                    }
                    if (next > 22.0f) next = 22.0f; else if (next < -22.0f) next = -22.0f;
                    pBuf[i] = next;
                    float absV = next < 0.0f ? -next : next;
                    if (absV > rowMax) rowMax = absV;
                }
                if (rowMax > 0.004f) {
                    if (y < dMinY) dMinY = y;
                    dMaxY = y;
                    if (rowMax > maxEnergy) maxEnergy = rowMax;
                }
            }
            _h1 = pBuf;
            _h2 = c;
        }

        if (!stepped) {
            float[] c = _h1;
            for (int y = 1; y < h - 1; y++) {
                int row = y * w;
                for (int x = 1; x < w - 1; x++) {
                    float v = c[row + x];
                    float absV = v < 0.0f ? -v : v;
                    if (absV > 0.004f) {
                        if (y < dMinY) dMinY = y;
                        dMaxY = y;
                        if (absV > maxEnergy) maxEnergy = absV;
                    }
                }
            }
        }

        float[] curr = _h1;
        float[] prev = _h2;

        float targetGlow = (_hasLast && Btn.IsMouseOver && Btn.IsEnabled) ? 1.0f : 0.0f;
        float glowStep = (float)Math.Min(1.0, dtMs / 135.0);
        _hoverGlow += (targetGlow - _hoverGlow) * glowStep;
        if (Math.Abs(targetGlow - _hoverGlow) < 0.01f) _hoverGlow = targetGlow;

        bool waveQuiet = (maxEnergy < 0.005f);
        bool pressedNow = Btn.IsPressed;
        bool pressChanged = (pressedNow != _wasPressed);
        bool glowActive = (_hoverGlow > 0.01f);
        bool glowChanged = Math.Abs(_hoverGlow - _renderedGlow) > 0.008f
            || (glowActive && (Math.Abs(_ptrX - _renderedPtrX) > 0.4f || Math.Abs(_ptrY - _renderedPtrY) > 0.4f));

        if (waveQuiet) {
            Array.Clear(_h1, 0, _h1.Length);
            Array.Clear(_h2, 0, _h2.Length);
            _physAccum = 0.0;
            if (!glowActive) {
                _prevDirtyMinY = -1;
                _prevDirtyMaxY = -1;
                _renderedGlow = 0.0f;
                _hadWavesLastFrame = false;
                _wasPressed = pressedNow;
                IsActive = false;
                _waterImg.Visibility = Visibility.Collapsed;
                return false;
            }
            if (!glowChanged && !_hadWavesLastFrame && !pressChanged) {
                IsActive = false;
                return false;
            }
        }
        _hadWavesLastFrame = !waveQuiet;
        _wasPressed = pressedNow;

        // Temporal blend factor [0..1] for butter-smooth 120/144/165/240Hz display VSync without changing wave speed
        float alpha = waveQuiet ? 0.0f : (float)(_physAccum / physDt);
        if (alpha < 0.0f) alpha = 0.0f; else if (alpha > 1.0f) alpha = 1.0f;
        float invAlpha = 1.0f - alpha;

        float glowRadPx = 42.0f * _scale;
        int gPad = (int)Math.Ceiling(glowRadPx * 1.55f);
        int renderMinY = dMaxY >= dMinY ? Math.Max(0, dMinY - Math.Max(4, (int)Math.Ceiling(10.0f * _scale))) : h - 1;
        int renderMaxY = dMaxY >= dMinY ? Math.Min(h - 1, dMaxY + Math.Max(4, (int)Math.Ceiling(10.0f * _scale))) : 0;
        if (glowActive || _renderedGlow > 0.01f) {
            int pMinY = Math.Max(0, (int)Math.Floor(_ptrY - gPad));
            int pMaxY = Math.Min(h - 1, (int)Math.Ceiling(_ptrY + gPad));
            if (pMinY < renderMinY) renderMinY = pMinY;
            if (pMaxY > renderMaxY) renderMaxY = pMaxY;
        }
        if (renderMaxY < renderMinY) { renderMinY = 0; renderMaxY = h - 1; }
        int writeMinY = (_prevDirtyMinY >= 0 && _prevDirtyMinY < renderMinY) ? _prevDirtyMinY : renderMinY;
        int writeMaxY = (_prevDirtyMaxY >= 0 && _prevDirtyMaxY > renderMaxY) ? _prevDirtyMaxY : renderMaxY;
        _prevDirtyMinY = renderMinY;
        _prevDirtyMaxY = renderMaxY;
        _renderedGlow = _hoverGlow;
        _renderedPtrX = _ptrX;
        _renderedPtrY = _ptrY;

        byte[] src = Btn.IsPressed ? _pressPx : (Btn.IsMouseOver ? _hovPx : _normPx);
        byte[] dst = _frame;
        if (writeMinY > 0) {
            Buffer.BlockCopy(src, 0, dst, 0, writeMinY * w * 4);
        }
        if (writeMaxY < h - 1) {
            int tailStart = (writeMaxY + 1) * w * 4;
            Buffer.BlockCopy(src, tailStart, dst, tailStart, dst.Length - tailStart);
        }

        float refractPx = 4.6f * _scale;
        float dispPx = 0.22f * _scale;
        float sMinY = (float)_safeMinY;
        float sMaxY = (float)_safeMaxY;
        int[] rMinArr = _safeMinX;
        int[] rMaxArr = _safeMaxX;
        int rowCount = writeMaxY - writeMinY + 1;
        float glowCur = _hoverGlow;
        float ptrXCur = _ptrX;
        float ptrYCur = _ptrY;
        float invGlowR2 = 1.0f / (glowRadPx * glowRadPx);

        Action<int> renderRow = y => {
            int row = y * w;
            bool innerY = (y > 2 && y < h - 3);
            float dyPtr = y - ptrYCur;
            float dyPtr2 = dyPtr * dyPtr;
            bool rowNearPtr = glowActive && (dyPtr2 < glowRadPx * glowRadPx * 2.2f);
            for (int x = 0; x < w; x++) {
                int i = row + x;
                int p = i * 4;
                byte a = mask[i];
                if (a == 0) {
                    dst[p] = 0; dst[p + 1] = 0; dst[p + 2] = 0; dst[p + 3] = 0;
                    continue;
                }
                if (!innerY || x <= 2 || x >= w - 3) {
                    dst[p] = src[p]; dst[p + 1] = src[p + 1]; dst[p + 2] = src[p + 2]; dst[p + 3] = src[p + 3];
                    continue;
                }

                float ptrEnv = 0.0f;
                if (rowNearPtr) {
                    float dxPtr = x - ptrXCur;
                    float pd2 = (dxPtr * dxPtr + dyPtr2) * invGlowR2;
                    if (pd2 < 2.4f) {
                        ptrEnv = (float)Math.Exp(-pd2 * 1.45f) * glowCur;
                    }
                }

                float rawNx = 0.0f, rawNy = 0.0f, rawS2 = 0.0f;
                if (!waveQuiet) {
                    float hL = prev[i - 1] * invAlpha + curr[i - 1] * alpha;
                    float hR = prev[i + 1] * invAlpha + curr[i + 1] * alpha;
                    float hU = prev[i - w] * invAlpha + curr[i - w] * alpha;
                    float hD = prev[i + w] * invAlpha + curr[i + w] * alpha;
                    rawNx = (hL - hR) * 0.46f;
                    rawNy = (hU - hD) * 0.46f;
                    rawS2 = rawNx * rawNx + rawNy * rawNy;
                }
                if (rawS2 < 0.00008f && ptrEnv < 0.004f) {
                    dst[p] = src[p]; dst[p + 1] = src[p + 1]; dst[p + 2] = src[p + 2]; dst[p + 3] = src[p + 3];
                    continue;
                }

                bool nearRim = (mask[i - 2] < 240 || mask[i + 2] < 240 || mask[i - 2 * w] < 240 || mask[i + 2 * w] < 240);
                float r, g, b;
                if (rawS2 >= 0.00008f) {
                    float hL = prev[i - 1] * invAlpha + curr[i - 1] * alpha;
                    float hR = prev[i + 1] * invAlpha + curr[i + 1] * alpha;
                    float hU = prev[i - w] * invAlpha + curr[i - w] * alpha;
                    float hD = prev[i + w] * invAlpha + curr[i + w] * alpha;
                    float softComp = 1.0f / (1.0f + 0.28f * rawS2);
                    float nx = rawNx * softComp;
                    float ny = rawNy * softComp;
                    float slope2 = nx * nx + ny * ny;

                    float rMul = nearRim ? 0.25f : 1.0f;
                    float sx = x + nx * refractPx * rMul;
                    float sy = y + ny * refractPx * rMul;
                    if (sy < sMinY) sy = sMinY; else if (sy > sMaxY) sy = sMaxY;
                    int syRow = (int)(sy + 0.5f);
                    float rowMin = (float)rMinArr[syRow];
                    float rowMax = (float)rMaxArr[syRow];
                    if (sx < rowMin) sx = rowMin; else if (sx > rowMax) sx = rowMax;

                    float dxC = nx * dispPx * rMul;
                    float dyC = ny * dispPx * rMul;
                    float sxB = sx - dxC; float syB = sy - dyC;
                    float sxR = sx + dxC; float syR = sy + dyC;
                    if (syB < sMinY) syB = sMinY; else if (syB > sMaxY) syB = sMaxY;
                    int syBRow = (int)(syB + 0.5f);
                    float bMin = (float)rMinArr[syBRow]; float bMax = (float)rMaxArr[syBRow];
                    if (sxB < bMin) sxB = bMin; else if (sxB > bMax) sxB = bMax;
                    if (syR < sMinY) syR = sMinY; else if (syR > sMaxY) syR = sMaxY;
                    int syRRow = (int)(syR + 0.5f);
                    float rMin = (float)rMinArr[syRRow]; float rMax = (float)rMaxArr[syRRow];
                    if (sxR < rMin) sxR = rMin; else if (sxR > rMax) sxR = rMax;

                    b = SampleChan(src, w, h, sxB, syB, 0);
                    g = SampleChan(src, w, h, sx, sy, 1);
                    r = SampleChan(src, w, h, sxR, syR, 2);

                    float slopeMag = (float)Math.Sqrt(slope2);
                    float invLen = 1.0f / (float)Math.Sqrt(slope2 + 1.0f);
                    float nzx = nx * invLen;
                    float nzy = ny * invLen;
                    float nzz = invLen;

                    float baseLum = (r * 0.25f + g * 0.55f + b * 0.20f) * (1.0f / 255.0f);
                    float darkBoost = 1.0f + (1.0f - baseLum) * 1.40f;

                    float fresBase = 1.0f - nzz;
                    float fresnel = fresBase * 0.42f + fresBase * fresBase * 0.45f;
                    float lightDot = -nzx * 0.48f - nzy * 0.87f;
                    float slopeGain = slopeMag * 0.88f;
                    if (slopeGain > 1.0f) slopeGain = 1.0f;

                    float specSharp = 0.0f;
                    float specBroad = 0.0f;
                    float shadow = 0.0f;
                    if (lightDot > 0.0f) {
                        float ld2 = lightDot * lightDot;
                        float ld4 = ld2 * ld2;
                        specSharp = ld4 * slopeGain;
                        specBroad = lightDot * (slopeGain * 0.48f);
                    } else {
                        float shGain = slopeMag * 0.16f;
                        if (shGain > 0.20f) shGain = 0.20f;
                        shadow = (-lightDot) * shGain;
                    }

                    float hC = prev[i] * invAlpha + curr[i] * alpha;
                    float lap = hC - (hL + hR + hU + hD) * 0.25f;
                    float caustic = lap > 0.0f ? (lap * 0.55f > 1.0f ? 0.62f : lap * 0.55f * 0.62f) : 0.0f;

                    float waterTint = slopeMag * 0.035f;
                    if (waterTint > 0.085f) waterTint = 0.085f;
                    r = r * (1.0f - waterTint) + 175.0f * waterTint;
                    g = g * (1.0f - waterTint) + 220.0f * waterTint;
                    b = b * (1.0f - waterTint) + 255.0f * waterTint;

                    float shade = 1.0f - shadow;
                    r *= shade; g *= shade; b *= shade;

                    float wetHighlight = (specSharp * 115.0f + specBroad * 55.0f + caustic * 62.0f) * darkBoost;
                    float skyGlow = fresnel * 64.0f * darkBoost;
                    r += wetHighlight * 0.90f + skyGlow * 0.52f;
                    g += wetHighlight * 0.98f + skyGlow * 0.86f;
                    b += wetHighlight * 1.00f + skyGlow * 1.04f;
                } else {
                    b = src[p]; g = src[p + 1]; r = src[p + 2];
                }

                if (ptrEnv >= 0.004f) {
                    float rimBoost = nearRim ? 2.35f : 0.85f;
                    float pStr = ptrEnv * rimBoost;
                    r += pStr * 32.0f;
                    g += pStr * 42.0f;
                    b += pStr * 56.0f;
                }

                int ri = (int)(r + 0.5); if (ri < 0) ri = 0; else if (ri > 255) ri = 255;
                int gi = (int)(g + 0.5); if (gi < 0) gi = 0; else if (gi > 255) gi = 255;
                int bi = (int)(b + 0.5); if (bi < 0) bi = 0; else if (bi > 255) bi = 255;

                dst[p] = (byte)bi;
                dst[p + 1] = (byte)gi;
                dst[p + 2] = (byte)ri;
                dst[p + 3] = a;
            }
        };

        if (w * rowCount >= 6500) {
            Parallel.For(writeMinY, writeMaxY + 1, _waterParOpts, renderRow);
        } else {
            for (int y = writeMinY; y <= writeMaxY; y++) renderRow(y);
        }

        _wb.WritePixels(new Int32Rect(0, writeMinY, w, rowCount), dst, w * 4, writeMinY * w * 4);
        return true;
    }
}

public static class LiquidWaterManager {
    private static readonly List<LiquidWaterSession> _sessions = new List<LiquidWaterSession>();
    private static bool _hooked = false;
    private static long _lastTicks = 0;
    private static TimeSpan _lastRenderTime = TimeSpan.MinValue;

    public static void EnsureRunning() {
        if (_hooked) return;
        _hooked = true;
        _lastTicks = Stopwatch.GetTimestamp();
        _lastRenderTime = TimeSpan.MinValue;
        CompositionTarget.Rendering += OnRendering;
    }

    public static void Detach(params Button[] btns) {
        if (btns == null) return;
        for (int b = 0; b < btns.Length; b++) {
            var target = btns[b];
            if (target == null) continue;
            for (int i = _sessions.Count - 1; i >= 0; i--) {
                if (ReferenceEquals(_sessions[i].Btn, target)) {
                    _sessions[i].ReleaseSource();
                    _sessions.RemoveAt(i);
                }
            }
        }
    }

    public static void CleanupWindow(Window win, params FrameworkElement[] overlays) {
        if (win != null) _closingWindows.Remove(win);
        if (overlays != null) {
            for (int i = 0; i < overlays.Length; i++) {
                if (overlays[i] != null) _modalGen.Remove(overlays[i]);
            }
        }
    }

    private static void OnRendering(object sender, EventArgs e) {
        var re = e as RenderingEventArgs;
        if (re != null) {
            if (re.RenderingTime == _lastRenderTime) return;
            _lastRenderTime = re.RenderingTime;
        }
        long now = Stopwatch.GetTimestamp();
        double dtMs = (now - _lastTicks) * 1000.0 / Stopwatch.Frequency;
        _lastTicks = now;
        if (dtMs > 45.0) dtMs = 45.0;
        else if (dtMs < 1.0) dtMs = 1.0;

        bool anyActive = false;
        for (int i = 0; i < _sessions.Count; i++) {
            var s = _sessions[i];
            if (!s.IsActive) continue;
            if (s.StepAndRender(dtMs)) anyActive = true;
        }
        if (!anyActive && _hooked) {
            _hooked = false;
            CompositionTarget.Rendering -= OnRendering;
        }
    }

    public static void AnimateSurfaceOpen(FrameworkElement target, double fromScale, double slideY, int ms) {
        if (target == null) return;
        var st = new ScaleTransform(fromScale, fromScale);
        var tt = new TranslateTransform(0.0, slideY);
        var tg = new TransformGroup();
        tg.Children.Add(st);
        tg.Children.Add(tt);
        target.RenderTransformOrigin = new System.Windows.Point(0.5, 0.5);
        target.RenderTransform = tg;
        target.Opacity = 0.0;

        var opEase = new QuadraticEase(); opEase.EasingMode = EasingMode.EaseOut;
        var opAnim = new DoubleAnimation(0.0, 1.0, TimeSpan.FromMilliseconds(Math.Max(140, ms - 60)));
        opAnim.EasingFunction = opEase;
        target.BeginAnimation(UIElement.OpacityProperty, opAnim);

        var spEase = new BackEase(); spEase.Amplitude = 0.28; spEase.EasingMode = EasingMode.EaseOut;
        var sxAnim = new DoubleAnimation(fromScale, 1.0, TimeSpan.FromMilliseconds(ms));
        sxAnim.EasingFunction = spEase;
        var syAnim = new DoubleAnimation(fromScale, 1.0, TimeSpan.FromMilliseconds(ms));
        syAnim.EasingFunction = spEase;
        st.BeginAnimation(ScaleTransform.ScaleXProperty, sxAnim);
        st.BeginAnimation(ScaleTransform.ScaleYProperty, syAnim);

        var slEase = new QuinticEase(); slEase.EasingMode = EasingMode.EaseOut;
        var tyAnim = new DoubleAnimation(slideY, 0.0, TimeSpan.FromMilliseconds(ms));
        tyAnim.EasingFunction = slEase;
        tt.BeginAnimation(TranslateTransform.YProperty, tyAnim);
    }

    private static readonly Dictionary<FrameworkElement, int> _modalGen = new Dictionary<FrameworkElement, int>();

    public static void AnimateModalOpen(FrameworkElement overlay, FrameworkElement card) {
        if (overlay == null) return;
        int g;
        _modalGen.TryGetValue(overlay, out g);
        _modalGen[overlay] = ++g;
        overlay.Visibility = Visibility.Visible;
        var fadeEase = new QuadraticEase(); fadeEase.EasingMode = EasingMode.EaseOut;
        var fadeAnim = new DoubleAnimation(0.0, 1.0, TimeSpan.FromMilliseconds(180));
        fadeAnim.EasingFunction = fadeEase;
        overlay.BeginAnimation(UIElement.OpacityProperty, fadeAnim);
        if (card != null) AnimateSurfaceOpen(card, 0.88, 12.0, 270);
    }

    public static void AnimateModalClose(FrameworkElement overlay, Action onDone) {
        if (overlay == null) { if (onDone != null) onDone(); return; }
        int g;
        _modalGen.TryGetValue(overlay, out g);
        int myGen = ++g;
        _modalGen[overlay] = myGen;
        var fadeEase = new QuadraticEase(); fadeEase.EasingMode = EasingMode.EaseIn;
        var fadeAnim = new DoubleAnimation(overlay.Opacity, 0.0, TimeSpan.FromMilliseconds(120));
        fadeAnim.EasingFunction = fadeEase;
        fadeAnim.Completed += delegate {
            int curGen;
            if (!_modalGen.TryGetValue(overlay, out curGen) || curGen != myGen) return;
            overlay.Visibility = Visibility.Collapsed;
            overlay.BeginAnimation(UIElement.OpacityProperty, null);
            overlay.Opacity = 1.0;
            if (onDone != null) onDone();
        };
        overlay.BeginAnimation(UIElement.OpacityProperty, fadeAnim);
    }

    private static readonly HashSet<Window> _closingWindows = new HashSet<Window>();

    public static void AnimateWindowClose(FrameworkElement target, Window win) {
        if (win == null) return;
        if (!_closingWindows.Add(win)) return;
        if (target == null) { win.Close(); return; }
        var st = new ScaleTransform(1.0, 1.0);
        target.RenderTransformOrigin = new System.Windows.Point(0.5, 0.5);
        target.RenderTransform = st;
        var ease = new QuadraticEase(); ease.EasingMode = EasingMode.EaseIn;
        var opAnim = new DoubleAnimation(target.Opacity, 0.0, TimeSpan.FromMilliseconds(130));
        opAnim.EasingFunction = ease;
        opAnim.Completed += delegate { try { win.Close(); } catch {} };
        var sAnim = new DoubleAnimation(1.0, 0.94, TimeSpan.FromMilliseconds(130));
        sAnim.EasingFunction = ease;
        st.BeginAnimation(ScaleTransform.ScaleXProperty, sAnim);
        st.BeginAnimation(ScaleTransform.ScaleYProperty, sAnim);
        target.BeginAnimation(UIElement.OpacityProperty, opAnim);
    }

    private static void AnimateBtnScale(ScaleTransform st, double target, int ms, IEasingFunction ease) {
        var ax = new DoubleAnimation(target, TimeSpan.FromMilliseconds(ms));
        ax.EasingFunction = ease;
        var ay = new DoubleAnimation(target, TimeSpan.FromMilliseconds(ms));
        ay.EasingFunction = ease;
        st.BeginAnimation(ScaleTransform.ScaleXProperty, ax);
        st.BeginAnimation(ScaleTransform.ScaleYProperty, ay);
    }

    public static void Attach(Button btn, BitmapSource normBmp, BitmapSource hovBmp, BitmapSource pressBmp) {
        if (btn == null || normBmp == null) return;
        btn.ApplyTemplate();
        if (btn.Template == null) return;
        var img = btn.Template.FindName("ImgWater", btn) as System.Windows.Controls.Image;
        if (img == null) return;
        var root = btn.Template.FindName("BtnRoot", btn) as FrameworkElement;
        ScaleTransform btnScale = null;
        if (root != null) {
            btnScale = new ScaleTransform(1.0, 1.0);
            root.RenderTransformOrigin = new System.Windows.Point(0.5, 0.5);
            root.RenderTransform = btnScale;
        }
        var session = new LiquidWaterSession(btn, img, normBmp, hovBmp, pressBmp);
        _sessions.Add(session);

        var hoverEase = new CubicEase(); hoverEase.EasingMode = EasingMode.EaseOut; hoverEase.Freeze();
        var bounceEase = new BackEase(); bounceEase.Amplitude = 0.45; bounceEase.EasingMode = EasingMode.EaseOut; bounceEase.Freeze();

        MouseEventHandler onEnter = delegate(object s, MouseEventArgs e) {
            var pt = e.GetPosition(btn);
            session.OnEnter(pt.X, pt.Y);
            if (btnScale != null && btn.IsEnabled) AnimateBtnScale(btnScale, 1.018, 170, hoverEase);
        };
        MouseEventHandler onMove = delegate(object s, MouseEventArgs e) {
            var pt = e.GetPosition(btn);
            session.OnMove(pt.X, pt.Y);
        };
        MouseEventHandler onLeave = delegate(object s, MouseEventArgs e) {
            session.OnLeave();
            if (btnScale != null) AnimateBtnScale(btnScale, 1.0, 190, hoverEase);
        };
        MouseButtonEventHandler onDown = delegate(object s, MouseButtonEventArgs e) {
            var pt = e.GetPosition(btn);
            session.OnDown(pt.X, pt.Y);
            if (btnScale != null && btn.IsEnabled) AnimateBtnScale(btnScale, 0.955, 80, hoverEase);
        };
        MouseButtonEventHandler onUp = delegate(object s, MouseButtonEventArgs e) {
            session.OnUp();
            if (btnScale != null && btn.IsEnabled) {
                AnimateBtnScale(btnScale, btn.IsMouseOver ? 1.018 : 1.0, 260, bounceEase);
            }
        };
        btn.MouseEnter += onEnter;
        btn.MouseMove += onMove;
        btn.MouseLeave += onLeave;
        btn.PreviewMouseLeftButtonDown += onDown;
        btn.PreviewMouseLeftButtonUp += onUp;
        session.UnbindEvents = delegate {
            btn.MouseEnter -= onEnter;
            btn.MouseMove -= onMove;
            btn.MouseLeave -= onLeave;
            btn.PreviewMouseLeftButtonDown -= onDown;
            btn.PreviewMouseLeftButtonUp -= onUp;
        };
    }
}
'@

$manifestPath = Join-Path $PSScriptRoot 'release-manifest.json'
if (!(Test-Path -LiteralPath $manifestPath)) { $manifestPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'release-manifest.json' }
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$script:ExpectedVersion = [string]$manifest.version
$script:ExpectedReplacements = [int]$manifest.region_replacements
$script:RegionBuilds = @($manifest.windows.x64, $manifest.windows.arm64)
$script:RegionOriginal = ''
$script:RegionPatched = ''
$script:AsarOriginal = [string]$manifest.app_asar_original_sha256
$script:AsarRussian = [string]$manifest.app_asar_russian_sha256
$script:AsarPrevRussian = @($manifest.app_asar_prev_russian_sha256 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$script:KnownRussianAsars = @($script:AsarRussian) + $script:AsarPrevRussian

function Get-FileSha256([string]$Path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($Path)
    try {
        ([BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '').ToLowerInvariant()
    } finally {
        $stream.Dispose()
        $sha.Dispose()
    }
}

function Select-RegionBuild([string]$Server, [string]$ServerHash = '') {
    $hash = if ([string]::IsNullOrWhiteSpace($ServerHash)) { Get-FileSha256 $Server } else { $ServerHash }
    foreach ($build in $script:RegionBuilds) {
        if ($hash -in @($build.server_original_sha256, $build.server_patched_sha256)) {
            $script:RegionOriginal = $build.server_original_sha256
            $script:RegionPatched = $build.server_patched_sha256
            return $hash
        }
    }
    throw "Региональный компонент отличается от проверенных сборок $($script:ExpectedVersion)."
}

function Test-AntigravityDir([string]$Dir) {
    if ([string]::IsNullOrWhiteSpace($Dir)) { return $false }
    try {
        $resolved = [IO.Path]::GetFullPath($Dir.Trim()).TrimEnd('\')
        return ((Test-Path -LiteralPath (Join-Path $resolved 'Antigravity.exe')) -and
                (Test-Path -LiteralPath (Join-Path $resolved 'resources\bin\language_server.exe')) -and
                (Test-Path -LiteralPath (Join-Path $resolved 'resources\app.asar')))
    } catch {
        return $false
    }
}

function Resolve-AntigravityDirCandidate([string]$RawPath) {
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return '' }
    $clean = $RawPath.Trim()
    if ($clean.StartsWith('"')) {
        $endQ = $clean.IndexOf('"', 1)
        if ($endQ -gt 1) { $clean = $clean.Substring(1, $endQ - 1) }
    } elseif ($clean -match '^([^,]+\.(?:exe|cmd|bat))(?:\s|,|$)') {
        $clean = $Matches[1]
    }
    $clean = $clean.Trim('"', ' ')
    if ([string]::IsNullOrWhiteSpace($clean)) { return '' }
    try {
        if (Test-Path -LiteralPath $clean -PathType Leaf) { $clean = Split-Path -Parent $clean }
    } catch { return '' }

    $cur = $clean
    for ($depth = 0; $depth -lt 3 -and -not [string]::IsNullOrWhiteSpace($cur); $depth++) {
        if (Test-AntigravityDir $cur) { return ([IO.Path]::GetFullPath($cur).TrimEnd('\')) }
        $cur = Split-Path -Parent $cur
    }
    return ''
}

function Find-AntigravityLocation {
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $candidates = New-Object 'System.Collections.Generic.List[string]'
    $add = {
        param([string]$v)
        if (-not [string]::IsNullOrWhiteSpace($v) -and $seen.Add($v)) { [void]$candidates.Add($v) }
    }

    $fastPaths = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Antigravity'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Antigravity IDE'),
        (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs\Antigravity'),
        (Join-Path $env:ProgramFiles 'Antigravity'),
        (Join-Path ${env:ProgramFiles(x86)} 'Antigravity'),
        (Join-Path $env:ProgramW6432 'Antigravity'),
        'C:\Antigravity', 'D:\Antigravity', 'D:\Programs\Antigravity'
    )
    foreach ($p in $fastPaths) {
        $resolved = Resolve-AntigravityDirCandidate $p
        if (-not [string]::IsNullOrWhiteSpace($resolved)) {
            return [pscustomobject]@{ Found = $true; Path = $resolved }
        }
    }
    foreach ($p in $fastPaths) { & $add $p }

    try {
        $procs = if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
            Get-CimInstance Win32_Process -Filter "Name='Antigravity.exe'" -ErrorAction SilentlyContinue
        } else {
            Get-WmiObject Win32_Process -Filter "Name='Antigravity.exe'" -ErrorAction SilentlyContinue
        }
        foreach ($proc in $procs) { & $add $proc.ExecutablePath }
    } catch {}

    foreach ($regRoot in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )) {
        try {
            $entries = Get-ItemProperty -Path $regRoot -ErrorAction SilentlyContinue | Where-Object {
                $_.PSChildName -like '*Antigravity*' -or $_.DisplayName -like '*Antigravity*'
            }
            foreach ($entry in $entries) {
                foreach ($val in @($entry.InstallLocation, $entry.DisplayIcon, $entry.UninstallString)) { & $add $val }
            }
        } catch {}
    }

    foreach ($appKey in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\Antigravity.exe',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\App Paths\Antigravity.exe'
    )) {
        try {
            $ap = Get-ItemProperty -LiteralPath $appKey -ErrorAction SilentlyContinue
            if ($ap) { foreach ($val in @($ap.'(default)', $ap.Path)) { & $add $val } }
        } catch {}
    }

    foreach ($cmdName in @('Antigravity.exe', 'antigravity')) {
        try {
            $cmd = Get-Command $cmdName -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($cmd) { & $add $cmd.Source }
        } catch {}
    }

    try {
        $shell = New-Object -ComObject WScript.Shell
        foreach ($lnkRoot in @(
            (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'),
            (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
            ([Environment]::GetFolderPath('Desktop')),
            ([Environment]::GetFolderPath('CommonDesktopDirectory'))
        )) {
            if ([string]::IsNullOrWhiteSpace($lnkRoot) -or -not (Test-Path -LiteralPath $lnkRoot)) { continue }
            $lnks = Get-ChildItem -LiteralPath $lnkRoot -Filter '*Antigravity*.lnk' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 8
            foreach ($lnk in $lnks) {
                try { & $add ($shell.CreateShortcut($lnk.FullName).TargetPath) } catch {}
            }
        }
    } catch {}

    foreach ($raw in $candidates) {
        $resolved = Resolve-AntigravityDirCandidate $raw
        if (-not [string]::IsNullOrWhiteSpace($resolved)) {
            return [pscustomobject]@{ Found = $true; Path = $resolved }
        }
    }
    return [pscustomobject]@{ Found = $false; Path = '' }
}

function Get-BackupDir([string]$TargetApp) {
    $root = Join-Path $env:LOCALAPPDATA ('Antigravity-RU-Patcher\backups\' + $script:ExpectedVersion)
    $defaultApp = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Programs\Antigravity')).TrimEnd('\')
    $resolved = [IO.Path]::GetFullPath($TargetApp).TrimEnd('\')
    if ($resolved.Equals($defaultApp, [StringComparison]::OrdinalIgnoreCase)) { return $root }
    $bytes = [Text.Encoding]::UTF8.GetBytes($resolved.ToLowerInvariant())
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hex = ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant().Substring(0, 12)
    } finally { $sha.Dispose() }
    return (Join-Path $root ("custom-" + $hex))
}

function Test-AppTarget([string]$TargetApp, [bool]$AllowRunning = $false) {
    if ([string]::IsNullOrWhiteSpace($TargetApp)) {
        throw "Расположение Antigravity не найдено. Выберите папку с установленным Antigravity $($script:ExpectedVersion)."
    }
    $exe = Join-Path $TargetApp 'Antigravity.exe'
    $server = Join-Path $TargetApp 'resources\bin\language_server.exe'
    $asar = Join-Path $TargetApp 'resources\app.asar'
    if (!(Test-Path -LiteralPath $exe) -or !(Test-Path -LiteralPath $server) -or !(Test-Path -LiteralPath $asar)) {
        throw 'В выбранной папке не найдена установка Antigravity (Antigravity.exe, resources\app.asar, language_server.exe).'
    }
    $info = (Get-Item -LiteralPath $exe).VersionInfo
    $v = '{0}.{1}.{2}' -f $info.ProductMajorPart, $info.ProductMinorPart, $info.ProductBuildPart
    if ($v -ne $script:ExpectedVersion) {
        throw "Этот выпуск предназначен для Antigravity $($script:ExpectedVersion). Найдена версия $v."
    }
    if (-not $AllowRunning) {
        $resolvedRoot = ([IO.Path]::GetFullPath($TargetApp).TrimEnd('\') + '\').ToLowerInvariant()
        $procs = if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
            Get-CimInstance Win32_Process -Filter "Name='Antigravity.exe' OR Name='language_server.exe'" -ErrorAction SilentlyContinue
        } else {
            Get-WmiObject Win32_Process -Filter "Name='Antigravity.exe' OR Name='language_server.exe'" -ErrorAction SilentlyContinue
        }
        foreach ($p in @($procs)) {
            if ($p -and (-not $p.ExecutablePath -or $p.ExecutablePath.ToLowerInvariant().StartsWith($resolvedRoot))) {
                throw 'Закройте Antigravity и нажмите кнопку ещё раз.'
            }
        }
    }
    return @{ App = $TargetApp; Exe = $exe; Server = $server; Asar = $asar }
}

function Test-WriteAccess([string[]]$Directories) {
    foreach ($dir in $Directories) {
        $probe = Join-Path $dir ('.agy-write-test-' + [guid]::NewGuid().ToString('N') + '.tmp')
        try {
            [IO.File]::WriteAllBytes($probe, [byte[]]@(1))
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        } catch [UnauthorizedAccessException] {
            throw "Нет прав на запись в «$dir». Закройте Antigravity или запустите установщик от имени администратора."
        } catch {
            throw "Не удалось проверить запись в «$dir»: $($_.Exception.Message)"
        }
    }
}

function Save-Original([string]$Path, [string]$Destination, [string]$Expected, [string]$Label) {
    if (!(Test-Path -LiteralPath $Destination)) {
        if ((Get-FileSha256 $Path) -eq $Expected) {
            Copy-Item -LiteralPath $Path -Destination $Destination
        } else {
            $filename = if ($Label -eq 'app.asar') { 'app.asar.original' } else { 'language_server.exe.original' }
            $fallback = Join-Path $env:LOCALAPPDATA ("Programs\Antigravity-Patches\backups\$($script:ExpectedVersion)\$filename")
            if ($Label -in @('app.asar', 'language_server.exe') -and (Test-Path -LiteralPath $fallback) -and ((Get-FileSha256 $fallback) -eq $Expected)) {
                Copy-Item -LiteralPath $fallback -Destination $Destination
            } else {
                throw "Оригинал $Label для отката не найден. Переустановите Antigravity $($script:ExpectedVersion) и повторите."
            }
        }
    }
    if ((Get-FileSha256 $Destination) -ne $Expected) {
        throw "Резервная копия $Label не прошла проверку целостности."
    }
}

function Replace-File([string]$Source, [string]$Destination) {
    $temp = Join-Path (Split-Path -Parent $Destination) ([guid]::NewGuid().ToString() + '.tmp')
    try {
        [IO.File]::Copy($Source, $temp, $false)
        [IO.File]::Replace($temp, $Destination, [NullString]::Value)
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}

function Remove-Work([string]$Path) {
    $resolved = [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
    if ([IO.Path]::GetDirectoryName($resolved) -ne $tempRoot) { throw 'Временная папка находится вне допустимого каталога.' }
    if (!(Test-Path -LiteralPath $resolved -PathType Container)) { return }
    $name = [IO.Path]::GetFileName($resolved)
    if ($name -notmatch '^agy-(ru|restore)-[0-9a-f-]{36}$') { throw 'Неожиданное имя временной папки.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
}

function Invoke-PatchInstall([string]$TargetApp, [bool]$Russian, [string]$KitRoot) {
    $t = Test-AppTarget $TargetApp
    $server = $t.Server
    $asar = $t.Asar
    $currentRegion = Select-RegionBuild $server
    $backup = Get-BackupDir $TargetApp

    if ($currentRegion -notin @($script:RegionOriginal, $script:RegionPatched)) {
        throw "Региональный компонент отличается от проверенной версии $($script:ExpectedVersion)."
    }
    $currentAsar = Get-FileSha256 $asar
    if ($Russian -and $currentAsar -notin (@($script:AsarOriginal) + $script:KnownRussianAsars)) {
        throw "Файл интерфейса (app.asar) отличается от проверенной версии $($script:ExpectedVersion)."
    }

    Test-WriteAccess @((Split-Path -Parent $server), (Split-Path -Parent $asar))
    New-Item -ItemType Directory -Force -Path $backup | Out-Null

    $originalServer = Join-Path $backup 'language_server.original'
    Save-Original $server $originalServer $script:RegionOriginal 'language_server.exe'

    $originalAsar = Join-Path $backup 'app.asar.original'
    if ($Russian) {
        Save-Original $asar $originalAsar $script:AsarOriginal 'app.asar'
    }

    $work = Join-Path ([IO.Path]::GetTempPath()) ('agy-ru-' + [guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        $stagedServer = Join-Path $work 'language_server.patched'
        $data = [IO.File]::ReadAllBytes($originalServer)
        if (-not ('RegionPatch' -as [Type])) {
            Add-Type -TypeDefinition @'
using System;
public static class RegionPatch {
    public static int Apply(byte[] data) {
        byte[] source = System.Text.Encoding.ASCII.GetBytes("ineligible");
        byte[] target = System.Text.Encoding.ASCII.GetBytes("inexigible");
        int count = 0;
        for (int i = 0; i <= data.Length - source.Length; i++) {
            if (data[i] != source[0]) continue;
            int j = 1;
            while (j < source.Length && data[i + j] == source[j]) j++;
            if (j != source.Length) continue;
            Buffer.BlockCopy(target, 0, data, i, target.Length);
            count++;
            i += source.Length - 1;
        }
        return count;
    }
}
'@
        }
        $count = [RegionPatch]::Apply($data)
        if ($count -ne $script:ExpectedReplacements) {
            throw "Региональный компонент не прошёл проверку (ожидалось $($script:ExpectedReplacements) замен, получено $count)."
        }
        [IO.File]::WriteAllBytes($stagedServer, $data)
        if ((Get-FileSha256 $stagedServer) -ne $script:RegionPatched) { throw 'Результат регионального патча не прошёл проверку.' }

        $stagedAsar = $null
        if ($Russian -and $currentAsar -ne $script:AsarRussian) {
            $nodeExe = Join-Path $KitRoot 'runtime\node.exe'
            $locSrc = Join-Path $KitRoot 'localization'
            if (!(Test-Path -LiteralPath $nodeExe) -or !(Test-Path -LiteralPath (Join-Path $locSrc 'localize.cjs'))) {
                throw 'Не найдены файлы русификатора. Полностью распакуйте ZIP-архив и повторите.'
            }
            $localizer = Join-Path $work 'localization'
            Copy-Item -LiteralPath $locSrc -Destination $localizer -Recurse
            $fakeApp = Join-Path $work 'app'
            New-Item -ItemType Directory -Force -Path (Join-Path $fakeApp 'resources') | Out-Null
            Copy-Item -LiteralPath $originalAsar -Destination (Join-Path $fakeApp 'resources\app.asar')
            $outText = & $nodeExe (Join-Path $localizer 'localize.cjs') build $fakeApp 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw ("Не удалось подготовить русский перевод. " + ($outText | Out-String))
            }
            $stagedAsar = Join-Path $localizer ("backups\" + $script:ExpectedVersion + "\app.asar.preview")
            if ((Get-FileSha256 $stagedAsar) -ne $script:AsarRussian) { throw 'Результат сборки перевода не прошёл проверку.' }
        }

        if ((Get-FileSha256 $server) -ne $currentRegion -or (Get-FileSha256 $asar) -ne $currentAsar) {
            throw 'Файлы программы изменились во время подготовки. Повторите установку.'
        }

        $rollbackServer = Join-Path $work 'server.rollback'
        Copy-Item -LiteralPath $server -Destination $rollbackServer
        $rollbackAsar = Join-Path $work 'asar.rollback'
        if ($stagedAsar) { Copy-Item -LiteralPath $asar -Destination $rollbackAsar }

        try {
            if ($stagedAsar -and $currentAsar -ne $script:AsarRussian) { Replace-File $stagedAsar $asar }
            if ($currentRegion -ne $script:RegionPatched) { Replace-File $stagedServer $server }
        } catch {
            if ($stagedAsar -and (Test-Path -LiteralPath $rollbackAsar)) { Replace-File $rollbackAsar $asar }
            Replace-File $rollbackServer $server
            throw
        }
    } finally {
        Remove-Work $work
    }

    if ($Russian) { return 'Патч региона и русский перевод установлены. Можно открыть Antigravity.' }
    if ($currentAsar -in $script:KnownRussianAsars) {
        return 'Региональный патч установлен (установленный ранее русский перевод сохранён).'
    }
    return 'Региональный патч установлен. Можно открыть Antigravity.'
}

function Invoke-PatchRestore([string]$TargetApp, [bool]$Russian) {
    $t = Test-AppTarget $TargetApp
    $server = $t.Server
    $asar = $t.Asar
    $s = Select-RegionBuild $server
    $backup = Get-BackupDir $TargetApp

    if ($s -notin @($script:RegionOriginal, $script:RegionPatched)) {
        throw "Региональный компонент отличается от проверенной версии $($script:ExpectedVersion)."
    }
    $a = Get-FileSha256 $asar
    $isKnownRussianAsar = ($a -in $script:KnownRussianAsars)
    if ($Russian -and $a -ne $script:AsarOriginal -and -not $isKnownRussianAsar) {
        throw "Файл интерфейса отличается от проверенной версии $($script:ExpectedVersion)."
    }

    $savedServer = Join-Path $backup 'language_server.original'
    if ($s -ne $script:RegionOriginal) {
        if (!(Test-Path -LiteralPath $savedServer) -or (Get-FileSha256 $savedServer) -ne $script:RegionOriginal) {
            throw 'Исходный региональный компонент не найден в резервных копиях.'
        }
    }

    $savedAsar = Join-Path $backup 'app.asar.original'
    $restoreAsar = $false
    if ($isKnownRussianAsar) {
        if ((Test-Path -LiteralPath $savedAsar) -and (Get-FileSha256 $savedAsar) -eq $script:AsarOriginal) {
            $restoreAsar = $true
        } else {
            $fallback = Join-Path $env:LOCALAPPDATA ("Programs\Antigravity-Patches\backups\$($script:ExpectedVersion)\app.asar.original")
            if ((Test-Path -LiteralPath $fallback) -and (Get-FileSha256 $fallback) -eq $script:AsarOriginal) {
                $savedAsar = $fallback
                $restoreAsar = $true
            } else {
                throw 'Исходный файл интерфейса (app.asar) не найден в резервных копиях.'
            }
        }
    }

    if ($s -eq $script:RegionOriginal -and -not $restoreAsar) {
        return 'Оригинальные файлы Antigravity уже установлены.'
    }

    Test-WriteAccess @((Split-Path -Parent $server), (Split-Path -Parent $asar))
    $work = Join-Path ([IO.Path]::GetTempPath()) ('agy-restore-' + [guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        Copy-Item -LiteralPath $server -Destination (Join-Path $work 'server')
        if ($restoreAsar) { Copy-Item -LiteralPath $asar -Destination (Join-Path $work 'asar') }
        try {
            if ($restoreAsar) { Replace-File $savedAsar $asar }
            if ($s -ne $script:RegionOriginal) { Replace-File $savedServer $server }
        } catch {
            if ($restoreAsar) { Replace-File (Join-Path $work 'asar') $asar }
            Replace-File (Join-Path $work 'server') $server
            throw
        }
    } finally {
        Remove-Work $work
    }
    return 'Исходные файлы Antigravity восстановлены.'
}

function Get-RunningAntigravityProcesses([string]$TargetApp) {
    $normDir = ''
    if (-not [string]::IsNullOrWhiteSpace($TargetApp)) {
        try { $normDir = ([IO.Path]::GetFullPath($TargetApp)).TrimEnd('\') + '\' } catch {}
    }
    $found = New-Object 'System.Collections.Generic.List[object]'
    $seenIds = New-Object 'System.Collections.Generic.HashSet[int]'
    try {
        $cimProcs = if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
            Get-CimInstance Win32_Process -Filter "Name='Antigravity.exe' OR Name='language_server.exe'" -ErrorAction SilentlyContinue
        } else {
            Get-WmiObject Win32_Process -Filter "Name='Antigravity.exe' OR Name='language_server.exe'" -ErrorAction SilentlyContinue
        }
        foreach ($p in $cimProcs) {
            $exe = [string]$p.ExecutablePath
            $matchByName = ($p.Name -ieq 'Antigravity.exe')
            $matchByDir = ($normDir -and -not [string]::IsNullOrWhiteSpace($exe) -and $exe.StartsWith($normDir, [StringComparison]::OrdinalIgnoreCase))
            if (($matchByName -or $matchByDir) -and $seenIds.Add([int]$p.ProcessId)) {
                [void]$found.Add([pscustomobject]@{ Id = [int]$p.ProcessId; Name = [string]$p.Name; Path = $exe })
            }
        }
    } catch {
        foreach ($p in (Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)) {
            if ($seenIds.Add([int]$p.Id)) {
                [void]$found.Add([pscustomobject]@{ Id = [int]$p.Id; Name = $p.ProcessName; Path = '' })
            }
        }
    }
    $outArr = [object[]]$found.ToArray()
    return $outArr
}

function Get-InstallStatus([string]$TargetApp, [bool]$Russian = $true, [bool]$CheckRunning = $false) {
    try {
        $t = Test-AppTarget $TargetApp $true
        $s = Select-RegionBuild $t.Server
        $a = Get-FileSha256 $t.Asar
        $reg = if ($s -eq $script:RegionPatched) { 'патч установлен' } elseif ($s -eq $script:RegionOriginal) { 'оригинал' } else { 'неизвестный' }
        $ui = if ($a -eq $script:AsarRussian) { 'русский (актуальный)' } elseif ($a -in $script:AsarPrevRussian) { 'русский (прежняя сборка)' } elseif ($a -eq $script:AsarOriginal) { 'оригинал' } else { 'неизвестный' }
        $badgeText = if ($s -eq $script:RegionPatched -and $a -eq $script:AsarRussian) { 'Патч установлен · RU' }
                     elseif ($s -eq $script:RegionPatched -and $a -in $script:AsarPrevRussian) { 'Патч устарел · RU' }
                     elseif ($s -eq $script:RegionPatched) { 'Патч региона' }
                     elseif ($a -in $script:KnownRussianAsars) { 'Только RU · без патча' }
                     else { 'Оригинал' }
        $badgeTone = if ($s -eq $script:RegionPatched -and (-not $Russian -or $a -eq $script:AsarRussian)) { 'ok' }
                     elseif ($s -eq $script:RegionOriginal -and $a -eq $script:AsarOriginal) { 'neutral' }
                     else { 'warn' }
        $isRun = $false
        if ($CheckRunning -and (Get-Command Get-RunningAntigravityProcesses -ErrorAction SilentlyContinue)) {
            $isRun = (@(Get-RunningAntigravityProcesses $TargetApp)).Count -gt 0
        }
        return @{
            Ok        = $true
            Text      = "Найдено: Antigravity $($script:ExpectedVersion) ($reg, интерфейс: $ui)"
            Title     = "Antigravity $($script:ExpectedVersion)"
            Badge     = $badgeText
            BadgeTone = $badgeTone
            Running   = $isRun
        }
    } catch {
        return @{ Ok = $false; Text = $_.Exception.Message }
    }
}

$explicitPath = -not [string]::IsNullOrWhiteSpace($AppPath)
$detected = if ($explicitPath) { [pscustomobject]@{ Found = $true; Path = $AppPath } } else { Find-AntigravityLocation }
$targetDir = $detected.Path

if ($Action -ne 'gui') {
    switch ($Action) {
        'install' { Write-Output (Invoke-PatchInstall $targetDir ([bool]$WithRussian) $PSScriptRoot) }
        'restore' { Write-Output (Invoke-PatchRestore $targetDir ([bool]$WithRussian)) }
        'status'  {
            $st = Get-InstallStatus $targetDir ([bool]$WithRussian)
            Write-Output $st.Text
            if (-not $st.Ok) { exit 1 }
        }
    }
    return
}

if ($NoGui) { return }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$csSha = [Security.Cryptography.SHA256]::Create()
try {
    $csTag = ([BitConverter]::ToString($csSha.ComputeHash([Text.Encoding]::UTF8.GetBytes($glassCs))) -replace '-', '').Substring(0, 16).ToLowerInvariant()
} finally {
    $csSha.Dispose()
}
$glassCacheDir = Join-Path $env:LOCALAPPDATA 'Antigravity-RU-Patcher\cache'
$glassDllPath = Join-Path $glassCacheDir ("GlassEngine_" + $csTag + ".dll")
$glassLoaded = $false
if (Test-Path -LiteralPath $glassDllPath) {
    try {
        [void][Reflection.Assembly]::LoadFrom($glassDllPath)
        $glassLoaded = ($null -ne ('LiquidWaterManager' -as [Type]))
    } catch {
        $glassLoaded = $false
    }
}
if (-not $glassLoaded) {
    $refs = @('System.Drawing', 'System.Windows.Forms', 'PresentationCore', 'WindowsBase', 'PresentationFramework', 'System.Xaml')
    try {
        New-Item -ItemType Directory -Force -Path $glassCacheDir | Out-Null
        if (Test-Path -LiteralPath $glassDllPath) { Remove-Item -LiteralPath $glassDllPath -Force -ErrorAction SilentlyContinue }
        Add-Type -ReferencedAssemblies $refs -OutputAssembly $glassDllPath -TypeDefinition $glassCs
        [void][Reflection.Assembly]::LoadFrom($glassDllPath)
        $glassLoaded = ($null -ne ('LiquidWaterManager' -as [Type]))
    } catch {
        Add-Type -ReferencedAssemblies $refs -TypeDefinition $glassCs
    }
}

# Render refractive iOS 27 Liquid Glass scene and button textures over the OLED planet backdrop
$dpiScale = 1.25
try {
    $appliedDpi = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Control Panel\Desktop\WindowMetrics', 'AppliedDPI', $null)
    if ($null -eq $appliedDpi) {
        $appliedDpi = [Microsoft.Win32.Registry]::GetValue('HKEY_CURRENT_USER\Control Panel\Desktop', 'LogPixels', 96)
    }
    if ($null -ne $appliedDpi -and [int]$appliedDpi -ge 96) {
        $dpiScale = [Math]::Max(1.0, [Math]::Min(2.0, ([double][int]$appliedDpi) / 96.0))
    }
} catch {}
$renderScale = [Math]::Max(1.5, $dpiScale)

$W = 660; $H = 504
$wpTag = 'none'
$wpPath = Join-Path $PSScriptRoot 'oled-planet.jpg'
if (Test-Path -LiteralPath $wpPath -PathType Leaf) {
    $wpInfo = Get-Item -LiteralPath $wpPath
    $wpTag = ($wpInfo.Length.ToString() + '_' + $wpInfo.LastWriteTimeUtc.Ticks.ToString())
}
$texTag = ($csTag + '_' + $wpTag + '_' + $W + 'x' + $H + '_' + ([int][Math]::Round($renderScale * 100)).ToString())
$texCachePath = Join-Path $glassCacheDir ("TexCache_" + $script:ExpectedVersion + "_" + $texTag + ".bin")
$tex = [LiquidGlassRenderer]::LoadOrRenderAllGuiTextures($W, $H, $renderScale, $PSScriptRoot, $texCachePath)
[LiquidGlassRenderer]::PruneStaleCacheAsync($glassCacheDir, $csTag)
$sceneBmp          = $tex[0]
$resultCardBmp     = $tex[1]
$btnPriNorm        = $tex[2][0];  $btnPriHov         = $tex[2][1];  $btnPriPress       = $tex[2][2]
$btnSecNorm        = $tex[3][0];  $btnSecHov         = $tex[3][1];  $btnSecPress       = $tex[3][2]
$btnMiniNorm       = $tex[4][0];  $btnMiniHov        = $tex[4][1];  $btnMiniPress      = $tex[4][2]
$btnConflictsNorm  = $tex[5][0];  $btnConflictsHov   = $tex[5][1];  $btnConflictsPress = $tex[5][2]
$btnCloseNorm      = $tex[6][0];  $btnCloseHov       = $tex[6][1];  $btnClosePress     = $tex[6][2]
$btnVpnTgNorm      = $tex[7][0];  $btnVpnTgHov       = $tex[7][1];  $btnVpnTgPress     = $tex[7][2]
$btnVpnWebNorm     = $tex[8][0];  $btnVpnWebHov      = $tex[8][1];  $btnVpnWebPress    = $tex[8][2]
$btnResultOkNorm   = $tex[9][0];  $btnResultOkHov    = $tex[9][1];  $btnResultOkPress  = $tex[9][2]
$btnResultYesNorm  = $tex[10][0]; $btnResultYesHov   = $tex[10][1]; $btnResultYesPress = $tex[10][2]
$btnResultNoNorm   = $tex[11][0]; $btnResultNoHov    = $tex[11][1]; $btnResultNoPress  = $tex[11][2]
$btnResultClsNorm  = $tex[12][0]; $btnResultClsHov   = $tex[12][1]; $btnResultClsPress = $tex[12][2]

$subHintText = if ($WithRussian) { 'Патч и русский язык' } else { 'Патч региона' }
$winTitle = "Antigravity $($script:ExpectedVersion) — Liquid Glass"

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="$winTitle"
        Width="$W" Height="$H"
        WindowStartupLocation="CenterScreen"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        ResizeMode="NoResize"
        TextOptions.TextFormattingMode="Display"
        TextOptions.TextRenderingMode="ClearType"
        RenderOptions.EdgeMode="Unspecified"
        FontFamily="Segoe UI">
    <Window.Resources>
        <ControlTemplate x:Key="GlassButtonTemplate" TargetType="Button">
            <Grid x:Name="BtnRoot" Background="Transparent" ClipToBounds="True">
                <Image x:Name="ImgNorm" Stretch="Fill" Source="{Binding Tag.Normal, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgHov" Stretch="Fill" Opacity="0" IsHitTestVisible="False" Source="{Binding Tag.Hover, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgPress" Stretch="Fill" Opacity="0" IsHitTestVisible="False" Source="{Binding Tag.Pressed, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgWater" Stretch="Fill" Visibility="Collapsed" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="LowQuality"/>
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True"/>
            </Grid>
            <ControlTemplate.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Setter TargetName="ImgHov" Property="Opacity" Value="1"/>
                </Trigger>
                <Trigger Property="IsPressed" Value="True">
                    <Setter TargetName="ImgPress" Property="Opacity" Value="1"/>
                </Trigger>
                <Trigger Property="IsEnabled" Value="False">
                    <Setter TargetName="BtnRoot" Property="Opacity" Value="0.55"/>
                </Trigger>
            </ControlTemplate.Triggers>
        </ControlTemplate>
    </Window.Resources>
    <Grid x:Name="DragSurface" Width="$W" Height="$H" Background="Transparent" UseLayoutRounding="True" SnapsToDevicePixels="True">
        <Grid x:Name="WinGlassShell" Opacity="0" RenderTransformOrigin="0.5,0.5">
        <Image x:Name="SceneImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
        <Border Margin="18" CornerRadius="30" Background="Transparent">
            <Grid>
                <Grid Margin="28,24,28,18">
                    <!-- Clean Header -->
                    <Grid VerticalAlignment="Top" Height="50">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" VerticalAlignment="Center">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <TextBlock Text="Antigravity" Foreground="#FFFFFFFF" FontSize="23" FontWeight="SemiBold"/>
                                <Border CornerRadius="7" Background="#1FFFFFFF" BorderBrush="#2EFFFFFF" BorderThickness="1"
                                        Padding="7,2" Margin="9,4,0,0" VerticalAlignment="Center">
                                    <TextBlock Text="$($script:ExpectedVersion)" Foreground="#CCEAF6FF" FontSize="11" FontWeight="SemiBold"/>
                                </Border>
                            </StackPanel>
                            <TextBlock Text="$subHintText" Foreground="#A6DCEBFF" FontSize="12.5" Margin="0,2,0,0"/>
                        </StackPanel>
                        <Button Grid.Column="1" Width="346" Height="34" Margin="0,0,8,0" VerticalAlignment="Center" Cursor="Hand"
                                x:Name="ConflictsBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                ToolTip="Поиск и удаление следов прошлых установленных патчеров на Antigravity">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="11" Height="11" Margin="0,1,6,0" VerticalAlignment="Center"
                                      Stroke="#D8ECFF" StrokeThickness="1.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                      Stretch="Uniform" Data="M 4.6,1.2 A 3.4,3.4 0 1 1 4.59,1.2 M 7.2,7.2 L 10.2,10.2"/>
                                <TextBlock x:Name="ConflictsLabel" Text="Поиск прошлых установленных патчеров на Antigravity" Foreground="#F0F7FF" FontSize="10.8" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Grid.Column="2" Width="34" Height="34" VerticalAlignment="Center" Cursor="Hand"
                                x:Name="CloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#E6F2FF" StrokeThickness="1.6"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                    </Grid>

                    <!-- Path Capsule -->
                    <Grid VerticalAlignment="Top" Margin="0,70,0,0" Height="64">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="16,0,12,0">
                            <TextBlock Text="Папка Antigravity" Foreground="#8FD6E6FF" FontSize="11.5" FontWeight="SemiBold"/>
                            <TextBox x:Name="PathBox" Background="Transparent" BorderThickness="0"
                                     Foreground="#F5FFFFFF" CaretBrush="#5AC8FA" FontSize="13"
                                     Padding="0,3,0,2" VerticalContentAlignment="Center"/>
                        </StackPanel>
                        <Button Grid.Column="1" Width="108" Height="36" Margin="0,0,12,0" VerticalAlignment="Center" Cursor="Hand"
                                x:Name="BrowseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="13" Height="11" Margin="0,1,6,0" VerticalAlignment="Center"
                                      Stroke="#D8ECFF" StrokeThickness="1.35" StrokeLineJoin="Round" Stretch="Uniform"
                                      Data="M 1,2.5 C 1,1.7 1.7,1 2.5,1 L 5.2,1 L 6.7,2.6 L 11.5,2.6 C 12.3,2.6 13,3.3 13,4.1 L 13,9.5 C 13,10.3 12.3,11 11.5,11 L 2.5,11 C 1.7,11 1,10.3 1,9.5 Z"/>
                                <TextBlock Text="Изменить" Foreground="#F5FFFFFF" FontSize="12.5" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </Grid>

                    <!-- Action Pills -->
                    <Grid VerticalAlignment="Top" Margin="0,150,0,0" Height="52">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="14"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Button Grid.Column="0" Height="52" Cursor="Hand"
                                x:Name="InstallBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="14" Height="14" Margin="0,0,8,0" VerticalAlignment="Center"
                                      Stroke="#FFFFFFFF" StrokeThickness="1.7" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Stretch="Uniform" Data="M 7,1.5 L 7,9.5 M 3.5,6.5 L 7,10 L 10.5,6.5 M 2,12.5 L 12,12.5"/>
                                <TextBlock x:Name="InstallLabel" Text="Установить" Foreground="#FFFFFFFF" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Grid.Column="2" Height="52" Cursor="Hand"
                                x:Name="RestoreBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="14" Height="14" Margin="0,0,8,0" VerticalAlignment="Center"
                                      Stroke="#E0ECFF" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Stretch="Uniform" Data="M 2.5,5.5 L 2.5,2 L 6,2 M 2.5,3.8 A 5.2,5.2 0 1 1 2.2,9.2"/>
                                <TextBlock x:Name="RestoreLabel" Text="Восстановить" Foreground="#EBFFFFFF" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </Grid>

                    <!-- Status Glass Card -->
                    <Grid VerticalAlignment="Top" Margin="0,218,0,0" Height="76">
                        <StackPanel Margin="16,0,16,0" VerticalAlignment="Center">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Ellipse x:Name="StatusDot" Width="8" Height="8" SnapsToDevicePixels="False"
                                         Fill="#30D158" VerticalAlignment="Center">
                                    <Ellipse.Effect>
                                        <DropShadowEffect x:Name="StatusDotGlow" Color="#30D158" BlurRadius="8" ShadowDepth="0" Opacity="0.85"/>
                                    </Ellipse.Effect>
                                </Ellipse>
                                <TextBlock x:Name="StatusText" Foreground="#FFFFFFFF" FontSize="13.5" FontWeight="SemiBold"
                                           Margin="10,0,0,0" VerticalAlignment="Center" Text="Antigravity $($script:ExpectedVersion)"/>
                                <Border x:Name="StatusBadge" CornerRadius="9" Padding="8,2" Margin="10,0,0,0"
                                        Background="#2630D158" BorderBrush="#5530D158" BorderThickness="1"
                                        Visibility="Collapsed" VerticalAlignment="Center">
                                    <TextBlock x:Name="StatusBadgeText" FontSize="11" FontWeight="SemiBold" Foreground="#86F4A3"/>
                                </Border>
                            </StackPanel>
                            <TextBlock x:Name="StatusSubText" Margin="18,4,0,0" FontSize="12" Foreground="#9ED8E8FF"
                                       TextWrapping="Wrap" TextTrimming="CharacterEllipsis" MaxHeight="34"
                                       ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}"
                                       Text="Проверка состояния Antigravity…"/>
                        </StackPanel>
                        <ProgressBar x:Name="BusyBar" Height="3.5" Margin="16,0,16,7" VerticalAlignment="Bottom"
                                     IsIndeterminate="True" Visibility="Collapsed"
                                     Foreground="#5AC8FA" Background="#33FFFFFF" BorderThickness="0"/>
                    </Grid>

                    <!-- Compact VPN Capsule -->
                    <Grid VerticalAlignment="Top" Margin="0,308,0,0" Height="58">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" Margin="16,0,10,0" VerticalAlignment="Center">
                            <TextBlock Text="Рекомендованный VPN для Antigravity"
                                       Foreground="#F2FFFFFF" FontSize="12.5" FontWeight="SemiBold"/>
                            <TextBlock Text="Стабильный доступ для работы"
                                       Foreground="#8CD6E6FF" FontSize="11" Margin="0,1,0,0"/>
                        </StackPanel>
                        <StackPanel Grid.Column="1" Orientation="Horizontal" Margin="0,0,12,0" VerticalAlignment="Center">
                            <Button Width="134" Height="34" Cursor="Hand"
                                    x:Name="VpnTgBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                    ToolTip="https://t.me/Geodema_bot?start=p_aa8d022b">
                                <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                    <Path Width="12" Height="11" Margin="0,0,6,0" VerticalAlignment="Center" Fill="#B8E4FF" Stretch="Uniform"
                                          Data="M 11.8,0.8 L 0.6,5.1 C -0.1,5.4 -0.1,5.9 0.5,6.1 L 3.3,7 L 9.9,2.8 C 10.2,2.6 10.5,2.7 10.3,2.9 L 4.9,7.8 L 4.7,10.7 C 5.0,10.7 5.2,10.5 5.4,10.3 L 6.9,8.8 L 9.9,11 C 10.4,11.3 10.8,11.1 10.9,10.5 L 12.6,1.6 C 12.8,0.9 12.3,0.6 11.8,0.8 Z"/>
                                    <TextBlock Text="Telegram ↗" Foreground="#F5FFFFFF" FontSize="12" FontWeight="SemiBold" VerticalAlignment="Center"/>
                                </StackPanel>
                            </Button>
                            <Button Width="108" Height="34" Margin="8,0,0,0" Cursor="Hand"
                                    x:Name="VpnWebBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                    ToolTip="https://magnit.help/paa8d022b">
                                <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                    <Canvas Width="12" Height="12" Margin="0,0,6,0" VerticalAlignment="Center">
                                        <Ellipse Width="11" Height="11" Canvas.Left="0.5" Canvas.Top="0.5" Stroke="#C2EAFF" StrokeThickness="1.2"/>
                                        <Ellipse Width="5" Height="11" Canvas.Left="3.5" Canvas.Top="0.5" Stroke="#C2EAFF" StrokeThickness="1.05"/>
                                        <Line X1="0.8" Y1="6" X2="11.2" Y2="6" Stroke="#C2EAFF" StrokeThickness="1.1"/>
                                    </Canvas>
                                    <TextBlock Text="Сайт ↗" Foreground="#F5FFFFFF" FontSize="12" FontWeight="SemiBold" VerticalAlignment="Center"/>
                                </StackPanel>
                            </Button>
                        </StackPanel>
                    </Grid>

                    <!-- Subtle bottom hint -->
                    <TextBlock VerticalAlignment="Bottom" HorizontalAlignment="Center" Margin="0,0,0,4"
                               Foreground="#BFE4F7FF" FontSize="11.5"
                               Text="Резервная копия оригиналов сохраняется автоматически"/>
                </Grid>

                <!-- Auto-detection failure prompt menu -->
                <Border x:Name="NotFoundOverlay" Visibility="Collapsed" CornerRadius="30"
                        Background="#D6040814" BorderBrush="#66FFFFFF" BorderThickness="1">
                    <Grid x:Name="NotFoundCardShell" Margin="28,24,28,18">
                        <Button Width="34" Height="34" Margin="0,8,0,0" HorizontalAlignment="Right" VerticalAlignment="Top" Cursor="Hand"
                                x:Name="ModalCloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#E6F2FF" StrokeThickness="1.6"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="460" Margin="10,6,10,6">
                            <Border Width="50" Height="50" CornerRadius="16" HorizontalAlignment="Center"
                                    BorderThickness="1" BorderBrush="#99FFFFFF" Margin="0,0,0,16">
                                <Border.Background>
                                    <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                                        <GradientStop Color="#E6FF9F0A" Offset="0"/>
                                        <GradientStop Color="#E6FF5E3A" Offset="1"/>
                                    </LinearGradientBrush>
                                </Border.Background>
                                <TextBlock Text="!" Foreground="#FFFFFFFF" FontSize="24" FontWeight="Bold"
                                           HorizontalAlignment="Center" VerticalAlignment="Center"/>
                            </Border>
                            <TextBlock Text="Расположение Antigravity не найдено" Foreground="#FFFFFFFF"
                                       FontSize="19" FontWeight="SemiBold" HorizontalAlignment="Center"
                                       TextAlignment="Center"/>
                            <TextBlock Text="Автоматически определить путь к Antigravity при запуске не удалось. Выберите папку установки вручную (где находится файл Antigravity.exe)."
                                       Foreground="#D6ECFF" FontSize="13" TextWrapping="Wrap" TextAlignment="Center"
                                       Margin="0,10,0,0"/>
                            <TextBlock x:Name="ModalHintText" Visibility="Collapsed"
                                       Foreground="#FFD60A" FontSize="12" TextWrapping="Wrap" TextAlignment="Center"
                                       Margin="0,12,0,0"/>
                            <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,22,0,0">
                                <Button Width="208" Height="44" Cursor="Hand"
                                        x:Name="ModalBrowseBtn" Template="{StaticResource GlassButtonTemplate}"
                                        FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                    <TextBlock Text="Выбрать папку" Foreground="#FFFFFFFF" FontSize="14" FontWeight="SemiBold"/>
                                </Button>
                                <Button Width="160" Height="44" Margin="12,0,0,0" Cursor="Hand"
                                        x:Name="ModalManualBtn" Template="{StaticResource GlassButtonTemplate}"
                                        FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                    <TextBlock Text="Указать вручную" Foreground="#EBF4FF" FontSize="13.5" FontWeight="SemiBold"/>
                                </Button>
                            </StackPanel>
                        </StackPanel>
                    </Grid>
                </Border>

                <!-- iOS 27 Liquid Glass result & confirmation modal -->
                <Grid x:Name="ResultOverlay" Visibility="Collapsed">
                    <Border CornerRadius="30" Background="#B202050D"/>
                    <Grid x:Name="ResultCardShell" Width="480" Height="276" HorizontalAlignment="Center" VerticalAlignment="Center">
                        <Image x:Name="ResultCardImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
                        <Button Width="32" Height="32" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,16,16,0" Cursor="Hand"
                                x:Name="ResultCloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#E6F2FF" StrokeThickness="1.6"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="420" Margin="28,16,28,70">
                            <Border x:Name="ResultIconBadge" Width="50" Height="50" CornerRadius="16" HorizontalAlignment="Center"
                                    BorderThickness="1" BorderBrush="#99FFFFFF" Margin="0,0,0,12">
                                <Border.Background>
                                    <LinearGradientBrush x:Name="ResultBadgeBrush" StartPoint="0,0" EndPoint="1,1">
                                        <GradientStop Color="#E634C759" Offset="0"/>
                                        <GradientStop Color="#E600C7BE" Offset="1"/>
                                    </LinearGradientBrush>
                                </Border.Background>
                                <TextBlock x:Name="ResultIconGlyph" Text="✓" Foreground="#FFFFFFFF" FontSize="23" FontWeight="Bold"
                                           HorizontalAlignment="Center" VerticalAlignment="Center"/>
                            </Border>
                            <TextBlock x:Name="ResultTitleText" Text="Готово" Foreground="#FFFFFFFF"
                                       FontSize="19" FontWeight="SemiBold" HorizontalAlignment="Center"
                                       TextAlignment="Center"/>
                            <TextBlock x:Name="ResultMessageText" Text=""
                                       Foreground="#DCF0FF" FontSize="13" LineHeight="18.5" TextWrapping="Wrap" TextAlignment="Center"
                                       MaxHeight="84" TextTrimming="CharacterEllipsis"
                                       Margin="0,8,0,0"/>
                        </StackPanel>
                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Bottom" Margin="0,0,0,22">
                            <Button Width="208" Height="44" Cursor="Hand"
                                    x:Name="ResultOkBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock Text="ОК" Foreground="#FFFFFFFF" FontSize="14.5" FontWeight="SemiBold"/>
                            </Button>
                            <Button Width="208" Height="44" Cursor="Hand" Visibility="Collapsed"
                                    x:Name="ResultYesBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock x:Name="ResultYesText" Text="Открыть и удалить" Foreground="#FFFFFFFF" FontSize="14" FontWeight="SemiBold"/>
                            </Button>
                            <Button Width="160" Height="44" Margin="12,0,0,0" Cursor="Hand" Visibility="Collapsed"
                                    x:Name="ResultNoBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock x:Name="ResultNoText" Text="Позже" Foreground="#EBF4FF" FontSize="14" FontWeight="SemiBold"/>
                            </Button>
                        </StackPanel>
                    </Grid>
                </Grid>
            </Grid>
        </Border>
        </Grid>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$win = [Windows.Markup.XamlReader]::Load($reader)

$SceneImg = $win.FindName('SceneImg'); $SceneImg.Source = $sceneBmp
$DragSurface = $win.FindName('DragSurface')
$WinGlassShell = $win.FindName('WinGlassShell')
$ConflictsBtn = $win.FindName('ConflictsBtn')
$CloseBtn = $win.FindName('CloseBtn')
$BrowseBtn = $win.FindName('BrowseBtn')
$InstallBtn = $win.FindName('InstallBtn')
$RestoreBtn = $win.FindName('RestoreBtn')
$PathBox = $win.FindName('PathBox'); $PathBox.Text = $targetDir
$StatusDot = $win.FindName('StatusDot')
$StatusDotGlow = $win.FindName('StatusDotGlow')
$StatusText = $win.FindName('StatusText')
$StatusBadge = $win.FindName('StatusBadge')
$StatusBadgeText = $win.FindName('StatusBadgeText')
$StatusSubText = $win.FindName('StatusSubText')
$BusyBar = $win.FindName('BusyBar')
$NotFoundOverlay = $win.FindName('NotFoundOverlay')
$NotFoundCardShell = $win.FindName('NotFoundCardShell')
$ModalCloseBtn = $win.FindName('ModalCloseBtn')
$ModalBrowseBtn = $win.FindName('ModalBrowseBtn')
$ModalManualBtn = $win.FindName('ModalManualBtn')
$ModalHintText = $win.FindName('ModalHintText')
$VpnTgBtn = $win.FindName('VpnTgBtn')
$VpnWebBtn = $win.FindName('VpnWebBtn')
$ResultOverlay = $win.FindName('ResultOverlay')
$ResultCardShell = $win.FindName('ResultCardShell')
$ResultCardImg = $win.FindName('ResultCardImg'); $ResultCardImg.Source = $resultCardBmp
$ResultCloseBtn = $win.FindName('ResultCloseBtn')
$ResultIconBadge = $win.FindName('ResultIconBadge')
$ResultIconGlyph = $win.FindName('ResultIconGlyph')
$ResultTitleText = $win.FindName('ResultTitleText')
$ResultMessageText = $win.FindName('ResultMessageText')
$ResultOkBtn = $win.FindName('ResultOkBtn')
$ResultYesBtn = $win.FindName('ResultYesBtn')
$ResultNoBtn = $win.FindName('ResultNoBtn')
$ResultYesText = $win.FindName('ResultYesText')
$ResultNoText = $win.FindName('ResultNoText')

$CloseBtn.Tag       = [pscustomobject]@{ Normal = $btnCloseNorm; Hover = $btnCloseHov; Pressed = $btnClosePress }
$ModalCloseBtn.Tag  = [pscustomobject]@{ Normal = $btnCloseNorm; Hover = $btnCloseHov; Pressed = $btnClosePress }
$ConflictsBtn.Tag   = [pscustomobject]@{ Normal = $btnConflictsNorm; Hover = $btnConflictsHov; Pressed = $btnConflictsPress }
$BrowseBtn.Tag      = [pscustomobject]@{ Normal = $btnMiniNorm;  Hover = $btnMiniHov;  Pressed = $btnMiniPress }
$InstallBtn.Tag     = [pscustomobject]@{ Normal = $btnPriNorm;   Hover = $btnPriHov;   Pressed = $btnPriPress }
$RestoreBtn.Tag     = [pscustomobject]@{ Normal = $btnSecNorm;   Hover = $btnSecHov;   Pressed = $btnSecPress }
$ModalBrowseBtn.Tag = [pscustomobject]@{ Normal = $btnResultYesNorm; Hover = $btnResultYesHov; Pressed = $btnResultYesPress }
$ModalManualBtn.Tag = [pscustomobject]@{ Normal = $btnResultNoNorm;  Hover = $btnResultNoHov;  Pressed = $btnResultNoPress }
$VpnTgBtn.Tag       = [pscustomobject]@{ Normal = $btnVpnTgNorm; Hover = $btnVpnTgHov; Pressed = $btnVpnTgPress }
$VpnWebBtn.Tag      = [pscustomobject]@{ Normal = $btnVpnWebNorm; Hover = $btnVpnWebHov; Pressed = $btnVpnWebPress }
$ResultCloseBtn.Tag = [pscustomobject]@{ Normal = $btnResultClsNorm; Hover = $btnResultClsHov; Pressed = $btnResultClsPress }
$ResultOkBtn.Tag    = [pscustomobject]@{ Normal = $btnResultOkNorm;  Hover = $btnResultOkHov;  Pressed = $btnResultOkPress }
$ResultYesBtn.Tag   = [pscustomobject]@{ Normal = $btnResultYesNorm; Hover = $btnResultYesHov; Pressed = $btnResultYesPress }
$ResultNoBtn.Tag    = [pscustomobject]@{ Normal = $btnResultNoNorm;  Hover = $btnResultNoHov;  Pressed = $btnResultNoPress }

foreach ($glassBtn in @(
    $CloseBtn, $ConflictsBtn, $BrowseBtn, $InstallBtn, $RestoreBtn,
    $VpnTgBtn, $VpnWebBtn, $ModalCloseBtn, $ModalBrowseBtn, $ModalManualBtn,
    $ResultCloseBtn, $ResultOkBtn, $ResultYesBtn, $ResultNoBtn
)) {
    [LiquidWaterManager]::Attach($glassBtn, $glassBtn.Tag.Normal, $glassBtn.Tag.Hover, $glassBtn.Tag.Pressed)
}

$script:ResultOnYes = $null
$script:RefreshAfterModal = $false
function Hide-ResultModal {
    $script:ResultOnYes = $null
    $needRefresh = $script:RefreshAfterModal
    $script:RefreshAfterModal = $false
    [LiquidWaterManager]::AnimateModalClose($ResultOverlay, $null)
    if ($needRefresh -and $null -eq $script:Worker) {
        Start-LiveStatusCheck
    }
}
function Show-ResultModal([string]$Title, [string]$Message, [bool]$IsError = $false, [scriptblock]$OnYes = $null, [string]$YesText = 'Открыть и удалить', [string]$NoText = 'Позже') {
    $ResultTitleText.Text = $Title
    $ResultMessageText.Text = $Message
    $ResultIconGlyph.Text = if ($IsError) { '!' } else { '✓' }

    $badgeBrush = New-Object System.Windows.Media.LinearGradientBrush
    $badgeBrush.StartPoint = New-Object System.Windows.Point 0, 0
    $badgeBrush.EndPoint = New-Object System.Windows.Point 1, 1
    if ($IsError) {
        $badgeBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(230, 255, 159, 10)), 0.0))
        $badgeBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(230, 255, 69, 58)), 1.0))
    } else {
        $badgeBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(230, 52, 199, 89)), 0.0))
        $badgeBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(230, 0, 199, 190)), 1.0))
    }
    $badgeBrush.Freeze()
    $ResultIconBadge.Background = $badgeBrush

    $script:ResultOnYes = $OnYes
    if ($null -ne $OnYes) {
        $ResultOkBtn.Visibility = 'Collapsed'
        $ResultYesBtn.Visibility = 'Visible'
        $ResultNoBtn.Visibility = 'Visible'
        $ResultYesText.Text = $YesText
        $ResultNoText.Text = $NoText
    } else {
        $ResultOkBtn.Visibility = 'Visible'
        $ResultYesBtn.Visibility = 'Collapsed'
        $ResultNoBtn.Visibility = 'Collapsed'
    }
    [LiquidWaterManager]::AnimateModalOpen($ResultOverlay, $ResultCardShell)
}

$ResultCloseBtn.Add_Click({ Hide-ResultModal })
$ResultOkBtn.Add_Click({ Hide-ResultModal })
$ResultNoBtn.Add_Click({ Hide-ResultModal })
$ResultYesBtn.Add_Click({
    $cb = $script:ResultOnYes
    Hide-ResultModal
    if ($null -ne $cb) { & $cb }
})
$win.Add_PreviewKeyDown({
    param($s, $e)
    if ($ResultOverlay.Visibility -eq 'Visible') {
        if ($e.Key -eq [System.Windows.Input.Key]::Escape) {
            Hide-ResultModal
            $e.Handled = $true
        } elseif ($e.Key -eq [System.Windows.Input.Key]::Enter -and $null -eq $script:ResultOnYes) {
            Hide-ResultModal
            $e.Handled = $true
        }
    }
})

$VpnTgBtn.Add_Click({
    try { Start-Process 'https://t.me/Geodema_bot?start=p_aa8d022b' } catch {}
})
$VpnWebBtn.Add_Click({
    try { Start-Process 'https://magnit.help/paa8d022b' } catch {}
})

function Test-InteractiveAncestor($node) {
    $cur = $node
    while ($null -ne $cur) {
        if ($cur -is [System.Windows.Controls.Primitives.ButtonBase] -or
            $cur -is [System.Windows.Controls.Primitives.TextBoxBase]) {
            return $true
        }
        if ($cur -is [System.Windows.Media.Visual] -or $cur -is [System.Windows.Media.Media3D.Visual3D]) {
            $cur = [System.Windows.Media.VisualTreeHelper]::GetParent($cur)
        } elseif ($cur -is [System.Windows.DependencyObject]) {
            $cur = [System.Windows.LogicalTreeHelper]::GetParent($cur)
        } else {
            break
        }
    }
    return $false
}

$DragSurface.Add_MouseLeftButtonDown({
    if ($_.Handled -or
        $_.ChangedButton -ne [System.Windows.Input.MouseButton]::Left -or
        $_.ButtonState -ne [System.Windows.Input.MouseButtonState]::Pressed) {
        return
    }
    if (Test-InteractiveAncestor $_.OriginalSource) { return }
    try { $win.DragMove() } catch {}
})
$CloseBtn.Add_Click({
    if ($null -ne $script:Worker) { return }
    [LiquidWaterManager]::AnimateWindowClose($WinGlassShell, $win)
})
$win.Add_Closing({
    param($s, $e)
    if ($null -ne $script:Worker) {
        $e.Cancel = $true
        return
    }
    foreach ($t in @($script:StatusTimer, $script:ConflictTimer, $script:Timer)) {
        if ($null -ne $t) { try { $t.Stop() } catch {} }
    }
})

$script:BrushConv = New-Object System.Windows.Media.BrushConverter
function Set-StatusView([string]$DotHex, [string]$Title, [string]$SubText, [string]$Badge = '', [string]$BadgeTone = 'ok', [bool]$WarnSub = $false) {
    $StatusDot.Fill = $script:BrushConv.ConvertFromString($DotHex)
    if ($null -ne $StatusDotGlow) {
        $StatusDotGlow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString($DotHex)
    }
    $StatusText.Text = $Title
    $StatusSubText.Text = $SubText
    $StatusSubText.Foreground = $script:BrushConv.ConvertFromString($(if ($WarnSub) { '#FFD479' } else { '#9ED8E8FF' }))
    if ([string]::IsNullOrWhiteSpace($Badge)) {
        $StatusBadge.Visibility = 'Collapsed'
    } else {
        switch ($BadgeTone) {
            'neutral' {
                $StatusBadge.Background = $script:BrushConv.ConvertFromString('#22FFFFFF')
                $StatusBadge.BorderBrush = $script:BrushConv.ConvertFromString('#40FFFFFF')
                $StatusBadgeText.Foreground = $script:BrushConv.ConvertFromString('#D8ECFF')
            }
            'warn' {
                $StatusBadge.Background = $script:BrushConv.ConvertFromString('#2EFF9F0A')
                $StatusBadge.BorderBrush = $script:BrushConv.ConvertFromString('#66FF9F0A')
                $StatusBadgeText.Foreground = $script:BrushConv.ConvertFromString('#FFD479')
            }
            default {
                $StatusBadge.Background = $script:BrushConv.ConvertFromString('#2630D158')
                $StatusBadge.BorderBrush = $script:BrushConv.ConvertFromString('#5530D158')
                $StatusBadgeText.Foreground = $script:BrushConv.ConvertFromString('#86F4A3')
            }
        }
        $StatusBadgeText.Text = $Badge
        $StatusBadge.Visibility = 'Visible'
    }
}

$script:LastStatusTicks = [Environment]::TickCount
function Apply-StatusResult($st) {
    $script:LastStatusTicks = [Environment]::TickCount
    if ($st.Ok) {
        $isRun = if ($null -ne $st.Running) { [bool]$st.Running } else { (@(Get-RunningAntigravityProcesses $PathBox.Text.Trim())).Count -gt 0 }
        $dotHex = if ($isRun) { '#FF9F0A' } elseif ($st.BadgeTone -eq 'ok') { '#30D158' } else { '#64D2FF' }
        $subMsg = if ($isRun) { 'Antigravity сейчас запущен — закройте перед изменением' } else { 'Закройте Antigravity перед внесением изменений' }
        $titleText = if (-not [string]::IsNullOrWhiteSpace($st.Title)) { $st.Title } else { $st.Text }
        Set-StatusView $dotHex $titleText $subMsg ([string]$st.Badge) ([string]$st.BadgeTone) $isRun
    } else {
        Set-StatusView '#FF9F0A' 'Требуется внимание' $st.Text '' 'warn' $false
    }
}
function Update-LiveStatus {
    Apply-StatusResult (Get-InstallStatus $PathBox.Text.Trim() ([bool]$WithRussian) $true)
}
$script:StatusWorker = $null
$script:PendingStatusRefresh = $false
$script:StatusTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:StatusTimer.Interval = [TimeSpan]::FromMilliseconds(60)
$script:StatusTimer.Add_Tick({
    if ($null -eq $script:StatusWorker -or -not $script:StatusWorker.Handle.IsCompleted) { return }
    $script:StatusTimer.Stop()
    $sw = $script:StatusWorker
    $script:StatusWorker = $null
    try {
        $out = $sw.Ps.EndInvoke($sw.Handle)
        $res = $out | Select-Object -Last 1
        if ($null -eq $script:Worker -and $null -ne $res) { Apply-StatusResult $res }
    } catch {} finally {
        $sw.Ps.Dispose()
        $sw.Pool.Close()
        $sw.Pool.Dispose()
    }
    if ($script:PendingStatusRefresh -and $null -eq $script:Worker) {
        $script:PendingStatusRefresh = $false
        Start-LiveStatusCheck
    }
})
$script:StatusHelperScript = @(
    (Get-Item Function:\Get-FileSha256).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Select-RegionBuild).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Test-AppTarget).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Get-RunningAntigravityProcesses).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Get-InstallStatus).ScriptBlock.Ast.Extent.Text
) -join "`r`n"

function Start-LiveStatusCheck {
    if ($null -ne $script:Worker) { return }
    if ($null -ne $script:StatusWorker) {
        $script:PendingStatusRefresh = $true
        return
    }
    $curPath = $PathBox.Text.Trim()
    try {
        $pool = [RunspaceFactory]::CreateRunspacePool(1, 1)
        $pool.Open()
        $ps = [PowerShell]::Create()
        $ps.RunspacePool = $pool
        [void]$ps.AddScript({
            param($helperCode, $expVer, $regBuilds, $regOrig, $regPatch, $asarOrig, $asarRu, $asarPrevRu, $appDir, $ruMode, $knownRu)
            $ErrorActionPreference = 'Stop'
            $script:ExpectedVersion = $expVer
            $script:RegionBuilds = $regBuilds
            $script:RegionOriginal = $regOrig
            $script:RegionPatched = $regPatch
            $script:AsarOriginal = $asarOrig
            $script:AsarRussian = $asarRu
            $script:AsarPrevRussian = $asarPrevRu
            $script:KnownRussianAsars = $knownRu
            . ([scriptblock]::Create($helperCode))
            return (Get-InstallStatus $appDir ([bool]$ruMode) $true)
        }).AddArgument($script:StatusHelperScript).AddArgument($script:ExpectedVersion).AddArgument($script:RegionBuilds).AddArgument($script:RegionOriginal).AddArgument($script:RegionPatched).AddArgument($script:AsarOriginal).AddArgument($script:AsarRussian).AddArgument($script:AsarPrevRussian).AddArgument($curPath).AddArgument([bool]$WithRussian).AddArgument($script:KnownRussianAsars)
        $handle = $ps.BeginInvoke()
        $script:StatusWorker = @{ Ps = $ps; Pool = $pool; Handle = $handle }
        $script:StatusTimer.Start()
    } catch {
        Update-LiveStatus
    }
}
Set-StatusView '#64D2FF' "Antigravity $($script:ExpectedVersion)" 'Проверка состояния Antigravity…' '' 'neutral' $false
$PathBox.Add_LostFocus({ if ($null -eq $script:Worker) { Start-LiveStatusCheck } })
$win.Add_Activated({
    if ($null -eq $script:Worker -and $ResultOverlay.Visibility -ne 'Visible' -and $NotFoundOverlay.Visibility -ne 'Visible') {
        if (([Environment]::TickCount - $script:LastStatusTicks) -gt 10000) {
            Start-LiveStatusCheck
        }
    }
})

function Select-AntigravityFolder {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Выберите папку с установленным Antigravity (где находится Antigravity.exe)'
    $dlg.ShowNewFolderButton = $false
    $cur = $PathBox.Text.Trim()
    if (-not [string]::IsNullOrWhiteSpace($cur) -and (Test-Path -LiteralPath $cur)) {
        $dlg.SelectedPath = $cur
    } else {
        $progDir = Join-Path $env:LOCALAPPDATA 'Programs'
        if (Test-Path -LiteralPath $progDir) { $dlg.SelectedPath = $progDir }
    }
    $owner = New-Object Win32WindowOwner((New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle)
    $result = $dlg.ShowDialog($owner)
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        $picked = $dlg.SelectedPath
        $normalized = Resolve-AntigravityDirCandidate $picked
        if (-not [string]::IsNullOrWhiteSpace($normalized)) { $picked = $normalized }
        $PathBox.Text = $picked
        Set-StatusView '#64D2FF' "Antigravity $($script:ExpectedVersion)" 'Проверка состояния Antigravity…' '' 'neutral' $false
        Start-LiveStatusCheck
        return $picked
    }
    return $null
}

$BrowseBtn.Add_Click({
    if (-not $BrowseBtn.IsEnabled) { return }
    [void](Select-AntigravityFolder)
})

function Open-ConflictsDialog([bool]$AutoSelect = $false, [bool]$ElevateIfPossible = $false) {
    $conflicts = Join-Path $PSScriptRoot 'Conflicts.ps1'
    if (!(Test-Path -LiteralPath $conflicts)) {
        Show-ResultModal 'Проверка недоступна' 'Файл проверки старых модов (Conflicts.ps1) не найден.' $true
        return
    }
    $curPath = $PathBox.Text.Trim().TrimEnd('\')
    if (-not $ElevateIfPossible) {
        try {
            $execArgs = @{ OwnerWindow = $win; AppPath = $curPath; EngineDll = $glassDllPath }
            if ($AutoSelect) { $execArgs['AutoSelect'] = $true }
            & $conflicts @execArgs
            return
        } catch {
            # Fallback to child process if in-process launch throws
        }
    }
    $argsList = @('-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', "`"$conflicts`"")
    if ($AutoSelect) { $argsList += '-AutoSelect' }
    if (-not [string]::IsNullOrWhiteSpace($curPath)) {
        $argsList += @('-AppPath', "`"$curPath`"")
    }
    if ($glassLoaded -and (Test-Path -LiteralPath $glassDllPath)) {
        $argsList += @('-EngineDll', "`"$glassDllPath`"")
    }
    if ($ElevateIfPossible) {
        try {
            Start-Process -FilePath 'powershell.exe' -ArgumentList $argsList -Verb RunAs -WindowStyle Hidden
            return
        } catch {}
    }
    Start-Process -FilePath 'powershell.exe' -ArgumentList $argsList -WindowStyle Hidden
}

$ConflictsBtn.Add_Click({
    if (-not $ConflictsBtn.IsEnabled) { return }
    Open-ConflictsDialog $false $false
})

$ModalCloseBtn.Add_Click({ [LiquidWaterManager]::AnimateWindowClose($WinGlassShell, $win) })
$ModalManualBtn.Add_Click({
    [LiquidWaterManager]::AnimateModalClose($NotFoundOverlay, $null)
    $PathBox.Focus()
})
$ModalBrowseBtn.Add_Click({
    $picked = Select-AntigravityFolder
    if ([string]::IsNullOrWhiteSpace($picked)) { return }
    if (Test-AntigravityDir $picked) {
        $ModalHintText.Visibility = 'Collapsed'
        [LiquidWaterManager]::AnimateModalClose($NotFoundOverlay, $null)
    } else {
        $ModalHintText.Text = "В выбранной папке ($picked) не найдена установка Antigravity. Выберите папку с Antigravity.exe."
        $ModalHintText.Visibility = 'Visible'
    }
})

$script:PendingNotFoundModal = ((-not $explicitPath) -and (-not $detected.Found))

$script:Worker = $null
$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(80)

function Set-Busy([bool]$busy) {
    $InstallBtn.IsEnabled = -not $busy
    $RestoreBtn.IsEnabled = -not $busy
    $BrowseBtn.IsEnabled = -not $busy
    $ConflictsBtn.IsEnabled = -not $busy
    $PathBox.IsReadOnly = $busy
    $BusyBar.Visibility = if ($busy) { 'Visible' } else { 'Collapsed' }
}

$script:Timer.Add_Tick({
    if ($null -eq $script:Worker -or -not $script:Worker.Handle.IsCompleted) { return }
    $script:Timer.Stop()
    $w = $script:Worker
    $script:Worker = $null
    Set-Busy $false
    try {
        $out = $w.Ps.EndInvoke($w.Handle)
        $msg = ($out | Select-Object -Last 1)
        if ([string]::IsNullOrWhiteSpace($msg)) { $msg = 'Операция завершена.' }
        Set-StatusView '#30D158' 'Готово' $msg '' 'ok' $false
        $script:LastStatusTicks = [Environment]::TickCount
        $script:RefreshAfterModal = $true
        Show-ResultModal 'Готово' $msg $false
    } catch {
        $errMsg = $_.Exception.InnerException.Message
        if ([string]::IsNullOrWhiteSpace($errMsg)) { $errMsg = $_.Exception.Message }
        Set-StatusView '#FF453A' 'Ошибка операции' $errMsg '' 'warn' $true
        $script:LastStatusTicks = [Environment]::TickCount
        Show-ResultModal 'Не удалось выполнить действие' $errMsg $true
    } finally {
        $w.Ps.Dispose()
        $w.Pool.Close()
        $w.Pool.Dispose()
    }
})

function Start-Action([bool]$rollback) {
    if ($null -ne $script:Worker) { return }
    if ($null -ne $script:StatusWorker) {
        $script:StatusTimer.Stop()
        try {
            $script:StatusWorker.Ps.Stop()
            $script:StatusWorker.Ps.Dispose()
            $script:StatusWorker.Pool.Close()
            $script:StatusWorker.Pool.Dispose()
        } catch {}
        $script:StatusWorker = $null
        $script:PendingStatusRefresh = $false
    }
    $chosen = $PathBox.Text.Trim()
    Set-Busy $true
    $opMsg = if ($rollback) { 'Восстановление исходных файлов…' } elseif ($WithRussian) { 'Проверка файлов и сборка русского перевода…' } else { 'Применение регионального патча…' }
    Set-StatusView '#64D2FF' 'Выполнение операции…' $opMsg '' 'neutral' $false

    try {
        $pool = [RunspaceFactory]::CreateRunspacePool(1, 1)
        $pool.Open()
        $ps = [PowerShell]::Create()
        $ps.RunspacePool = $pool
        [void]$ps.AddScript({
            param($scriptFile, $dir, $ru, $doRestore)
            $ErrorActionPreference = 'Stop'
            $act = if ($doRestore) { 'restore' } else { 'install' }
            & $scriptFile -Action $act -AppPath $dir -WithRussian:$ru
        }).AddArgument($PSCommandPath).AddArgument($chosen).AddArgument([bool]$WithRussian).AddArgument($rollback)

        $handle = $ps.BeginInvoke()
        $script:Worker = @{ Ps = $ps; Pool = $pool; Handle = $handle }
        $script:Timer.Start()
    } catch {
        Set-Busy $false
        Set-StatusView '#FF453A' 'Ошибка запуска' $_.Exception.Message '' 'warn' $true
        Show-ResultModal 'Не удалось выполнить действие' $_.Exception.Message $true
    }
}

function Stop-AntigravityProcesses([string]$TargetApp) {
    $list = @(Get-RunningAntigravityProcesses $TargetApp)
    if ($list.Count -eq 0) { return $true }
    foreach ($item in $list) {
        try {
            $proc = Get-Process -Id $item.Id -ErrorAction SilentlyContinue
            if ($null -ne $proc -and $proc.MainWindowHandle -ne [IntPtr]::Zero) {
                [void]$proc.CloseMainWindow()
            }
        } catch {}
    }
    $deadline = [DateTime]::UtcNow.AddMilliseconds(450)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ((@(Get-RunningAntigravityProcesses $TargetApp)).Count -eq 0) { return $true }
        Start-Sleep -Milliseconds 60
    }
    foreach ($item in @(Get-RunningAntigravityProcesses $TargetApp)) {
        try { Stop-Process -Id $item.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    $killDeadline = [DateTime]::UtcNow.AddMilliseconds(2500)
    while ([DateTime]::UtcNow -lt $killDeadline) {
        if ((@(Get-RunningAntigravityProcesses $TargetApp)).Count -eq 0) { return $true }
        Start-Sleep -Milliseconds 80
    }
    return ((@(Get-RunningAntigravityProcesses $TargetApp)).Count -eq 0)
}

function Request-Action([bool]$rollback) {
    if ($null -ne $script:Worker) { return }
    $chosen = $PathBox.Text.Trim()
    $running = @(Get-RunningAntigravityProcesses $chosen)
    if ($running.Count -gt 0) {
        $actionWord = if ($rollback) { 'восстановлением оригинальных файлов' } else { 'установкой патча' }
        $msg = "У вас сейчас открыт или работает в фоне Antigravity (процессов: $($running.Count)).`r`nЗакройте все процессы Antigravity перед $actionWord."
        $onCloseAndRun = {
            Set-StatusView '#64D2FF' 'Завершение процессов…' 'Закрытие запущенных процессов Antigravity…' '' 'neutral' $false
            $closedOk = Stop-AntigravityProcesses $chosen
            if (-not $closedOk) {
                Set-StatusView '#FF453A' 'Ошибка завершения' 'Не удалось автоматически закрыть все процессы Antigravity.' '' 'warn' $true
                Show-ResultModal 'Не удалось закрыть Antigravity' 'Некоторые фоновые процессы Antigravity не удалось остановить. Закройте Antigravity вручную и попробуйте снова.' $true
                return
            }
            Start-Action $rollback
        }.GetNewClosure()
        Show-ResultModal 'Antigravity сейчас открыт' $msg $true $onCloseAndRun 'Закрыть и продолжить' 'Отмена'
        return
    }
    Start-Action $rollback
}

$InstallBtn.Add_Click({ Request-Action $false })
$RestoreBtn.Add_Click({ Request-Action $true })

$script:ConflictScanDone = $false
$script:ConflictWorker = $null
$script:ConflictTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ConflictTimer.Interval = [TimeSpan]::FromMilliseconds(120)
$script:ConflictTimer.Add_Tick({
    if ($null -eq $script:ConflictWorker -or -not $script:ConflictWorker.Handle.IsCompleted) { return }
    $script:ConflictTimer.Stop()
    $cw = $script:ConflictWorker
    $script:ConflictWorker = $null
    try {
        $jsonText = ($cw.Ps.EndInvoke($cw.Handle) | Out-String)
        $scan = $jsonText | ConvertFrom-Json
        $candidates = if ($scan -and $scan.Candidates) { @($scan.Candidates) } else { @() }
        if ($candidates.Count -gt 0 -and $ResultOverlay.Visibility -ne 'Visible' -and $NotFoundOverlay.Visibility -ne 'Visible' -and $null -eq $script:Worker) {
            $count = $candidates.Count
            $preview = @($candidates | Select-Object -First 7 | ForEach-Object { '• ' + $_.Label })
            if ($count -gt 7) { $preview += "• … и ещё $($count - 7)" }
            $needsAdmin = (@($candidates | Where-Object { $_.NeedsAdmin }).Count -gt 0) -and (-not $scan.Administrator)
            $adminNote = if ($needsAdmin) { "`r`nДля остановки системных процессов и удаления защищённых папок/правил потребуется подтверждение прав администратора (UAC)." } else { '' }
            $promptText = "Обнаружены компоненты старых модов и DNS-патчей Antigravity ($count):`r`n" + ($preview -join "`r`n") + "`r`nОткрыть окно для их удаления? Перед удалением создаются резервные копии.$adminNote"
            $openConflicts = { Open-ConflictsDialog $true $needsAdmin }.GetNewClosure()
            Show-ResultModal 'Найдены старые моды Antigravity' $promptText $true $openConflicts 'Открыть и удалить' 'Позже'
        }
    } catch {
        # Keep installer responsive even if background conflict probe fails
    } finally {
        $cw.Ps.Dispose()
        $cw.Pool.Close()
        $cw.Pool.Dispose()
    }
})

$win.Add_ContentRendered({
    if (-not $script:WinOpenAnimated) {
        $script:WinOpenAnimated = $true
        [LiquidWaterManager]::AnimateSurfaceOpen($WinGlassShell, 0.93, 14.0, 320)
        if ($script:PendingNotFoundModal) {
            $script:PendingNotFoundModal = $false
            [LiquidWaterManager]::AnimateModalOpen($NotFoundOverlay, $NotFoundCardShell)
        }
    }
    if (-not $script:InitialStatusDone) {
        $script:InitialStatusDone = $true
        Start-LiveStatusCheck
        $confWarmPath = Join-Path $glassCacheDir ("TexCache_Conflicts_" + $csTag + "_" + $wpTag + "_780x560_" + ([int][Math]::Round($renderScale * 100)).ToString() + ".bin")
        [LiquidGlassRenderer]::WarmConflictsCacheAsync(780, 560, $renderScale, $PSScriptRoot, $confWarmPath)
    }
    if ($SkipConflictScan -or $script:ConflictScanDone) { return }
    $script:ConflictScanDone = $true
    $conflicts = Join-Path $PSScriptRoot 'Conflicts.ps1'
    if (!(Test-Path -LiteralPath $conflicts)) { return }
    try {
        $pool = [RunspaceFactory]::CreateRunspacePool(1, 1)
        $pool.Open()
        $ps = [PowerShell]::Create()
        $ps.RunspacePool = $pool
        [void]$ps.AddScript({
            param($scriptPath, $appDir)
            if ([string]::IsNullOrWhiteSpace($appDir)) {
                & $scriptPath -ReadOnly
            } else {
                & $scriptPath -ReadOnly -AppPath $appDir
            }
        }).AddArgument($conflicts).AddArgument($PathBox.Text.Trim())
        $handle = $ps.BeginInvoke()
        $script:ConflictWorker = @{ Ps = $ps; Pool = $pool; Handle = $handle }
        $script:ConflictTimer.Start()
    } catch {}
})

$win.Add_Closed({
    [LiquidWaterManager]::Detach(
        $CloseBtn, $ConflictsBtn, $BrowseBtn, $InstallBtn, $RestoreBtn,
        $VpnTgBtn, $VpnWebBtn, $ModalCloseBtn, $ModalBrowseBtn, $ModalManualBtn,
        $ResultCloseBtn, $ResultOkBtn, $ResultYesBtn, $ResultNoBtn
    )
    [LiquidWaterManager]::CleanupWindow($win, $ResultOverlay, $NotFoundOverlay)
})

[void]$win.ShowDialog()
