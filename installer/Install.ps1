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
    // 0.0 = ultra calm neutral dark glass, 0.55 = authentic iOS 27 dark liquid glass, 1.0 = higher translucency
    public const double GlassBalance = 0.55;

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

    private static double MirrorCoord(double v, int max) {
        if (max <= 0) return 0.0;
        if (v < 0.0) v = -v;
        double span = max;
        if (v > span) {
            double period = span * 2.0;
            v = v % period;
            if (v > span) v = period - v;
        }
        return v < 0.0 ? 0.0 : (v > span ? span : v);
    }

    private static void SampleRgb(float[] buf, int w, int h, double x, double y, out double r, out double g, out double b) {
        x = MirrorCoord(x, w - 2);
        y = MirrorCoord(y, h - 2);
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
                                    // Soft-knee cloud compression (-12..15% peaks) so cards & text remain readable while OLED black stays #000000
                                    double lum = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf;
                                    double exp = 0.86;
                                    if (lum > 140.0) {
                                        exp /= (1.0 + ((lum - 140.0) / 115.0) * 0.45);
                                    }
                                    rf *= exp; gf *= exp; bf *= exp;

                                    double l2 = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf;
                                    rf = l2 + (rf - l2) * 1.12;
                                    gf = l2 + (gf - l2) * 1.12;
                                    bf = l2 + (bf - l2) * 1.12;

                                    double vNorm = (double)y / Math.Max(1, h - 1);
                                    double topDim = (1.0 - SmoothStep(0.0, 0.14, vNorm)) * 0.16;
                                    double botScrim = SmoothStep(0.80, 1.0, vNorm) * 0.72;
                                    double keep = 1.0 - (0.04 + topDim);
                                    rf = rf * keep * (1.0 - botScrim);
                                    gf = gf * keep * (1.0 - botScrim);
                                    bf = bf * keep * (1.0 - botScrim);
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

    public static float[] MicroBlurWallpaper(float[] bg, int w, int h, int radius, int passes) {
        float[] a = (float[])bg.Clone();
        float[] b = new float[bg.Length];
        for (int pass = 0; pass < passes; pass++) {
            BoxBlurH(a, b, w, h, radius);
            BoxBlurV(b, a, w, h, radius);
        }
        return a;
    }

    // Layer 2: Calm Frosted Dark Surface (zero center distortion/refraction, smooth blur + thin top-down directional 1px rim)
    private static void RenderFrostedCardPixel(float[] cardBg, int pw, int ph, double x, double y,
        double d, double nx, double ny, double vy, double scale,
        double tintR, double tintG, double tintB, double tintAlpha,
        out double rOut, out double gOut, out double bOut) {

        double rr, gg, bb;
        SampleRgb(cardBg, pw, ph, x, y, out rr, out gg, out bb);

        double lum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
        double sat = 1.18 + 0.18 * GlassBalance;
        rr = lum + (rr - lum) * sat;
        gg = lum + (gg - lum) * sat;
        bb = lum + (bb - lum) * sat;
        if (rr < 0.0) rr = 0.0; if (gg < 0.0) gg = 0.0; if (bb < 0.0) bb = 0.0;

        // Calm dark tint slightly stronger near edges to frame content cleanly
        double effAlpha = Clamp01(tintAlpha + (1.0 - GlassBalance) * 0.10);
        double gr  = rr * (1.0 - effAlpha) + tintR * effAlpha;
        double gg2 = gg * (1.0 - effAlpha) + tintG * effAlpha;
        double gb  = bb * (1.0 - effAlpha) + tintB * effAlpha;

        // Delicate 1px top-down directional rim (top ~0.24, sides ~0.05, bottom ~0.10) + outer hairline separator
        double rimLine = SmoothStep(-1.35 * scale, -0.15 * scale, d);
        double topLight = Clamp01(-ny);
        double sideMask = 1.0 - Clamp01(Math.Abs(ny));
        double botLight = Clamp01(ny);
        double rimOp = rimLine * (0.05 * sideMask + 0.24 * Math.Pow(topLight, 1.35) + 0.10 * Math.Pow(botLight, 1.5)) * (0.75 + 0.45 * GlassBalance);
        gr  = gr  * (1.0 - rimOp) + 255.0 * rimOp;
        gg2 = gg2 * (1.0 - rimOp) + 255.0 * rimOp;
        gb  = gb  * (1.0 - rimOp) + 255.0 * rimOp;

        double outerHair = SmoothStep(-0.75 * scale, 0.25 * scale, d) * 0.45;
        gr *= (1.0 - outerHair); gg2 *= (1.0 - outerHair); gb *= (1.0 - outerHair);

        rOut = gr; gOut = gg2; bOut = gb;
    }

    // Layer 3: Floating iOS 27 Liquid Glass shader (monotonic rim-only refraction via mirror sampling, zero chroma/stripes)
    private static void RenderGlassPixel(float[] ctrlBg, int pw, int ph, double x, double y,
        double d, double nx, double ny, double vy, double scale,
        double bevel, double refract,
        double tintR, double tintG, double tintB,
        double botTintR, double botTintG, double botTintB, double tintAlpha,
        double specBoost, double satBoost,
        out double rOut, out double gOut, out double bOut) {

        double safeRefract = Math.Min(refract, bevel * 0.34);
        double edge = Clamp01(1.0 + d / bevel);
        double slope = Math.Pow(edge, 2.25);
        double disp = safeRefract * slope;

        double sx = x - nx * disp;
        double sy = y - ny * disp;
        double rr, gg, bb;
        SampleRgb(ctrlBg, pw, ph, sx, sy, out rr, out gg, out bb);

        double lum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
        double effSat = 1.0 + (satBoost - 1.0) * (0.65 + 0.55 * GlassBalance);
        rr = lum + (rr - lum) * effSat;
        gg = lum + (gg - lum) * effSat;
        bb = lum + (bb - lum) * effSat;
        if (rr < 0.0) rr = 0.0; if (gg < 0.0) gg = 0.0; if (bb < 0.0) bb = 0.0;

        double effR = tintR * (1.0 - vy) + botTintR * vy;
        double effG = tintG * (1.0 - vy) + botTintG * vy;
        double effB = tintB * (1.0 - vy) + botTintB * vy;
        double localTint = Clamp01(tintAlpha * (1.0 - 0.18 * slope));

        double gr, gg2, gb;
        if (tintR < 60.0 && tintB < 80.0 && tintAlpha > 0.01) {
            // Neutral glass: brighten subtle dark center slightly while clamping hot cloud peaks
            double bodyLum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
            if (bodyLum > 110.0) {
                double target = 110.0 - Math.Min(26.0, (bodyLum - 110.0) * 0.28);
                double sc = target / Math.Max(1.0, bodyLum);
                rr *= sc; gg *= sc; bb *= sc;
            }
            gr  = rr * (1.0 - localTint) + effR * localTint + 255.0 * (0.04 + 0.06 * GlassBalance);
            gg2 = gg * (1.0 - localTint) + effG * localTint + 255.0 * (0.04 + 0.06 * GlassBalance);
            gb  = bb * (1.0 - localTint) + effB * localTint + 255.0 * (0.04 + 0.06 * GlassBalance);
        } else {
            // Saturated Apple System Blue primary gradient
            gr  = rr * (1.0 - localTint) + effR * localTint;
            gg2 = gg * (1.0 - localTint) + effG * localTint;
            gb  = bb * (1.0 - localTint) + effB * localTint;
        }

        // Gentle upper surface sheen without muddy Aero haze
        double dome = Math.Exp(-vy * 4.5) * (0.04 + 0.03 * specBoost);
        gr  += (255.0 - gr)  * dome;
        gg2 += (255.0 - gg2) * dome;
        gb  += (255.0 - gb)  * dome;

        // Sharp 1px directional specular edge highlight (top ~0.55, sides ~0.06, bottom bounce ~0.18)
        double rimLine = SmoothStep(-1.35 * scale, -0.10 * scale, d);
        double topLight = Clamp01(-ny);
        double dirSpec = Clamp01((-nx - ny) * 0.70710678);
        double botLight = Clamp01(ny);
        double topGain = 0.55 + Math.Max(0.0, specBoost) * 0.18;
        double rimWeight = rimLine * Clamp01(0.06 + topGain * Math.Pow(topLight * 0.70 + dirSpec * 0.30, 1.8) + 0.18 * Math.Pow(botLight, 1.9));
        gr  = gr  * (1.0 - rimWeight) + 255.0 * rimWeight;
        gg2 = gg2 * (1.0 - rimWeight) + 255.0 * rimWeight;
        gb  = gb  * (1.0 - rimWeight) + 255.0 * rimWeight;

        // Crisp 1px outer contrast hairline
        double outerHair = SmoothStep(-0.75 * scale, 0.25 * scale, d) * 0.36;
        gr *= (1.0 - outerHair); gg2 *= (1.0 - outerHair); gb *= (1.0 - outerHair);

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

                // Delicate outer glass bevel on the monolithic window plate (mirror-sampled, zero chroma)
                if (dw > -8.0 * scale) {
                    double nx, ny;
                    SquircleNormal(x, y, wCx, wCy, wHw, wHh, wRad, out nx, out ny);
                    double winEdge = Clamp01(1.0 + dw / (6.0 * scale));
                    double winSlope = Math.Pow(winEdge, 2.3);
                    if (winSlope > 0.001) {
                        double wsx = x - nx * (2.0 * scale * winSlope);
                        double wsy = y - ny * (2.0 * scale * winSlope);
                        double rW, gW, bW;
                        SampleRgb(rawBg, pw, ph, wsx, wsy, out rW, out gW, out bW);
                        r = r * (1.0 - winSlope) + rW * winSlope;
                        g = g * (1.0 - winSlope) + gW * winSlope;
                        b = b * (1.0 - winSlope) + bW * winSlope;
                    }
                    double topL = Clamp01(-ny);
                    double sideL = 1.0 - Clamp01(Math.Abs(ny));
                    double botL = Clamp01(ny);
                    double winRim = SmoothStep(-1.3 * scale, -0.05 * scale, dw);
                    double rimAlpha = Clamp01(winRim * (0.05 * sideL + 0.26 * Math.Pow(topL, 1.4) + 0.10 * Math.Pow(botL, 1.6)));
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
                        RenderFrostedCardPixel(microBg, pw, ph, x, y, dc, nx, ny, vy, scale,
                            18.0, 20.0, 26.0, 0.50,
                            out gr, out gg2, out gb);
                        r = r * (1.0 - cardMask) + gr * cardMask;
                        g = g * (1.0 - cardMask) + gg2 * cardMask;
                        b = b * (1.0 - cardMask) + gb * cardMask;
                    }
                }

                // Layer 2: Calm Frosted Dark Content Cards (path bar, status card, VPN card — zero distortion/refraction)
                double dp = SdSquircleBox(x, y, pCx, pCy, pHw, pHh, pRad);
                double ds = SdSquircleBox(x, y, sCx, sCy, sHw, sHh, sRad);
                double dIn = dp;
                double iCx = pCx, iCy = pCy, iHw = pHw, iHh = pHh, iRad = pRad;
                bool isVpn = false;
                if (ds < dIn) { dIn = ds; iCx = sCx; iCy = sCy; iHw = sHw; iHh = sHh; iRad = sRad; }
                if (vpnW > 0.0 && vpnH > 0.0) {
                    double dv = SdSquircleBox(x, y, vCx, vCy, vHw, vHh, vRad);
                    if (dv < dIn) { dIn = dv; iCx = vCx; iCy = vCy; iHw = vHw; iHh = vHh; iRad = vRad; isVpn = true; }
                }
                if (dIn > 0.0 && dIn < 8.0 * scale) {
                    double inSh = Math.Exp(-dIn / (3.2 * scale)) * 0.24;
                    r *= (1.0 - inSh); g *= (1.0 - inSh); b *= (1.0 - inSh);
                }
                if (dIn < 0.6) {
                    double m = Clamp01(0.5 - dIn);
                    double nx, ny;
                    SquircleNormal(x, y, iCx, iCy, iHw, iHh, iRad, out nx, out ny);
                    double vyIn = Clamp01((y - (iCy - iHh)) / (2.0 * iHh));
                    double ir, ig, ib;
                    RenderFrostedCardPixel(microBg, pw, ph, x, y, dIn, nx, ny, vyIn, scale,
                        isVpn ? 16.0 : 18.0, isVpn ? 18.0 : 20.0, isVpn ? 24.0 : 26.0, isVpn ? 0.64 : 0.58,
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
                RenderGlassPixel(microBg, sw, sh, offX + x, offY + y, d, nx, ny, vy, scale,
                    9.0 * scale, 2.5 * scale,
                    16.0, 19.0, 26.0, 14.0, 17.0, 24.0, 0.78, 0.04, 1.16, out gr, out gg2, out gb);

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

    public static BitmapSource RenderGlassPillAt(float[] pillBg, int sceneW, int sceneH,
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
        double pad = 2.0 * scale;
        double hw = cx - pad, hh = cy - pad, rad = hh;
        int group = variant / 3;
        int state = variant % 3; // 0=normal, 1=hover, 2=pressed
        bool isPri = (group == 0 || group == 3);
        double bevel = Math.Min(8.5 * scale, hh * 0.46);
        double tR, tG, tB, bR, bG, bB, tA, boost, refractPx, satBoost;
        if (group == 0) { // Primary CTA ("Установить") — Apple System Blue (#1A8CFF -> #0066E6, ~0.80 opacity)
            tR = 26.0; tG = 140.0; tB = 255.0;
            bR = 0.0;  bG = 102.0; bB = 230.0;
            tA = (state == 1 ? 0.87 : (state == 2 ? 0.68 : 0.80));
            boost = (state == 1 ? 0.35 : (state == 2 ? -0.10 : 0.12));
            refractPx = 2.7 * scale; satBoost = 1.15;
        } else if (group == 1) { // Secondary ("Восстановить") — Neutral dark frosted glass
            tR = 20.0; tG = 22.0; tB = 28.0;
            bR = tR; bG = tG; bB = tB;
            tA = (state == 1 ? 0.36 : (state == 2 ? 0.56 : 0.45));
            boost = (state == 1 ? 0.32 : (state == 2 ? -0.12 : 0.08));
            refractPx = 2.6 * scale; satBoost = 1.12;
        } else if (group == 2) { // Toolbar / Close floating pills ("Старые патчи", "X")
            tR = 20.0; tG = 23.0; tB = 30.0;
            bR = tR; bG = tG; bB = tB;
            tA = (state == 1 ? 0.38 : (state == 2 ? 0.58 : 0.48));
            boost = (state == 1 ? 0.30 : (state == 2 ? -0.10 : 0.06));
            refractPx = 2.3 * scale; satBoost = 1.12;
        } else if (group == 3) { // Modal Primary
            tR = 26.0; tG = 140.0; tB = 255.0;
            bR = 0.0;  bG = 102.0; bB = 230.0;
            tA = (state == 1 ? 0.88 : (state == 2 ? 0.70 : 0.82));
            boost = (state == 1 ? 0.32 : (state == 2 ? -0.10 : 0.10));
            refractPx = 2.5 * scale; satBoost = 1.14;
        } else { // Modal Secondary & Conflicts neutral pills
            tR = 20.0; tG = 23.0; tB = 30.0;
            bR = tR; bG = tG; bB = tB;
            tA = (state == 1 ? 0.40 : (state == 2 ? 0.60 : 0.50));
            boost = (state == 1 ? 0.28 : (state == 2 ? -0.10 : 0.04));
            refractPx = 2.3 * scale; satBoost = 1.10;
        }

        Parallel.For(0, ph, ParallelOpts(), y => {
            for (int x = 0; x < pw; x++) {
                double d = SdSquircleBox(x, y, cx, cy, hw, hh, rad);
                int idx = (y * pw + x) * 4;
                if (d > 2.0 * scale) {
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0; buf[idx + 3] = 0;
                    continue;
                }
                if (d > 0.5) {
                    double shVal = Math.Exp(-d / (1.8 * scale)) * (isPri ? 0.28 : 0.22);
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0;
                    buf[idx + 3] = (byte)Math.Round(shVal * 255.0);
                    continue;
                }
                double mask = Clamp01(0.5 - d);
                double nx, ny;
                SquircleNormal(x, y, cx, cy, hw, hh, rad, out nx, out ny);
                double vy = Clamp01(y / (double)ph);

                double gr, gg2, gb;
                RenderGlassPixel(pillBg, sw, sh, offX + x, offY + y, d, nx, ny, vy, scale,
                    bevel, refractPx,
                    tR, tG, tB, bR, bG, bB, tA, boost, satBoost, out gr, out gg2, out gb);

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

    public static BitmapSource[] RenderPillTriple(float[] pillBg, int sceneW, int sceneH,
        double sceneX, double sceneY, int width, int height, double scale, int baseVariant) {
        var res = new BitmapSource[3];
        Parallel.For(0, 3, ParallelOpts(), k => {
            res[k] = RenderGlassPillAt(pillBg, sceneW, sceneH, sceneX, sceneY, width, height, scale, baseVariant + k);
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
                    if (magic == 0x41474C34 && Math.Abs(cachedScale - scale) < 1e-4 && count == totalCount) {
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
                            bw.Write((int)0x41474C34);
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
        return LoadOrRenderTexturesCore(cachePath, 26, 8, scale, () => RenderAllGuiTextures(W, H, scale, kitRoot));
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
        float[] cardBg = null;
        float[] ctrlBg = null;
        int cardRad = Math.Max(7, (int)Math.Round(8.5 * scale));
        int ctrlRad = Math.Max(4, (int)Math.Round(4.5 * scale));
        Parallel.Invoke(ParallelOpts(),
            () => { cardBg = MicroBlurWallpaper(rawBg, pw, ph, cardRad, 4); },
            () => { ctrlBg = MicroBlurWallpaper(rawBg, pw, ph, ctrlRad, 3); }
        );

        // 0: scene, 1: resultCard, 2..9: pill triples (Install, Restore, Conflicts, Close, ResultOk, ResultYes, ResultNo, ResultClose)
        var outArr = new object[10];
        int[] xs   = new int[] { 38,  336, 430, 586, 226, 140, 360, 524 };
        int[] ys   = new int[] { 176, 176, 42,  42,  302, 302, 302, 120 };
        int[] ws   = new int[] { 286, 286, 148, 36,  208, 208, 160, 32  };
        int[] hs   = new int[] { 48,  48,  36,  36,  44,  44,  44,  32  };
        int[] vars = new int[] { 0,   3,   6,   6,   9,   9,   12,  12  };

        var jobs = new Action[10];
        jobs[0] = () => {
            outArr[0] = RenderScene(W, H, scale, rawBg, cardBg,
                18, 18, 624, 436, 28,
                0,  0,  0,   0,   1,
                38, 98, 584, 64, 20,
                38, 238, 584, 76, 20,
                38, 328, 584, 56, 20);
        };
        jobs[1] = () => {
            outArr[1] = RenderGlassCardAt(rawBg, cardBg, W, H, 90, 106, 480, 260, 24, scale);
        };
        for (int i = 0; i < 8; i++) {
            int idx = i;
            jobs[2 + idx] = () => {
                outArr[2 + idx] = RenderPillTriple(ctrlBg, W, H, xs[idx], ys[idx], ws[idx], hs[idx], scale, vars[idx]);
            };
        }
        Parallel.For(0, jobs.Length, ParallelOpts(), j => jobs[j]());
        return outArr;
    }

    public static object[] RenderConflictsGuiTextures(int W, int H, double scale, string kitRoot) {
        int pw = (int)Math.Round(W * scale);
        int ph = (int)Math.Round(H * scale);
        float[] rawBg = BuildWallpaper(pw, ph, kitRoot);
        float[] cardBg = null;
        float[] ctrlBg = null;
        int cardRad = Math.Max(7, (int)Math.Round(8.5 * scale));
        int ctrlRad = Math.Max(4, (int)Math.Round(4.5 * scale));
        Parallel.Invoke(ParallelOpts(),
            () => { cardBg = MicroBlurWallpaper(rawBg, pw, ph, cardRad, 4); },
            () => { ctrlBg = MicroBlurWallpaper(rawBg, pw, ph, ctrlRad, 3); }
        );

        // 0: scene, 1: resultCard, 2..10: pills (apply, selectAll, closeFooter, elevate, winClose, rOk, rYes, rNo, rCls)
        var outArr = new object[11];
        int[] xs = new int[]   { 56, 232, 394, 500, 688, 286, 193, 419, 592 };
        int[] ys = new int[]   { 462, 462, 462, 462, 58, 357, 357, 357, 151 };
        int[] ws = new int[]   { 166, 152, 96, 224, 36, 208, 212, 168, 32 };
        int[] hs = new int[]   { 42, 42, 42, 42, 36, 46, 46, 46, 32 };
        int[] vars = new int[] { 9, 12, 12, 12, 6, 9, 9, 12, 12 };

        var jobs = new Action[11];
        jobs[0] = () => {
            outArr[0] = RenderScene(W, H, scale, rawBg, cardBg,
                18, 18, 744, 524, 28,
                0, 0, 0, 0, 1,
                56, 134, 668, 254, 20,
                56, 398, 668, 48, 16,
                0, 0, 0, 0, 1);
        };
        jobs[1] = () => {
            outArr[1] = RenderGlassCardAt(rawBg, cardBg, W, H, 140, 135, 500, 290, 26, scale);
        };
        for (int i = 0; i < 9; i++) {
            int idx = i;
            jobs[2 + idx] = () => {
                outArr[2 + idx] = RenderPillTriple(ctrlBg, W, H, xs[idx], ys[idx], ws[idx], hs[idx], scale, vars[idx]);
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

    public static void DisposeWorkerAsync(object psObj, object poolObj) {
        Task.Run(() => {
            if (psObj != null) {
                try { psObj.GetType().InvokeMember("Stop", System.Reflection.BindingFlags.InvokeMethod | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance, null, psObj, null); } catch {}
                try { var d = psObj as IDisposable; if (d != null) d.Dispose(); } catch {}
            }
            if (poolObj != null) {
                try { poolObj.GetType().InvokeMember("Close", System.Reflection.BindingFlags.InvokeMethod | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance, null, poolObj, null); } catch {}
                try { var d2 = poolObj as IDisposable; if (d2 != null) d2.Dispose(); } catch {}
            }
        });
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
        opAnim.Completed += delegate { try { if (win != null && win.IsLoaded) win.Close(); } catch {} };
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
            if (btnScale != null && btn.IsEnabled) AnimateBtnScale(btnScale, 1.008, 150, hoverEase);
        };
        MouseEventHandler onMove = delegate(object s, MouseEventArgs e) {
            var pt = e.GetPosition(btn);
            session.OnMove(pt.X, pt.Y);
        };
        MouseEventHandler onLeave = delegate(object s, MouseEventArgs e) {
            session.OnLeave();
            if (btnScale != null) AnimateBtnScale(btnScale, 1.0, 160, hoverEase);
        };
        MouseButtonEventHandler onDown = delegate(object s, MouseButtonEventArgs e) {
            var pt = e.GetPosition(btn);
            session.OnDown(pt.X, pt.Y);
            if (btnScale != null && btn.IsEnabled) AnimateBtnScale(btnScale, 0.985, 95, hoverEase);
        };
        MouseButtonEventHandler onUp = delegate(object s, MouseButtonEventArgs e) {
            session.OnUp();
            if (btnScale != null && btn.IsEnabled) {
                AnimateBtnScale(btnScale, btn.IsMouseOver ? 1.008 : 1.0, 160, bounceEase);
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

$W = 660; $H = 472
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
$btnConflictsNorm  = $tex[4][0];  $btnConflictsHov   = $tex[4][1];  $btnConflictsPress = $tex[4][2]
$btnCloseNorm      = $tex[5][0];  $btnCloseHov       = $tex[5][1];  $btnClosePress     = $tex[5][2]
$btnResultOkNorm   = $tex[6][0];  $btnResultOkHov    = $tex[6][1];  $btnResultOkPress  = $tex[6][2]
$btnResultYesNorm  = $tex[7][0];  $btnResultYesHov   = $tex[7][1];  $btnResultYesPress = $tex[7][2]
$btnResultNoNorm   = $tex[8][0];  $btnResultNoHov    = $tex[8][1];  $btnResultNoPress  = $tex[8][2]
$btnResultClsNorm  = $tex[9][0];  $btnResultClsHov   = $tex[9][1];  $btnResultClsPress = $tex[9][2]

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
        FontFamily="SF Pro Display, SF Pro Text, Segoe UI Variable Display, Segoe UI Variable Text, Inter, Segoe UI">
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
                    <Trigger.EnterActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="ImgHov" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.15"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.EnterActions>
                    <Trigger.ExitActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="ImgHov" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.16"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.ExitActions>
                </Trigger>
                <Trigger Property="IsPressed" Value="True">
                    <Trigger.EnterActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="ImgPress" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.10"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.EnterActions>
                    <Trigger.ExitActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="ImgPress" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.15"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.ExitActions>
                </Trigger>
                <Trigger Property="IsEnabled" Value="False">
                    <Setter TargetName="BtnRoot" Property="Opacity" Value="0.55"/>
                </Trigger>
            </ControlTemplate.Triggers>
        </ControlTemplate>
        <ControlTemplate x:Key="NestedCapsuleTemplate" TargetType="Button">
            <Grid x:Name="CapRoot" RenderTransformOrigin="0.5,0.5">
                <Grid.RenderTransform>
                    <ScaleTransform x:Name="CapScale" ScaleX="1" ScaleY="1"/>
                </Grid.RenderTransform>
                <Border CornerRadius="17" Background="#17FFFFFF" BorderBrush="#26FFFFFF" BorderThickness="1"/>
                <Border x:Name="CapHov" CornerRadius="17" Background="#16FFFFFF" BorderBrush="#24FFFFFF" BorderThickness="1" Opacity="0" IsHitTestVisible="False"/>
                <Border x:Name="CapPress" CornerRadius="17" Background="#18000000" Opacity="0" IsHitTestVisible="False"/>
                <ContentPresenter Margin="{TemplateBinding Padding}" HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True"/>
            </Grid>
            <ControlTemplate.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Trigger.EnterActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="CapHov" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.15"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.EnterActions>
                    <Trigger.ExitActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="CapHov" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.16"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.ExitActions>
                </Trigger>
                <Trigger Property="IsPressed" Value="True">
                    <Trigger.EnterActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="CapPress" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.10"/>
                                <DoubleAnimation Storyboard.TargetName="CapScale" Storyboard.TargetProperty="ScaleX" To="0.985" Duration="0:0:0.10"/>
                                <DoubleAnimation Storyboard.TargetName="CapScale" Storyboard.TargetProperty="ScaleY" To="0.985" Duration="0:0:0.10"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.EnterActions>
                    <Trigger.ExitActions>
                        <BeginStoryboard>
                            <Storyboard>
                                <DoubleAnimation Storyboard.TargetName="CapPress" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.15"/>
                                <DoubleAnimation Storyboard.TargetName="CapScale" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.15"/>
                                <DoubleAnimation Storyboard.TargetName="CapScale" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.15"/>
                            </Storyboard>
                        </BeginStoryboard>
                    </Trigger.ExitActions>
                </Trigger>
                <Trigger Property="IsEnabled" Value="False">
                    <Setter TargetName="CapRoot" Property="Opacity" Value="0.50"/>
                </Trigger>
            </ControlTemplate.Triggers>
        </ControlTemplate>
    </Window.Resources>
    <Grid x:Name="DragSurface" Width="$W" Height="$H" Background="Transparent" UseLayoutRounding="True" SnapsToDevicePixels="True">
        <Grid x:Name="WinGlassShell" Opacity="0" RenderTransformOrigin="0.5,0.5">
        <Image x:Name="SceneImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
        <Border Margin="18" CornerRadius="28" Background="Transparent">
            <Grid>
                <Grid Margin="20,18,20,14">
                    <!-- Clean Header (Height 48, bottom at 84) -->
                    <Grid VerticalAlignment="Top" Height="48">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" VerticalAlignment="Center">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <TextBlock Text="Antigravity" Foreground="#FFFFFFFF" FontSize="24" FontWeight="SemiBold"/>
                                <Border CornerRadius="7" Background="#1FFFFFFF" BorderBrush="#2EFFFFFF" BorderThickness="1"
                                        Padding="7,2" Margin="9,4,0,0" VerticalAlignment="Center">
                                    <TextBlock Text="$($script:ExpectedVersion)" Foreground="#D4ECFF" FontSize="11" FontWeight="SemiBold"/>
                                </Border>
                            </StackPanel>
                            <TextBlock Text="$subHintText" Foreground="#B3E2F1FF" FontSize="12.5" Margin="0,1,0,0"/>
                        </StackPanel>
                        <Button Grid.Column="1" Width="148" Height="36" Margin="0,0,8,0" VerticalAlignment="Center" Cursor="Hand"
                                x:Name="ConflictsBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                ToolTip="Поиск прошлых установленных патчеров на Antigravity">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="12" Height="12" Margin="0,1,7,0" VerticalAlignment="Center"
                                      Stroke="#DCEEFF" StrokeThickness="1.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                      Stretch="Uniform" Data="M 4.6,1.2 A 3.4,3.4 0 1 1 4.59,1.2 M 7.2,7.2 L 10.2,10.2"/>
                                <TextBlock x:Name="ConflictsLabel" Text="Старые патчи" Foreground="#F4F8FF" FontSize="12.5" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Grid.Column="2" Width="36" Height="36" VerticalAlignment="Center" Cursor="Hand"
                                x:Name="CloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#E6F2FF" StrokeThickness="1.6"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                    </Grid>

                    <!-- Path Card (y=98, h=64) -->
                    <Grid VerticalAlignment="Top" Margin="0,62,0,0" Height="64">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="16,0,12,0">
                            <TextBlock Text="Папка Antigravity" Foreground="#98D6EAFF" FontSize="11.5" FontWeight="SemiBold"/>
                            <Grid Margin="0,2,0,0" ToolTip="{Binding Text, ElementName=PathBox}">
                                <TextBox x:Name="PathBox" Background="Transparent" BorderThickness="0" Opacity="0"
                                         Foreground="#F5FFFFFF" CaretBrush="#5AC8FA" FontSize="13"
                                         Padding="0,2,0,2" VerticalContentAlignment="Center"/>
                                <TextBlock x:Name="PathEllipsis" Text="{Binding Text, ElementName=PathBox}"
                                           Foreground="#F5FFFFFF" FontSize="13" Padding="0,2,0,2"
                                           VerticalAlignment="Center" TextTrimming="CharacterEllipsis"
                                           IsHitTestVisible="False"/>
                            </Grid>
                        </StackPanel>
                        <Button Grid.Column="1" Height="34" Padding="14,0" Margin="0,0,14,0" VerticalAlignment="Center" Cursor="Hand"
                                x:Name="BrowseBtn" Template="{StaticResource NestedCapsuleTemplate}"
                                FocusVisualStyle="{x:Null}">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="13" Height="11" Margin="0,1,6,0" VerticalAlignment="Center"
                                      Stroke="#DCEEFF" StrokeThickness="1.35" StrokeLineJoin="Round" Stretch="Uniform"
                                      Data="M 1,2.5 C 1,1.7 1.7,1 2.5,1 L 5.2,1 L 6.7,2.6 L 11.5,2.6 C 12.3,2.6 13,3.3 13,4.1 L 13,9.5 C 13,10.3 12.3,11 11.5,11 L 2.5,11 C 1.7,11 1,10.3 1,9.5 Z"/>
                                <TextBlock Text="Изменить" Foreground="#F5FFFFFF" FontSize="12.5" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </Grid>

                    <!-- Action Pills (y=176, h=48, gap=12) -->
                    <Grid VerticalAlignment="Top" Margin="0,140,0,0" Height="48">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="12"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Button Grid.Column="0" Height="48" Cursor="Hand"
                                x:Name="InstallBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="14" Height="14" Margin="0,0,8,0" VerticalAlignment="Center"
                                      Stroke="#FFFFFFFF" StrokeThickness="1.7" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Stretch="Uniform" Data="M 7,1.5 L 7,9.5 M 3.5,6.5 L 7,10 L 10.5,6.5 M 2,12.5 L 12,12.5"/>
                                <TextBlock x:Name="InstallLabel" Text="Установить" Foreground="#FFFFFFFF" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Grid.Column="2" Height="48" Cursor="Hand"
                                x:Name="RestoreBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="14" Height="14" Margin="0,0,8,0" VerticalAlignment="Center"
                                      Stroke="#E0ECFF" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Stretch="Uniform" Data="M 2.5,5.5 L 2.5,2 L 6,2 M 2.5,3.8 A 5.2,5.2 0 1 1 2.2,9.2"/>
                                <TextBlock x:Name="RestoreLabel" Text="Восстановить" Foreground="#F0FFFFFF" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </Grid>

                    <!-- Status Glass Card (y=238, h=76) -->
                    <Grid VerticalAlignment="Top" Margin="0,202,0,0" Height="76">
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
                                        Background="#2230D158" BorderBrush="#4D30D158" BorderThickness="1"
                                        Visibility="Collapsed" VerticalAlignment="Center">
                                    <TextBlock x:Name="StatusBadgeText" FontSize="11" FontWeight="SemiBold" Foreground="#86F4A3"/>
                                </Border>
                            </StackPanel>
                            <TextBlock x:Name="StatusSubText" Margin="18,4,0,0" FontSize="12" Foreground="#A8D8ECFF"
                                       TextWrapping="Wrap" TextTrimming="CharacterEllipsis" MaxHeight="34"
                                       ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}"
                                       Text="Проверка состояния Antigravity…"/>
                        </StackPanel>
                        <ProgressBar x:Name="BusyBar" Height="3.5" Margin="16,0,16,7" VerticalAlignment="Bottom"
                                     IsIndeterminate="True" Visibility="Collapsed"
                                     Foreground="#5AC8FA" Background="#33FFFFFF" BorderThickness="0"/>
                    </Grid>

                    <!-- Compact Single-Row VPN Card (y=328, h=56) -->
                    <Grid VerticalAlignment="Top" Margin="0,292,0,0" Height="56">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" Margin="16,0,10,0" VerticalAlignment="Center">
                            <TextBlock Text="Рекомендованный VPN для Antigravity"
                                       Foreground="#F2FFFFFF" FontSize="12.5" FontWeight="SemiBold"/>
                            <TextBlock Text="Стабильный доступ для работы"
                                       Foreground="#92D6EAFF" FontSize="11" Margin="0,1,0,0"/>
                        </StackPanel>
                        <StackPanel Grid.Column="1" Orientation="Horizontal" Margin="0,0,14,0" VerticalAlignment="Center">
                            <Button Height="34" Padding="13,0" Cursor="Hand"
                                    x:Name="VpnTgBtn" Template="{StaticResource NestedCapsuleTemplate}"
                                    FocusVisualStyle="{x:Null}"
                                    ToolTip="https://t.me/Geodema_bot?start=p_aa8d022b">
                                <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                    <Path Width="12" Height="11" Margin="0,0,6,0" VerticalAlignment="Center" Fill="#38A8FF" Stretch="Uniform"
                                          Data="M 11.8,0.8 L 0.6,5.1 C -0.1,5.4 -0.1,5.9 0.5,6.1 L 3.3,7 L 9.9,2.8 C 10.2,2.6 10.5,2.7 10.3,2.9 L 4.9,7.8 L 4.7,10.7 C 5.0,10.7 5.2,10.5 5.4,10.3 L 6.9,8.8 L 9.9,11 C 10.4,11.3 10.8,11.1 10.9,10.5 L 12.6,1.6 C 12.8,0.9 12.3,0.6 11.8,0.8 Z"/>
                                    <TextBlock Text="Telegram ↗" Foreground="#F5FFFFFF" FontSize="12" FontWeight="SemiBold" VerticalAlignment="Center"/>
                                </StackPanel>
                            </Button>
                            <Button Height="34" Padding="13,0" Margin="8,0,0,0" Cursor="Hand"
                                    x:Name="VpnWebBtn" Template="{StaticResource NestedCapsuleTemplate}"
                                    FocusVisualStyle="{x:Null}"
                                    ToolTip="https://magnit.help/paa8d022b">
                                <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                    <Canvas Width="12" Height="12" Margin="0,0,6,0" VerticalAlignment="Center">
                                        <Ellipse Width="11" Height="11" Canvas.Left="0.5" Canvas.Top="0.5" Stroke="#C8E0F8" StrokeThickness="1.2"/>
                                        <Ellipse Width="5" Height="11" Canvas.Left="3.5" Canvas.Top="0.5" Stroke="#C8E0F8" StrokeThickness="1.05"/>
                                        <Line X1="0.8" Y1="6" X2="11.2" Y2="6" Stroke="#C8E0F8" StrokeThickness="1.1"/>
                                    </Canvas>
                                    <TextBlock Text="Сайт ↗" Foreground="#F5FFFFFF" FontSize="12" FontWeight="SemiBold" VerticalAlignment="Center"/>
                                </StackPanel>
                            </Button>
                        </StackPanel>
                    </Grid>

                    <!-- Subtle bottom hint over scrim -->
                    <TextBlock VerticalAlignment="Bottom" HorizontalAlignment="Center" Margin="0,0,0,2"
                               Foreground="#CFE6F7FF" FontSize="11.8"
                               Text="Резервная копия оригиналов сохраняется автоматически"/>
                </Grid>

                <!-- Auto-detection failure prompt menu -->
                <Border x:Name="NotFoundOverlay" Visibility="Collapsed" CornerRadius="28"
                        Background="#D8040814" BorderBrush="#40FFFFFF" BorderThickness="1">
                    <Grid x:Name="NotFoundCardShell" Margin="20,18,20,14">
                        <Button Width="36" Height="36" Margin="0,6,0,0" HorizontalAlignment="Right" VerticalAlignment="Top" Cursor="Hand"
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
                                       Foreground="#FFD166" FontSize="12" TextWrapping="Wrap" TextAlignment="Center"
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
                    <Border CornerRadius="28" Background="#B802050D"/>
                    <Grid x:Name="ResultCardShell" Width="480" Height="260" HorizontalAlignment="Center" VerticalAlignment="Center">
                        <Image x:Name="ResultCardImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
                        <Button Width="32" Height="32" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,14,14,0" Cursor="Hand"
                                x:Name="ResultCloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#E6F2FF" StrokeThickness="1.6"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="420" Margin="28,16,28,68">
                            <Border x:Name="ResultIconBadge" Width="48" Height="48" CornerRadius="15" HorizontalAlignment="Center"
                                    BorderThickness="1" BorderBrush="#99FFFFFF" Margin="0,0,0,10">
                                <Border.Background>
                                    <LinearGradientBrush x:Name="ResultBadgeBrush" StartPoint="0,0" EndPoint="1,1">
                                        <GradientStop Color="#E634C759" Offset="0"/>
                                        <GradientStop Color="#E600C7BE" Offset="1"/>
                                    </LinearGradientBrush>
                                </Border.Background>
                                <TextBlock x:Name="ResultIconGlyph" Text="✓" Foreground="#FFFFFFFF" FontSize="22" FontWeight="Bold"
                                           HorizontalAlignment="Center" VerticalAlignment="Center"/>
                            </Border>
                            <TextBlock x:Name="ResultTitleText" Text="Готово" Foreground="#FFFFFFFF"
                                       FontSize="19" FontWeight="SemiBold" HorizontalAlignment="Center"
                                       TextAlignment="Center"/>
                            <TextBlock x:Name="ResultMessageText" Text=""
                                       Foreground="#DCF0FF" FontSize="13" LineHeight="18" TextWrapping="Wrap" TextAlignment="Center"
                                       MaxHeight="80" TextTrimming="CharacterEllipsis"
                                       Margin="0,6,0,0"/>
                        </StackPanel>
                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Bottom" Margin="0,0,0,20">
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
$PathEllipsis = $win.FindName('PathEllipsis')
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
$InstallBtn.Tag     = [pscustomobject]@{ Normal = $btnPriNorm;   Hover = $btnPriHov;   Pressed = $btnPriPress }
$RestoreBtn.Tag     = [pscustomobject]@{ Normal = $btnSecNorm;   Hover = $btnSecHov;   Pressed = $btnSecPress }
$ModalBrowseBtn.Tag = [pscustomobject]@{ Normal = $btnResultYesNorm; Hover = $btnResultYesHov; Pressed = $btnResultYesPress }
$ModalManualBtn.Tag = [pscustomobject]@{ Normal = $btnResultNoNorm;  Hover = $btnResultNoHov;  Pressed = $btnResultNoPress }
$ResultCloseBtn.Tag = [pscustomobject]@{ Normal = $btnResultClsNorm; Hover = $btnResultClsHov; Pressed = $btnResultClsPress }
$ResultOkBtn.Tag    = [pscustomobject]@{ Normal = $btnResultOkNorm;  Hover = $btnResultOkHov;  Pressed = $btnResultOkPress }
$ResultYesBtn.Tag   = [pscustomobject]@{ Normal = $btnResultYesNorm; Hover = $btnResultYesHov; Pressed = $btnResultYesPress }
$ResultNoBtn.Tag    = [pscustomobject]@{ Normal = $btnResultNoNorm;  Hover = $btnResultNoHov;  Pressed = $btnResultNoPress }

foreach ($glassBtn in @(
    $CloseBtn, $ConflictsBtn, $InstallBtn, $RestoreBtn,
    $ModalCloseBtn, $ModalBrowseBtn, $ModalManualBtn,
    $ResultCloseBtn, $ResultOkBtn, $ResultYesBtn, $ResultNoBtn
)) {
    [LiquidWaterManager]::Attach($glassBtn, $glassBtn.Tag.Normal, $glassBtn.Tag.Hover, $glassBtn.Tag.Pressed)
}

$InstallUiState = @{
    Win                  = $win
    WinGlassShell        = $WinGlassShell
    BrushConv            = (New-Object System.Windows.Media.BrushConverter)
    InChildDialog        = $false
    IsClosing            = $false
    Worker               = $null
    StatusWorker         = $null
    PendingStatusRefresh = $false
    ConflictWorker       = $null
    ResultOnYes          = $null
    RefreshAfterModal    = $false
    PendingNotFoundModal = ((-not $explicitPath) -and (-not $detected.Found))
    ConflictScanDone     = $false
    WinOpenAnimated      = $false
    InitialStatusDone    = $false
    LastStatusTicks      = [Environment]::TickCount
    StatusTimer          = (New-Object System.Windows.Threading.DispatcherTimer)
    Timer                = (New-Object System.Windows.Threading.DispatcherTimer)
    ConflictTimer        = (New-Object System.Windows.Threading.DispatcherTimer)
    StatusDot            = $StatusDot
    StatusDotGlow        = $StatusDotGlow
    StatusText           = $StatusText
    StatusBadge          = $StatusBadge
    StatusBadgeText      = $StatusBadgeText
    StatusSubText        = $StatusSubText
    PathBox              = $PathBox
    PathEllipsis         = $PathEllipsis
    BusyBar              = $BusyBar
    InstallBtn           = $InstallBtn
    RestoreBtn           = $RestoreBtn
    BrowseBtn            = $BrowseBtn
    ConflictsBtn         = $ConflictsBtn
    ResultOverlay        = $ResultOverlay
    ResultCardShell      = $ResultCardShell
    ResultTitleText      = $ResultTitleText
    ResultMessageText    = $ResultMessageText
    ResultIconGlyph      = $ResultIconGlyph
    ResultIconBadge      = $ResultIconBadge
    ResultOkBtn          = $ResultOkBtn
    ResultYesBtn         = $ResultYesBtn
    ResultNoBtn          = $ResultNoBtn
    ResultYesText        = $ResultYesText
    ResultNoText         = $ResultNoText
    NotFoundOverlay      = $NotFoundOverlay
    NotFoundCardShell    = $NotFoundCardShell
    ModalHintText        = $ModalHintText
    ExpectedVersion      = $script:ExpectedVersion
    RegionBuilds         = $script:RegionBuilds
    RegionOriginal       = $script:RegionOriginal
    RegionPatched        = $script:RegionPatched
    AsarOriginal         = $script:AsarOriginal
    AsarRussian          = $script:AsarRussian
    AsarPrevRussian      = $script:AsarPrevRussian
    KnownRussianAsars    = $script:KnownRussianAsars
    ScriptRoot           = $PSScriptRoot
    ScriptFile           = $PSCommandPath
    WithRussian          = [bool]$WithRussian
    SkipConflictScan     = [bool]$SkipConflictScan
    GlassDllPath         = $glassDllPath
    GlassLoaded          = $glassLoaded
    GlassCacheDir        = $glassCacheDir
    CsTag                = $csTag
    WpTag                = $wpTag
    RenderScale          = $renderScale
}

$PathBox.Add_GotKeyboardFocus(({
    param($s, $e)
    $ui = $InstallUiState
    $ui.PathBox.Opacity = 1.0
    $ui.PathEllipsis.Visibility = 'Collapsed'
}).GetNewClosure())
$PathBox.Add_LostKeyboardFocus(({
    param($s, $e)
    $ui = $InstallUiState
    $ui.PathBox.Opacity = 0.0
    $ui.PathEllipsis.Visibility = 'Visible'
}).GetNewClosure())

function Hide-ResultModal {
    $ui = $InstallUiState
    $ui.ResultOnYes = $null
    $needRefresh = $ui.RefreshAfterModal
    $ui.RefreshAfterModal = $false
    [LiquidWaterManager]::AnimateModalClose($ui.ResultOverlay, $null)
    if ($needRefresh -and $null -eq $ui.Worker -and -not $ui.InChildDialog) {
        Start-LiveStatusCheck
    }
}
function Show-ResultModal([string]$Title, [string]$Message, [bool]$IsError = $false, [scriptblock]$OnYes = $null, [string]$YesText = 'Открыть и удалить', [string]$NoText = 'Позже') {
    $ui = $InstallUiState
    $ui.ResultTitleText.Text = $Title
    $ui.ResultMessageText.Text = $Message
    $ui.ResultIconGlyph.Text = if ($IsError) { '!' } else { '✓' }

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
    $ui.ResultIconBadge.Background = $badgeBrush

    $ui.ResultOnYes = $OnYes
    if ($null -ne $OnYes) {
        $ui.ResultOkBtn.Visibility = 'Collapsed'
        $ui.ResultYesBtn.Visibility = 'Visible'
        $ui.ResultNoBtn.Visibility = 'Visible'
        $ui.ResultYesText.Text = $YesText
        $ui.ResultNoText.Text = $NoText
    } else {
        $ui.ResultOkBtn.Visibility = 'Visible'
        $ui.ResultYesBtn.Visibility = 'Collapsed'
        $ui.ResultNoBtn.Visibility = 'Collapsed'
    }
    [LiquidWaterManager]::AnimateModalOpen($ui.ResultOverlay, $ui.ResultCardShell)
}

$ResultCloseBtn.Add_Click(({ Hide-ResultModal }).GetNewClosure())
$ResultOkBtn.Add_Click(({ Hide-ResultModal }).GetNewClosure())
$ResultNoBtn.Add_Click(({ Hide-ResultModal }).GetNewClosure())
$ResultYesBtn.Add_Click(({
    $ui = $InstallUiState
    $cb = $ui.ResultOnYes
    Hide-ResultModal
    if ($null -ne $cb) { & $cb }
}).GetNewClosure())
$win.Add_PreviewKeyDown(({
    param($s, $e)
    $ui = $InstallUiState
    if ($ui.ResultOverlay.Visibility -eq 'Visible') {
        if ($e.Key -eq [System.Windows.Input.Key]::Escape) {
            Hide-ResultModal
            $e.Handled = $true
        } elseif ($e.Key -eq [System.Windows.Input.Key]::Enter -and $null -eq $ui.ResultOnYes) {
            Hide-ResultModal
            $e.Handled = $true
        }
    }
}).GetNewClosure())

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

$DragSurface.Add_MouseLeftButtonDown(({
    $ui = $InstallUiState
    if ($_.Handled -or
        $_.ChangedButton -ne [System.Windows.Input.MouseButton]::Left -or
        $_.ButtonState -ne [System.Windows.Input.MouseButtonState]::Pressed) {
        return
    }
    if (Test-InteractiveAncestor $_.OriginalSource) { return }
    try { $ui.Win.DragMove() } catch {}
}).GetNewClosure())
$CloseBtn.Add_Click(({
    $ui = $InstallUiState
    if ($null -ne $ui.Worker -or $ui.IsClosing) { return }
    $ui.IsClosing = $true
    foreach ($t in @($ui.StatusTimer, $ui.ConflictTimer)) { if ($null -ne $t) { try { $t.Stop() } catch {} } }
    [LiquidWaterManager]::AnimateWindowClose($ui.WinGlassShell, $ui.Win)
}).GetNewClosure())
$win.Add_Closing(({
    param($s, $e)
    $ui = $InstallUiState
    try {
        if ($null -ne $ui.Worker) {
            $e.Cancel = $true
            return
        }
        $ui.IsClosing = $true
        foreach ($t in @($ui.StatusTimer, $ui.ConflictTimer, $ui.Timer)) {
            if ($null -ne $t) { try { $t.Stop() } catch {} }
        }
        foreach ($wk in @($ui.StatusWorker, $ui.ConflictWorker)) {
            if ($null -ne $wk) {
                [LiquidWaterManager]::DisposeWorkerAsync($wk.Ps, $wk.Pool)
            }
        }
        $ui.StatusWorker = $null
        $ui.ConflictWorker = $null
    } catch {}
}).GetNewClosure())

function Set-StatusView([string]$DotHex, [string]$Title, [string]$SubText, [string]$Badge = '', [string]$BadgeTone = 'ok', [bool]$WarnSub = $false) {
    $ui = $InstallUiState
    if ($null -eq $ui -or $null -eq $ui.BrushConv) { return }
    $bc = $ui.BrushConv
    $ui.StatusDot.Fill = $bc.ConvertFromString($DotHex)
    if ($null -ne $ui.StatusDotGlow) {
        $ui.StatusDotGlow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString($DotHex)
    }
    $ui.StatusText.Text = $Title
    $ui.StatusSubText.Text = $SubText
    $ui.StatusSubText.Foreground = $bc.ConvertFromString($(if ($WarnSub) { '#FFD166' } else { '#A8D8ECFF' }))
    if ([string]::IsNullOrWhiteSpace($Badge)) {
        $ui.StatusBadge.Visibility = 'Collapsed'
    } else {
        switch ($BadgeTone) {
            'neutral' {
                $ui.StatusBadge.Background = $bc.ConvertFromString('#1EFFFFFF')
                $ui.StatusBadge.BorderBrush = $bc.ConvertFromString('#38FFFFFF')
                $ui.StatusBadgeText.Foreground = $bc.ConvertFromString('#DCEEFF')
            }
            'warn' {
                $ui.StatusBadge.Background = $bc.ConvertFromString('#2EFF9F0A')
                $ui.StatusBadge.BorderBrush = $bc.ConvertFromString('#47FF9F0A')
                $ui.StatusBadgeText.Foreground = $bc.ConvertFromString('#FFB340')
            }
            default {
                $ui.StatusBadge.Background = $bc.ConvertFromString('#2230D158')
                $ui.StatusBadge.BorderBrush = $bc.ConvertFromString('#4D30D158')
                $ui.StatusBadgeText.Foreground = $bc.ConvertFromString('#86F4A3')
            }
        }
        $ui.StatusBadgeText.Text = $Badge
        $ui.StatusBadge.Visibility = 'Visible'
    }
}

function Apply-StatusResult($st) {
    $ui = $InstallUiState
    if ($null -eq $ui) { return }
    $ui.LastStatusTicks = [Environment]::TickCount
    if ($st.Ok) {
        $isRun = if ($null -ne $st.Running) { [bool]$st.Running } else { (@(Get-RunningAntigravityProcesses $ui.PathBox.Text.Trim())).Count -gt 0 }
        $dotHex = if ($isRun) { '#FF9F0A' } elseif ($st.BadgeTone -eq 'ok') { '#30D158' } else { '#64D2FF' }
        $subMsg = if ($isRun) { 'Antigravity сейчас запущен — закройте перед изменением' } else { 'Закройте Antigravity перед внесением изменений' }
        $titleText = if (-not [string]::IsNullOrWhiteSpace($st.Title)) { $st.Title } else { $st.Text }
        Set-StatusView $dotHex $titleText $subMsg ([string]$st.Badge) ([string]$st.BadgeTone) $isRun
    } else {
        Set-StatusView '#FF9F0A' 'Требуется внимание' $st.Text '' 'warn' $false
    }
}

function Update-LiveStatus {
    $ui = $InstallUiState
    Apply-StatusResult (Get-InstallStatus $ui.PathBox.Text.Trim() ([bool]$ui.WithRussian) $true)
}

$InstallUiState.StatusTimer.Interval = [TimeSpan]::FromMilliseconds(60)
$InstallUiState.StatusTimer.Add_Tick(({
    $ui = $InstallUiState
    try {
        if ($null -eq $ui.StatusWorker -or -not $ui.StatusWorker.Handle.IsCompleted) { return }
        $ui.StatusTimer.Stop()
        $sw = $ui.StatusWorker
        $ui.StatusWorker = $null
        try {
            $out = $sw.Ps.EndInvoke($sw.Handle)
            $res = $out | Select-Object -Last 1
            if ($null -eq $ui.Worker -and $null -ne $res -and -not $ui.InChildDialog) { Apply-StatusResult $res }
        } catch {} finally {
            try { $sw.Ps.Dispose() } catch {}
            try { $sw.Pool.Close() } catch {}
            try { $sw.Pool.Dispose() } catch {}
        }
        if ($ui.PendingStatusRefresh -and $null -eq $ui.Worker -and -not $ui.InChildDialog) {
            $ui.PendingStatusRefresh = $false
            Start-LiveStatusCheck
        }
    } catch {}
}).GetNewClosure())

$script:StatusHelperScript = @(
    (Get-Item Function:\Get-FileSha256).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Select-RegionBuild).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Test-AppTarget).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Get-RunningAntigravityProcesses).ScriptBlock.Ast.Extent.Text,
    (Get-Item Function:\Get-InstallStatus).ScriptBlock.Ast.Extent.Text
) -join "`r`n"

function Start-LiveStatusCheck {
    $ui = $InstallUiState
    if ($null -eq $ui -or $null -ne $ui.Worker -or $ui.InChildDialog) { return }
    if ($null -ne $ui.StatusWorker) {
        $ui.PendingStatusRefresh = $true
        return
    }
    $curPath = $ui.PathBox.Text.Trim()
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
        }).AddArgument($script:StatusHelperScript).AddArgument($ui.ExpectedVersion).AddArgument($ui.RegionBuilds).AddArgument($ui.RegionOriginal).AddArgument($ui.RegionPatched).AddArgument($ui.AsarOriginal).AddArgument($ui.AsarRussian).AddArgument($ui.AsarPrevRussian).AddArgument($curPath).AddArgument([bool]$ui.WithRussian).AddArgument($ui.KnownRussianAsars)
        $handle = $ps.BeginInvoke()
        $ui.StatusWorker = @{ Ps = $ps; Pool = $pool; Handle = $handle }
        $ui.StatusTimer.Start()
    } catch {
        Update-LiveStatus
    }
}

Set-StatusView '#64D2FF' "Antigravity $($script:ExpectedVersion)" 'Проверка состояния Antigravity…' '' 'neutral' $false
$PathBox.Add_LostFocus(({
    $ui = $InstallUiState
    try {
        if ($null -eq $ui.Worker -and -not $ui.InChildDialog) { Start-LiveStatusCheck }
    } catch {}
}).GetNewClosure())
$win.Add_Activated(({
    $ui = $InstallUiState
    try {
        if ($ui.InChildDialog) { return }
        if ($null -eq $ui.Worker -and $ui.ResultOverlay.Visibility -ne 'Visible' -and $ui.NotFoundOverlay.Visibility -ne 'Visible') {
            if (([Environment]::TickCount - $ui.LastStatusTicks) -gt 10000) {
                Start-LiveStatusCheck
            }
        }
    } catch {}
}).GetNewClosure())

function Select-AntigravityFolder {
    $ui = $InstallUiState
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Выберите папку с установленным Antigravity (где находится Antigravity.exe)'
    $dlg.ShowNewFolderButton = $false
    $cur = $ui.PathBox.Text.Trim()
    if (-not [string]::IsNullOrWhiteSpace($cur) -and (Test-Path -LiteralPath $cur)) {
        $dlg.SelectedPath = $cur
    } else {
        $progDir = Join-Path $env:LOCALAPPDATA 'Programs'
        if (Test-Path -LiteralPath $progDir) { $dlg.SelectedPath = $progDir }
    }
    $owner = New-Object Win32WindowOwner((New-Object System.Windows.Interop.WindowInteropHelper($ui.Win)).Handle)
    $result = $dlg.ShowDialog($owner)
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        $picked = $dlg.SelectedPath
        $normalized = Resolve-AntigravityDirCandidate $picked
        if (-not [string]::IsNullOrWhiteSpace($normalized)) { $picked = $normalized }
        $ui.PathBox.Text = $picked
        Set-StatusView '#64D2FF' "Antigravity $($ui.ExpectedVersion)" 'Проверка состояния Antigravity…' '' 'neutral' $false
        Start-LiveStatusCheck
        return $picked
    }
    return $null
}

$BrowseBtn.Add_Click(({
    $ui = $InstallUiState
    if (-not $ui.BrowseBtn.IsEnabled) { return }
    [void](Select-AntigravityFolder)
}).GetNewClosure())

function Open-ConflictsDialog([bool]$AutoSelect = $false, [bool]$ElevateIfPossible = $false) {
    $ui = $InstallUiState
    $conflicts = Join-Path $ui.ScriptRoot 'Conflicts.ps1'
    if (!(Test-Path -LiteralPath $conflicts)) {
        Show-ResultModal 'Проверка недоступна' 'Файл проверки старых модов (Conflicts.ps1) не найден.' $true
        return
    }
    $curPath = $ui.PathBox.Text.Trim().TrimEnd('\')
    if (-not $ElevateIfPossible) {
        $ui.InChildDialog = $true
        try {
            $execArgs = @{ OwnerWindow = $ui.Win; AppPath = $curPath; EngineDll = $ui.GlassDllPath }
            if ($AutoSelect) { $execArgs['AutoSelect'] = $true }
            & $conflicts @execArgs
            return
        } catch {
            # Fallback to child process if in-process launch throws
        } finally {
            $ui.InChildDialog = $false
            $ui.LastStatusTicks = [Environment]::TickCount
        }
    }
    $argsList = @('-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', "`"$conflicts`"")
    if ($AutoSelect) { $argsList += '-AutoSelect' }
    if (-not [string]::IsNullOrWhiteSpace($curPath)) {
        $argsList += @('-AppPath', "`"$curPath`"")
    }
    if ($ui.GlassLoaded -and (Test-Path -LiteralPath $ui.GlassDllPath)) {
        $argsList += @('-EngineDll', "`"$($ui.GlassDllPath)`"")
    }
    if ($ElevateIfPossible) {
        try {
            Start-Process -FilePath 'powershell.exe' -ArgumentList $argsList -Verb RunAs -WindowStyle Hidden
            return
        } catch {}
    }
    Start-Process -FilePath 'powershell.exe' -ArgumentList $argsList -WindowStyle Hidden
}

$ConflictsBtn.Add_Click(({
    $ui = $InstallUiState
    if (-not $ui.ConflictsBtn.IsEnabled) { return }
    Open-ConflictsDialog $false $false
}).GetNewClosure())

$ModalCloseBtn.Add_Click(({
    $ui = $InstallUiState
    if ($ui.IsClosing) { return }
    $ui.IsClosing = $true
    foreach ($t in @($ui.StatusTimer, $ui.ConflictTimer)) { if ($null -ne $t) { try { $t.Stop() } catch {} } }
    [LiquidWaterManager]::AnimateWindowClose($ui.WinGlassShell, $ui.Win)
}).GetNewClosure())
$ModalManualBtn.Add_Click(({
    $ui = $InstallUiState
    [LiquidWaterManager]::AnimateModalClose($ui.NotFoundOverlay, $null)
    $ui.PathBox.Focus()
}).GetNewClosure())
$ModalBrowseBtn.Add_Click(({
    $ui = $InstallUiState
    $picked = Select-AntigravityFolder
    if ([string]::IsNullOrWhiteSpace($picked)) { return }
    if (Test-AntigravityDir $picked) {
        $ui.ModalHintText.Visibility = 'Collapsed'
        [LiquidWaterManager]::AnimateModalClose($ui.NotFoundOverlay, $null)
    } else {
        $ui.ModalHintText.Text = "В выбранной папке ($picked) не найдена установка Antigravity. Выберите папку с Antigravity.exe."
        $ui.ModalHintText.Visibility = 'Visible'
    }
}).GetNewClosure())

$InstallUiState.Timer.Interval = [TimeSpan]::FromMilliseconds(80)

function Set-Busy([bool]$busy) {
    $ui = $InstallUiState
    $ui.InstallBtn.IsEnabled = -not $busy
    $ui.RestoreBtn.IsEnabled = -not $busy
    $ui.BrowseBtn.IsEnabled = -not $busy
    $ui.ConflictsBtn.IsEnabled = -not $busy
    $ui.PathBox.IsReadOnly = $busy
    $ui.BusyBar.Visibility = if ($busy) { 'Visible' } else { 'Collapsed' }
}

$InstallUiState.Timer.Add_Tick(({
    $ui = $InstallUiState
    try {
        if ($null -eq $ui.Worker -or -not $ui.Worker.Handle.IsCompleted) { return }
        $ui.Timer.Stop()
        $w = $ui.Worker
        $ui.Worker = $null
        Set-Busy $false
        try {
            $out = $w.Ps.EndInvoke($w.Handle)
            $msg = ($out | Select-Object -Last 1)
            if ([string]::IsNullOrWhiteSpace($msg)) { $msg = 'Операция завершена.' }
            Set-StatusView '#30D158' 'Готово' $msg '' 'ok' $false
            $ui.LastStatusTicks = [Environment]::TickCount
            $ui.RefreshAfterModal = $true
            Show-ResultModal 'Готово' $msg $false
        } catch {
            $errMsg = $_.Exception.InnerException.Message
            if ([string]::IsNullOrWhiteSpace($errMsg)) { $errMsg = $_.Exception.Message }
            Set-StatusView '#FF453A' 'Ошибка операции' $errMsg '' 'warn' $true
            $ui.LastStatusTicks = [Environment]::TickCount
            Show-ResultModal 'Не удалось выполнить действие' $errMsg $true
        } finally {
            try { $w.Ps.Dispose() } catch {}
            try { $w.Pool.Close() } catch {}
            try { $w.Pool.Dispose() } catch {}
        }
    } catch {}
}).GetNewClosure())

function Start-Action([bool]$rollback) {
    $ui = $InstallUiState
    if ($null -ne $ui.Worker -or $ui.IsClosing) { return }
    if ($null -ne $ui.StatusWorker) {
        $ui.StatusTimer.Stop()
        $sw = $ui.StatusWorker
        $ui.StatusWorker = $null
        $ui.PendingStatusRefresh = $false
        [LiquidWaterManager]::DisposeWorkerAsync($sw.Ps, $sw.Pool)
    }
    $chosen = $ui.PathBox.Text.Trim()
    Set-Busy $true
    $opMsg = if ($rollback) { 'Восстановление исходных файлов…' } elseif ($ui.WithRussian) { 'Проверка файлов и сборка русского перевода…' } else { 'Применение регионального патча…' }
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
        }).AddArgument($ui.ScriptFile).AddArgument($chosen).AddArgument([bool]$ui.WithRussian).AddArgument($rollback)

        $handle = $ps.BeginInvoke()
        $ui.Worker = @{ Ps = $ps; Pool = $pool; Handle = $handle }
        $ui.Timer.Start()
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
    $ui = $InstallUiState
    if ($null -ne $ui.Worker -or $ui.IsClosing) { return }
    $chosen = $ui.PathBox.Text.Trim()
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

$InstallBtn.Add_Click(({ Request-Action $false }).GetNewClosure())
$RestoreBtn.Add_Click(({ Request-Action $true }).GetNewClosure())

$InstallUiState.ConflictTimer.Interval = [TimeSpan]::FromMilliseconds(120)
$InstallUiState.ConflictTimer.Add_Tick(({
    $ui = $InstallUiState
    try {
        if ($null -eq $ui.ConflictWorker -or -not $ui.ConflictWorker.Handle.IsCompleted) { return }
        $ui.ConflictTimer.Stop()
        $cw = $ui.ConflictWorker
        $ui.ConflictWorker = $null
        try {
            $jsonText = ($cw.Ps.EndInvoke($cw.Handle) | Out-String)
            $scan = $jsonText | ConvertFrom-Json
            $candidates = if ($scan -and $scan.Candidates) { @($scan.Candidates) } else { @() }
            if ($candidates.Count -gt 0 -and -not $ui.IsClosing -and -not $ui.InChildDialog -and $ui.ResultOverlay.Visibility -ne 'Visible' -and $ui.NotFoundOverlay.Visibility -ne 'Visible' -and $null -eq $ui.Worker) {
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
            try { $cw.Ps.Dispose() } catch {}
            try { $cw.Pool.Close() } catch {}
            try { $cw.Pool.Dispose() } catch {}
        }
    } catch {}
}).GetNewClosure())

$win.Add_ContentRendered(({
    $ui = $InstallUiState
    if (-not $ui.WinOpenAnimated) {
        $ui.WinOpenAnimated = $true
        [LiquidWaterManager]::AnimateSurfaceOpen($ui.WinGlassShell, 0.93, 14.0, 260)
        if ($ui.PendingNotFoundModal) {
            $ui.PendingNotFoundModal = $false
            [LiquidWaterManager]::AnimateModalOpen($ui.NotFoundOverlay, $ui.NotFoundCardShell)
        }
    }
    if (-not $ui.InitialStatusDone) {
        $ui.InitialStatusDone = $true
        Start-LiveStatusCheck
        $confWarmPath = Join-Path $ui.GlassCacheDir ("TexCache_Conflicts_" + $ui.CsTag + "_" + $ui.WpTag + "_780x560_" + ([int][Math]::Round($ui.RenderScale * 100)).ToString() + ".bin")
        [LiquidGlassRenderer]::WarmConflictsCacheAsync(780, 560, $ui.RenderScale, $ui.ScriptRoot, $confWarmPath)
    }
    if ($ui.SkipConflictScan -or $ui.ConflictScanDone) { return }
    $ui.ConflictScanDone = $true
    $conflicts = Join-Path $ui.ScriptRoot 'Conflicts.ps1'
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
        }).AddArgument($conflicts).AddArgument($ui.PathBox.Text.Trim())
        $handle = $ps.BeginInvoke()
        $ui.ConflictWorker = @{ Ps = $ps; Pool = $pool; Handle = $handle }
        $ui.ConflictTimer.Start()
    } catch {}
}).GetNewClosure())

$win.Add_Closed(({
    $ui = $InstallUiState
    try {
        [LiquidWaterManager]::Detach(
            $CloseBtn, $ConflictsBtn, $InstallBtn, $RestoreBtn,
            $ModalCloseBtn, $ModalBrowseBtn, $ModalManualBtn,
            $ResultCloseBtn, $ResultOkBtn, $ResultYesBtn, $ResultNoBtn
        )
        [LiquidWaterManager]::CleanupWindow($ui.Win, $ui.ResultOverlay, $ui.NotFoundOverlay)
    } catch {}
}).GetNewClosure())

[void]$win.ShowDialog()
