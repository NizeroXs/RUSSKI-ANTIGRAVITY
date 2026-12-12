param(
    [switch]$WithRussian = $true,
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
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;

public class Win32WindowOwner : System.Windows.Forms.IWin32Window {
    private readonly IntPtr _hwnd;
    public Win32WindowOwner(IntPtr hwnd) { _hwnd = hwnd; }
    public IntPtr Handle { get { return _hwnd; } }
}

public static class LiquidGlassRenderer {
    // 0.0 = calm dark tint, 0.78 = luminous crystal iOS 27 dark liquid glass, 1.0 = ultra clear
    public const double GlassBalance = 0.78;
    public const double PillBleed = 8.0;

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
        double dxC = px - cx, dyC = py - cy;
        double ix = hw - r, iy = hh - r;
        if (Math.Abs(dxC) <= ix && iy > 0.0) { nx = 0.0; ny = dyC >= 0.0 ? 1.0 : -1.0; return; }
        if (Math.Abs(dyC) <= iy && ix > 0.0) { nx = dxC >= 0.0 ? 1.0 : -1.0; ny = 0.0; return; }
        const double eps = 0.70;
        double dx = SdSquircleBox(px + eps, py, cx, cy, hw, hh, r) - SdSquircleBox(px - eps, py, cx, cy, hw, hh, r);
        double dy = SdSquircleBox(px, py + eps, cx, cy, hw, hh, r) - SdSquircleBox(px, py - eps, cx, cy, hw, hh, r);
        double len = Math.Sqrt(dx * dx + dy * dy);
        if (len < 1e-6) { nx = 0.0; ny = -1.0; return; }
        nx = dx / len;
        ny = dy / len;
    }

    private static readonly ParallelOptions _parOpts = new ParallelOptions {
        MaxDegreeOfParallelism = Math.Max(1, Environment.ProcessorCount)
    };
    private static ParallelOptions ParallelOpts() { return _parOpts; }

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
        const int tileW = 16;
        int tiles = (w + tileW - 1) / tileW;
        Parallel.For(0, tiles, ParallelOpts(), tile => {
            int xStart = tile * tileW;
            int xEnd = Math.Min(w, xStart + tileW);
            int cols = xEnd - xStart;
            int chanCount = cols * 3;
            double[] sums = new double[chanCount];
            int cOff = xStart * 3;
            for (int i = -radius; i <= radius; i++) {
                int cy = i < 0 ? 0 : (i >= h ? h - 1 : i);
                int idx = cy * stride + cOff;
                for (int k = 0; k < chanCount; k++) sums[k] += src[idx + k];
            }
            for (int y = 0; y < h; y++) {
                int o = y * stride + cOff;
                int yAdd = y + radius + 1; if (yAdd >= h) yAdd = h - 1;
                int ySub = y - radius; if (ySub < 0) ySub = 0;
                int iAdd = yAdd * stride + cOff;
                int iSub = ySub * stride + cOff;
                for (int k = 0; k < chanCount; k++) {
                    dst[o + k] = (float)(sums[k] * inv);
                    sums[k] += src[iAdd + k] - src[iSub + k];
                }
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
                                    // Soft-knee peak compression so vibrant Earth glows cleanly without blowing out glass cards or typography
                                    double lum = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf;
                                    double exp = 0.84;
                                    if (lum > 125.0) {
                                        exp /= (1.0 + ((lum - 125.0) / 130.0) * 0.50);
                                    }
                                    rf *= exp; gf *= exp; bf *= exp;

                                    double l2 = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf;
                                    rf = l2 + (rf - l2) * 1.10;
                                    gf = l2 + (gf - l2) * 1.10;
                                    bf = l2 + (bf - l2) * 1.10;

                                    double vNorm = (double)y / Math.Max(1, h - 1);
                                    double topDim = (1.0 - SmoothStep(0.0, 0.18, vNorm)) * 0.22;
                                    double botScrim = SmoothStep(0.70, 0.96, vNorm) * 0.84;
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

    // Ported from shayann07/liquidglass (Apache-2.0): 4-tap detail cross & convex bevel slope
    private static void DetailCross4(float[] rawBg, int pw, int ph, double x, double y, double r,
        out double dr, out double dg, out double db) {
        double r0, g0, b0, r1, g1, b1, r2, g2, b2, r3, g3, b3;
        SampleRgb(rawBg, pw, ph, x + r, y, out r0, out g0, out b0);
        SampleRgb(rawBg, pw, ph, x - r, y, out r1, out g1, out b1);
        SampleRgb(rawBg, pw, ph, x, y + r, out r2, out g2, out b2);
        SampleRgb(rawBg, pw, ph, x, y - r, out r3, out g3, out b3);
        dr = 0.25 * (r0 + r1 + r2 + r3);
        dg = 0.25 * (g0 + g1 + g2 + g3);
        db = 0.25 * (b0 + b1 + b2 + b3);
    }

    private static double BevelSlope4(double e) {
        double u = 1.0 - Clamp01(0.002 + e * 0.996);
        double u3 = u * u * u;
        double u4 = u3 * u;
        return u3 / Math.Pow(Math.Max(1.0 - u4, 1e-4), 0.75);
    }

    private static double SnellShift(double slope, double ior) {
        double inv = 1.0 / Math.Sqrt(1.0 + slope * slope);
        double si = slope * inv;
        double ci = inv;
        double st = si / Math.Max(ior, 1.0001);
        double ct = Math.Sqrt(Math.Max(1.0 - st * st, 0.0));
        return (si * ct - ci * st) / Math.Max(ci * ct + si * st, 1e-4);
    }

    // Ported from lzq20121022-tech/the-best-liquid-glass (MIT) & shayann07/liquidglass (Apache-2.0):
    // Content-tinted OKLab specular glare so highlights glow with Earth's blue/gold colors instead of chalky grey.
    private static void ApplyOklabGlare(ref double rr, ref double gg, ref double bb, double glare) {
        if (glare <= 0.001) return;
        double rLin = Clamp01(rr / 255.0); rLin = rLin * rLin;
        double gLin = Clamp01(gg / 255.0); gLin = gLin * gLin;
        double bLin = Clamp01(bb / 255.0); bLin = bLin * bLin;

        double l = 0.4122214708 * rLin + 0.5363325363 * gLin + 0.0514459929 * bLin;
        double m = 0.2119034982 * rLin + 0.6806995451 * gLin + 0.1073969566 * bLin;
        double s = 0.0883024619 * rLin + 0.2817188376 * gLin + 0.6299787005 * bLin;

        double l_ = Math.Pow(Math.Max(l, 0.0), 1.0 / 3.0);
        double m_ = Math.Pow(Math.Max(m, 0.0), 1.0 / 3.0);
        double s_ = Math.Pow(Math.Max(s, 0.0), 1.0 / 3.0);

        double L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_;
        double A = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_;
        double B = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_;

        L = Math.Min(1.04, L + (1.0 - L) * 0.86 * glare);
        double cScale = 1.0 + 1.28 * glare;
        A *= cScale; B *= cScale;

        double ll_ = L + 0.3963377774 * A + 0.2158037573 * B;
        double mm_ = L - 0.1055613458 * A - 0.0638541728 * B;
        double ss_ = L - 0.0894841775 * A - 1.2914855480 * B;

        double l3 = ll_ * ll_ * ll_;
        double m3 = mm_ * mm_ * mm_;
        double s3 = ss_ * ss_ * ss_;

        double ro = Clamp01(4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3);
        double go = Clamp01(-1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3);
        double bo = Clamp01(-0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3);

        rr = Math.Sqrt(ro) * 255.0;
        gg = Math.Sqrt(go) * 255.0;
        bb = Math.Sqrt(bo) * 255.0;

        double specWhite = glare * glare * 0.30;
        rr = rr * (1.0 - specWhite) + 255.0 * specWhite;
        gg = gg * (1.0 - specWhite) + 255.0 * specWhite;
        bb = bb * (1.0 - specWhite) + 255.0 * specWhite;
    }

    // Core iOS 27 Liquid Glass pixel shader combining:
    // - Two-kernel blur + dark mode tone curve (onlymoein/liquidglass, shayann07/liquidglass)
    // - Convex squircle bevel + Snell refraction + edge-only prism dispersion (the-best-liquid-glass)
    // - Internal contact thickness shadow + content-tinted OKLab specular rim (NO uniform grey border)
    // - iOS 27 dark outerContour on unlit sides (shayann07/liquidglass, iyinchao/liquid-glass-studio)
    private static void RenderGlassPixel(float[] sharpBg, float[] blurBg, int pw, int ph, double x, double y,
        double d, double nx, double ny, double vy, double scale,
        double bevel, double refractPx, double chromaPx,
        double fineShare, double detailLift, double ior,
        double tintR, double tintG, double tintB,
        double botTintR, double botTintG, double botTintB, double tintAlpha,
        double liftOverBlack, double specBoost, double satBoost, double contactDark,
        double maxBodyLum,
        out double rOut, out double gOut, out double bOut) {

        double depthIn = -d;
        double e = Clamp01(depthIn / bevel);
        double rimPresence = SmoothStep(0.0, 1.3 * scale, depthIn);
        double slope = BevelSlope4(e);
        double maxSlope = BevelSlope4(0.0);
        double bend = SnellShift(slope * 0.55, ior) / Math.Max(SnellShift(maxSlope * 0.55, ior), 1e-4);
        bend *= (1.0 - SmoothStep(0.65, 1.0, e)) * rimPresence;
        double safeRefract = Math.Min(refractPx, bevel * 0.44);
        double disp = safeRefract * bend;

        double sx = x - nx * disp;
        double sy = y - ny * disp;

        // Edge-only prism dispersion strictly on the outer bevel bend
        double rimZone = Math.Pow(Clamp01(1.0 - e / 0.34), 1.80) * rimPresence;
        double ch = chromaPx * rimZone;
        double dmy1, dmy2;

        double rr, gg, bb;
        if (ch > 0.02) {
            double rS, gS, bS;
            SampleRgb(sharpBg, pw, ph, sx - nx * ch, sy - ny * ch, out rS, out dmy1, out dmy2);
            SampleRgb(sharpBg, pw, ph, sx, sy, out dmy1, out gS, out dmy2);
            SampleRgb(sharpBg, pw, ph, sx + nx * ch, sy + ny * ch, out dmy1, out dmy2, out bS);

            double rB, gB, bB;
            SampleRgb(blurBg, pw, ph, sx - nx * ch * 0.45, sy - ny * ch * 0.45, out rB, out dmy1, out dmy2);
            SampleRgb(blurBg, pw, ph, sx, sy, out dmy1, out gB, out dmy2);
            SampleRgb(blurBg, pw, ph, sx + nx * ch * 0.45, sy + ny * ch * 0.45, out dmy1, out dmy2, out bB);

            double edgeCrisp = 0.25 + 0.50 * rimZone;
            rr = rB * (1.0 - edgeCrisp) + rS * edgeCrisp;
            gg = gB * (1.0 - edgeCrisp) + gS * edgeCrisp;
            bb = bB * (1.0 - edgeCrisp) + bS * edgeCrisp;
        } else {
            double wideR, wideG, wideB;
            SampleRgb(blurBg, pw, ph, sx, sy, out wideR, out wideG, out wideB);
            if (fineShare > 0.01) {
                double detR, detG, detB;
                DetailCross4(sharpBg, pw, ph, sx, sy, 0.42 * scale, out detR, out detG, out detB);
                rr = wideR + fineShare * (detR - wideR) + detailLift * Math.Abs(detR - wideR);
                gg = wideG + fineShare * (detG - wideG) + detailLift * Math.Abs(detG - wideG);
                bb = wideB + fineShare * (detB - wideB) + detailLift * Math.Abs(detB - wideB);
            } else {
                rr = wideR; gg = wideG; bb = wideB;
            }
        }

        // Apple iOS 27 Dark Mode vibrancy + smooth-knee adaptive luminance ceiling (guarantees WCAG legibility over bright Earth & clouds)
        double lum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
        double effSat = 1.0 + (satBoost - 1.0) * (0.62 + 0.48 * GlassBalance);
        rr = lum + (rr - lum) * effSat;
        gg = lum + (gg - lum) * effSat;
        bb = lum + (bb - lum) * effSat;
        if (rr < 0.0) rr = 0.0; if (gg < 0.0) gg = 0.0; if (bb < 0.0) bb = 0.0;

        if (maxBodyLum > 0.0) {
            double bodyLum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
            double knee = maxBodyLum * 0.58;
            if (bodyLum > knee) {
                double excess = bodyLum - knee;
                double range = Math.Max(1.0, maxBodyLum - knee);
                double compressed = knee + range * (excess / (excess + range));
                double sc = compressed / Math.Max(1.0, bodyLum);
                rr *= sc; gg *= sc; bb *= sc;
            }
        }

        double effR = tintR * (1.0 - vy) + botTintR * vy;
        double effG = tintG * (1.0 - vy) + botTintG * vy;
        double effB = tintB * (1.0 - vy) + botTintB * vy;
        double localTint = Clamp01(tintAlpha * (1.0 - 0.24 * rimZone));

        double gr, gg2, gb;
        if (tintR < 75.0 && tintB < 115.0 && tintAlpha > 0.01) {
            double bodyLum2 = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
            double spaceDark = 1.0 - SmoothStep(8.0, 82.0, bodyLum2);
            double lift = liftOverBlack * (0.32 + 0.68 * spaceDark);
            gr  = rr * (1.0 - localTint) + effR * localTint + lift * 0.86;
            gg2 = gg * (1.0 - localTint) + effG * localTint + lift * 0.94;
            gb  = bb * (1.0 - localTint) + effB * localTint + lift * 1.10;
        } else {
            // Tinted Sapphire Crystal / Apple System Blue Glass
            gr  = rr * (1.0 - localTint) + effR * localTint;
            gg2 = gg * (1.0 - localTint) + effG * localTint;
            gb  = bb * (1.0 - localTint) + effB * localTint;
        }

        // Subtle internal optical thickness shadow just inside the bevel
        if (contactDark > 0.001 && depthIn > 0.0 && depthIn < bevel * 1.2) {
            double foldBand = Clamp01(1.0 - Math.Abs(depthIn - 1.5 * scale) / (1.8 * scale));
            double thickShade = foldBand * contactDark * (0.50 + 0.50 * nx * nx);
            gr *= (1.0 - thickShade); gg2 *= (1.0 - thickShade); gb *= (1.0 - thickShade);
        }

        // Refined convex iOS 27 upper catchlight dome (luminous top sheen without milky fog)
        double dome = Math.Exp(-vy * 5.8) * (0.048 + 0.032 * Math.Max(0.0, specBoost));
        double botBounce = Math.Exp(-(1.0 - vy) * 7.5) * 0.018;
        double sheenAll = dome + botBounce;
        gr  += (255.0 - gr)  * sheenAll;
        gg2 += (255.0 - gg2) * sheenAll;
        gb  += (255.0 - gb)  * sheenAll;

        // Crisp directional crystal specular hairline in OKLab (studio light from top-left + subtle bottom-right bounce)
        double topLight = Clamp01((-nx * 0.32 - ny * 0.95));
        double botLight = Clamp01((nx * 0.32 + ny * 0.95));
        double facing = Math.Pow(topLight, 2.2) * 0.92 + Math.Pow(botLight, 2.6) * 0.34;
        double geoRim = Math.Exp(-depthIn / Math.Max(0.75 * scale, 0.72));
        double bendGlow = SmoothStep(-bevel * 0.45, -0.3 * scale, d) * 0.16;
        double gla = Clamp01((geoRim * (0.035 + (0.62 + Math.Max(0.0, specBoost) * 0.24) * facing) + bendGlow * facing));
        ApplyOklabGlare(ref gr, ref gg2, ref gb, gla);

        rOut = gr; gOut = gg2; bOut = gb;
    }

    // Refined iOS 27 dark outerContour right outside the perimeter (subtle optical separation, never a heavy black stroke)
    private static double OuterContourAlpha(double d, double nx, double ny, double scale, double strength) {
        double band = Clamp01(1.0 - Math.Abs(d - 0.25 * scale) / (0.75 * scale));
        if (band <= 0.001) return 0.0;
        double lDot = nx * 0.32 + ny * 0.95;
        double side = Math.Pow(Math.Max(0.0, 1.0 - Math.Abs(lDot)), 0.80);
        return Clamp01(band * strength * (0.28 + 0.72 * side));
    }

    public static BitmapSource RenderScene(int width, int height, double scale,
        float[] rawBg, float[] wideBg,
        double winX, double winY, double winW, double winH, double winR,
        double cardX, double cardY, double cardW, double cardH, double cardR,
        double pathX, double pathY, double pathW, double pathH, double pathR,
        double statusX, double statusY, double statusW, double statusH, double statusR,
        double vpnX, double vpnY, double vpnW, double vpnH, double vpnR) {
        float[] unusedComposite;
        return RenderSceneWithComposite(width, height, scale, rawBg, wideBg,
            winX, winY, winW, winH, winR,
            cardX, cardY, cardW, cardH, cardR,
            pathX, pathY, pathW, pathH, pathR,
            statusX, statusY, statusW, statusH, statusR,
            vpnX, vpnY, vpnW, vpnH, vpnR, out unusedComposite);
    }

    public static BitmapSource RenderSceneWithComposite(int width, int height, double scale,
        float[] rawBg, float[] wideBg,
        double winX, double winY, double winW, double winH, double winR,
        double cardX, double cardY, double cardW, double cardH, double cardR,
        double pathX, double pathY, double pathW, double pathH, double pathR,
        double statusX, double statusY, double statusW, double statusH, double statusR,
        double vpnX, double vpnY, double vpnW, double vpnH, double vpnR,
        out float[] sceneComposite) {

        int pw = (int)Math.Round(width * scale);
        int ph = (int)Math.Round(height * scale);
        byte[] outBytes = new byte[pw * ph * 4];
        float[] compRgb = new float[pw * ph * 3];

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
                int bIdx = (y * pw + x) * 3;
                if (dw > 16.0 * scale) {
                    outBytes[pIdx] = 0; outBytes[pIdx + 1] = 0; outBytes[pIdx + 2] = 0; outBytes[pIdx + 3] = 0;
                    compRgb[bIdx] = rawBg[bIdx]; compRgb[bIdx + 1] = rawBg[bIdx + 1]; compRgb[bIdx + 2] = rawBg[bIdx + 2];
                    continue;
                }
                if (dw > 0.5) {
                    double sh = Math.Exp(-dw / (6.0 * scale)) * 0.62;
                    outBytes[pIdx] = 0; outBytes[pIdx + 1] = 0; outBytes[pIdx + 2] = 0;
                    outBytes[pIdx + 3] = (byte)Math.Round(Clamp01(sh) * 255.0);
                    compRgb[bIdx] = rawBg[bIdx]; compRgb[bIdx + 1] = rawBg[bIdx + 1]; compRgb[bIdx + 2] = rawBg[bIdx + 2];
                    continue;
                }

                double winMask = Clamp01(0.5 - dw);
                double r = rawBg[bIdx];
                double g = rawBg[bIdx + 1];
                double b = rawBg[bIdx + 2];

                // Window perimeter crystal bevel + OKLab glare + iOS 27 dark outerContour
                if (dw > -10.0 * scale) {
                    double nx, ny;
                    SquircleNormal(x, y, wCx, wCy, wHw, wHh, wRad, out nx, out ny);
                    double depthW = -dw;
                    double eW = Clamp01(depthW / (9.0 * scale));
                    double slopeW = BevelSlope4(eW);
                    double maxSlopeW = BevelSlope4(0.0);
                    double bendW = SnellShift(slopeW * 0.50, 1.42) / Math.Max(SnellShift(maxSlopeW * 0.50, 1.42), 1e-4);
                    bendW *= (1.0 - SmoothStep(0.65, 1.0, eW)) * SmoothStep(0.0, 1.2 * scale, depthW);
                    if (bendW > 0.001) {
                        double wsx = x - nx * (3.2 * scale * bendW);
                        double wsy = y - ny * (3.2 * scale * bendW);
                        double rW, gW, bW;
                        SampleRgb(rawBg, pw, ph, wsx, wsy, out rW, out gW, out bW);
                        r = r * (1.0 - bendW) + rW * bendW;
                        g = g * (1.0 - bendW) + gW * bendW;
                        b = b * (1.0 - bendW) + bW * bendW;
                    }
                    double topW = Clamp01(-nx * 0.35 - ny * 0.94);
                    double botW = Clamp01(nx * 0.35 + ny * 0.94);
                    double faceW = Math.Pow(topW, 2.0) * 0.85 + Math.Pow(botW, 2.4) * 0.32;
                    double glaW = Clamp01(Math.Exp(-depthW / Math.Max(0.95 * scale, 0.8)) * (0.03 + 0.56 * faceW));
                    ApplyOklabGlare(ref r, ref g, ref b, glaW);

                    double contourW = OuterContourAlpha(dw, nx, ny, scale, 0.28);
                    if (contourW > 0.001) {
                        r *= (1.0 - contourW); g *= (1.0 - contourW); b *= (1.0 - contourW);
                    }
                }

                // Optional inner card frame
                if (cardW > 0.0 && cardH > 0.0) {
                    double dc = SdSquircleBox(x, y, cCx, cCy, cHw, cHh, cRad);
                    if (dc > 0.0 && dc < 12.0 * scale) {
                        double cardShadow = Math.Exp(-dc / (4.4 * scale)) * 0.34;
                        r *= (1.0 - cardShadow); g *= (1.0 - cardShadow); b *= (1.0 - cardShadow);
                    }
                    if (dc < 1.6 * scale) {
                        double cardMask = Clamp01(0.5 - dc);
                        double nx, ny;
                        SquircleNormal(x, y, cCx, cCy, cHw, cHh, cRad, out nx, out ny);
                        double vy = Clamp01((y - (cCy - cHh)) / (2.0 * cHh));
                        if (cardMask > 0.001) {
                            double gr, gg2, gb;
                            RenderGlassPixel(rawBg, wideBg, pw, ph, x, y, dc, nx, ny, vy, scale,
                                11.0 * scale, 4.0 * scale, 0.42 * scale,
                                0.14, -0.06, 1.44,
                                15.0, 20.0, 31.0, 11.0, 15.0, 24.0, 0.48,
                                19.0, 0.10, 1.42, 0.07, 102.0,
                                out gr, out gg2, out gb);
                            r = r * (1.0 - cardMask) + gr * cardMask;
                            g = g * (1.0 - cardMask) + gg2 * cardMask;
                            b = b * (1.0 - cardMask) + gb * cardMask;
                        }
                        double cDark = OuterContourAlpha(dc, nx, ny, scale, 0.28) * (1.0 - cardMask * 0.35);
                        if (cDark > 0.001) { r *= (1.0 - cDark); g *= (1.0 - cDark); b *= (1.0 - cDark); }
                    }
                }

                // Layer 2: Flagship iOS 27 Dark Liquid Glass Content Cards (deep creamy blur + adaptive luminance clamp + crisp specular rim)
                double dIn = 1e9;
                double iCx = 0.0, iCy = 0.0, iHw = 0.0, iHh = 0.0, iRad = 1.0;
                bool isVpn = false;
                bool isPathList = false;
                if (pathW > 0.0 && pathH > 0.0) {
                    double dp = SdSquircleBox(x, y, pCx, pCy, pHw, pHh, pRad);
                    if (dp < dIn) { dIn = dp; iCx = pCx; iCy = pCy; iHw = pHw; iHh = pHh; iRad = pRad; isPathList = true; }
                }
                if (statusW > 0.0 && statusH > 0.0) {
                    double ds = SdSquircleBox(x, y, sCx, sCy, sHw, sHh, sRad);
                    if (ds < dIn) { dIn = ds; iCx = sCx; iCy = sCy; iHw = sHw; iHh = sHh; iRad = sRad; isPathList = false; }
                }
                if (vpnW > 0.0 && vpnH > 0.0) {
                    double dv = SdSquircleBox(x, y, vCx, vCy, vHw, vHh, vRad);
                    if (dv < dIn) { dIn = dv; iCx = vCx; iCy = vCy; iHw = vHw; iHh = vHh; iRad = vRad; isVpn = true; isPathList = false; }
                }
                if (dIn > 0.0 && dIn < 11.0 * scale) {
                    double inSh = Math.Exp(-dIn / (3.8 * scale)) * 0.30;
                    r *= (1.0 - inSh); g *= (1.0 - inSh); b *= (1.0 - inSh);
                }
                if (dIn < 1.6 * scale) {
                    double m = Clamp01(0.5 - dIn);
                    double nx, ny;
                    SquircleNormal(x, y, iCx, iCy, iHw, iHh, iRad, out nx, out ny);
                    double vyIn = Clamp01((y - (iCy - iHh)) / (2.0 * iHh));
                    if (m > 0.001) {
                        double ir, ig, ib;
                        double cardAlpha = isPathList ? 0.32 : (isVpn ? 0.28 : 0.26);
                        double cardCap   = isPathList ? 126.0 : (isVpn ? 132.0 : 136.0);
                        RenderGlassPixel(rawBg, wideBg, pw, ph, x, y, dIn, nx, ny, vyIn, scale,
                            11.5 * scale, 5.4 * scale, 0.72 * scale,
                            0.24, -0.05, 1.48,
                            12.0, 18.0, 34.0, 8.0, 13.0, 26.0, cardAlpha,
                            18.0, 0.28, 1.66, 0.06, cardCap,
                            out ir, out ig, out ib);
                        r = r * (1.0 - m) + ir * m;
                        g = g * (1.0 - m) + ig * m;
                        b = b * (1.0 - m) + ib * m;
                    }
                    double outDark = OuterContourAlpha(dIn, nx, ny, scale, 0.28) * (1.0 - m * 0.35);
                    if (outDark > 0.001) {
                        r *= (1.0 - outDark); g *= (1.0 - outDark); b *= (1.0 - outDark);
                    }
                }

                compRgb[bIdx] = (float)(r < 0.0 ? 0.0 : (r > 255.0 ? 255.0 : r));
                compRgb[bIdx + 1] = (float)(g < 0.0 ? 0.0 : (g > 255.0 ? 255.0 : g));
                compRgb[bIdx + 2] = (float)(b < 0.0 ? 0.0 : (b > 255.0 ? 255.0 : b));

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

        sceneComposite = compRgb;
        var bmp = BitmapSource.Create(pw, ph, 96.0 * scale, 96.0 * scale, PixelFormats.Bgra32, null, outBytes, pw * 4);
        bmp.Freeze();
        return bmp;
    }

    public static BitmapSource RenderGlassCardAt(float[] sharpBg, float[] blurBg, int sceneW, int sceneH,
        double sceneX, double sceneY, int width, int height, double cornerRadius, double scale) {
        float[] unusedComp;
        return RenderGlassCardWithComposite(sharpBg, blurBg, sceneW, sceneH, sceneX, sceneY, width, height, cornerRadius, scale, out unusedComp);
    }

    public static BitmapSource RenderGlassCardWithComposite(float[] sharpBg, float[] blurBg, int sceneW, int sceneH,
        double sceneX, double sceneY, int width, int height, double cornerRadius, double scale,
        out float[] cardComposite) {
        int pw = (int)Math.Round(width * scale);
        int ph = (int)Math.Round(height * scale);
        int sw = (int)Math.Round(sceneW * scale);
        int sh = (int)Math.Round(sceneH * scale);
        double offX = sceneX * scale;
        double offY = sceneY * scale;

        byte[] buf = new byte[pw * ph * 4];
        float[] comp = new float[pw * ph * 3];
        double cx = pw * 0.5, cy = ph * 0.5;
        double pad = 10.0 * scale;
        double hw = cx - pad, hh = cy - pad, rad = cornerRadius * scale;

        Parallel.For(0, ph, ParallelOpts(), y => {
            for (int x = 0; x < pw; x++) {
                double d = SdSquircleBox(x, y, cx, cy, hw, hh, rad);
                int idx = (y * pw + x) * 4;
                int cIdx = (y * pw + x) * 3;
                if (d > 10.0 * scale) {
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0; buf[idx + 3] = 0;
                    double br0, bg0, bb0;
                    SampleRgb(blurBg, sw, sh, offX + x, offY + y, out br0, out bg0, out bb0);
                    comp[cIdx] = (float)br0; comp[cIdx + 1] = (float)bg0; comp[cIdx + 2] = (float)bb0;
                    continue;
                }
                if (d > 0.5) {
                    double dSh = SdSquircleBox(x, y - 1.8 * scale, cx, cy, hw, hh, rad);
                    double shVal = Math.Exp(-Math.Max(0.0, dSh) / (3.8 * scale)) * 0.62;
                    if (d < 1.5 * scale) {
                        double nx0, ny0;
                        SquircleNormal(x, y, cx, cy, hw, hh, rad, out nx0, out ny0);
                        shVal = Math.Max(shVal, OuterContourAlpha(d, nx0, ny0, scale, 0.28));
                    }
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0;
                    buf[idx + 3] = (byte)Math.Round(Clamp01(shVal) * 255.0);
                    double br1, bg1, bb1;
                    SampleRgb(blurBg, sw, sh, offX + x, offY + y, out br1, out bg1, out bb1);
                    comp[cIdx] = (float)(br1 * (1.0 - shVal));
                    comp[cIdx + 1] = (float)(bg1 * (1.0 - shVal));
                    comp[cIdx + 2] = (float)(bb1 * (1.0 - shVal));
                    continue;
                }
                double mask = Clamp01(0.5 - d);
                double nx, ny;
                SquircleNormal(x, y, cx, cy, hw, hh, rad, out nx, out ny);
                double vy = Clamp01((y - pad) / Math.Max(1.0, ph - pad * 2.0));

                double gr, gg2, gb;
                RenderGlassPixel(sharpBg, blurBg, sw, sh, offX + x, offY + y, d, nx, ny, vy, scale,
                    12.5 * scale, 5.8 * scale, 0.72 * scale,
                    0.14, -0.04, 1.48,
                    20.0, 28.0, 48.0, 12.0, 18.0, 34.0, 0.52,
                    14.0, 0.30, 1.52, 0.05, 114.0, out gr, out gg2, out gb);

                comp[cIdx]     = (float)(gr  < 0.0 ? 0.0 : (gr  > 255.0 ? 255.0 : gr));
                comp[cIdx + 1] = (float)(gg2 < 0.0 ? 0.0 : (gg2 > 255.0 ? 255.0 : gg2));
                comp[cIdx + 2] = (float)(gb  < 0.0 ? 0.0 : (gb  > 255.0 ? 255.0 : gb));

                if (d > -0.5) {
                    double dSh2 = SdSquircleBox(x, y - 1.8 * scale, cx, cy, hw, hh, rad);
                    double shA = Math.Max(Math.Exp(-Math.Max(0.0, dSh2) / (3.8 * scale)) * 0.62, OuterContourAlpha(d, nx, ny, scale, 0.28));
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
        cardComposite = comp;
        var bmp = BitmapSource.Create(pw, ph, 96.0 * scale, 96.0 * scale, PixelFormats.Bgra32, null, buf, pw * 4);
        bmp.Freeze();
        return bmp;
    }

    public static BitmapSource RenderGlassPillAt(float[] sharpBg, float[] ctrlBg, int sceneW, int sceneH,
        double sceneX, double sceneY, int width, int height, double scale, int variant) {
        // variant groups: 0=pri, 1=sec, 2=toolbar/close, 3=modalPri, 4=modalSec/modalClose, 5=nestedNeutral, 6=nestedTelegram, 7=conflictsNeutral
        int pw = (int)Math.Round((width + PillBleed * 2.0) * scale);
        int ph = (int)Math.Round((height + PillBleed * 2.0) * scale);
        int sw = (int)Math.Round(sceneW * scale);
        int sh = (int)Math.Round(sceneH * scale);
        double offX = (sceneX - PillBleed) * scale;
        double offY = (sceneY - PillBleed) * scale;

        byte[] buf = new byte[pw * ph * 4];
        double cx = pw * 0.5, cy = ph * 0.5;
        double hw = width * 0.5 * scale, hh = height * 0.5 * scale, rad = hh;
        int group = variant / 3;
        int state = variant % 3; // 0=normal, 1=hover, 2=pressed
        bool isPri = (group == 0 || group == 3);
        bool isModal = (group == 3 || group == 4);

        double bevel, refractPx, chromaPx, fineShare, detailLift, ior;
        double tR, tG, tB, bR, bG, bB, tA, lift, boost, satBoost, contactDark, maxLum, contourStr;

        if (group == 0) { // Primary CTA ("Установить") — Flagship Apple System Blue Liquid Glass
            bevel = Math.Min(11.5 * scale, hh * 0.54);
            refractPx = (state == 1 ? 5.4 : 4.6) * scale;
            chromaPx = 0.90 * scale; fineShare = 0.34; detailLift = -0.05; ior = 1.48;
            tR = (state == 1 ? 34.0 : 22.0); tG = (state == 1 ? 164.0 : 150.0); tB = 255.0;
            bR = (state == 1 ? 4.0  : 0.0);  bG = (state == 1 ? 104.0 : 90.0);  bB = (state == 1 ? 238.0 : 222.0);
            tA = (state == 1 ? 0.76 : (state == 2 ? 0.58 : 0.68));
            lift = 6.0; boost = (state == 1 ? 0.48 : (state == 2 ? -0.06 : 0.28));
            satBoost = (state == 1 ? 1.62 : 1.52); contactDark = 0.05; maxLum = 148.0; contourStr = 0.22;
        } else if (group == 1) { // Secondary ("Восстановить") — Crystal iOS 27 Dark Liquid Glass
            bevel = Math.Min(11.5 * scale, hh * 0.54);
            refractPx = (state == 1 ? 5.6 : 4.8) * scale;
            chromaPx = 0.92 * scale; fineShare = 0.38; detailLift = -0.06; ior = 1.48;
            tR = (state == 1 ? 26.0 : 16.0); tG = (state == 1 ? 36.0 : 24.0); tB = (state == 1 ? 56.0 : 40.0);
            bR = (state == 1 ? 16.0 : 10.0); bG = (state == 1 ? 24.0 : 16.0); bB = (state == 1 ? 38.0 : 28.0);
            tA = (state == 1 ? 0.22 : (state == 2 ? 0.42 : 0.28));
            lift = (state == 1 ? 18.0 : 12.0); boost = (state == 1 ? 0.46 : (state == 2 ? -0.06 : 0.24));
            satBoost = (state == 1 ? 1.64 : 1.54); contactDark = 0.06; maxLum = (state == 1 ? 140.0 : 128.0); contourStr = 0.22;
        } else if (group == 2) { // Toolbar / Close floating pills ("Старые патчи", "X")
            bevel = Math.Min(10.0 * scale, hh * 0.54);
            refractPx = (state == 1 ? 5.0 : 4.2) * scale;
            chromaPx = 0.85 * scale; fineShare = 0.36; detailLift = -0.06; ior = 1.48;
            tR = (state == 1 ? 28.0 : 18.0); tG = (state == 1 ? 38.0 : 26.0); tB = (state == 1 ? 58.0 : 42.0);
            bR = (state == 1 ? 18.0 : 12.0); bG = (state == 1 ? 25.0 : 18.0); bB = (state == 1 ? 40.0 : 30.0);
            tA = (state == 1 ? 0.24 : (state == 2 ? 0.44 : 0.32));
            lift = (state == 1 ? 18.0 : 12.0); boost = (state == 1 ? 0.46 : (state == 2 ? -0.06 : 0.24));
            satBoost = (state == 1 ? 1.60 : 1.50); contactDark = 0.06; maxLum = (state == 1 ? 138.0 : 124.0); contourStr = 0.22;
        } else if (group == 3) { // Modal Primary (rendered over two-pass modalComposite)
            bevel = Math.Min(11.0 * scale, hh * 0.54);
            refractPx = (state == 1 ? 4.8 : 4.0) * scale;
            chromaPx = 0.70 * scale; fineShare = 0.22; detailLift = -0.04; ior = 1.48;
            tR = (state == 1 ? 36.0 : 24.0); tG = (state == 1 ? 164.0 : 150.0); tB = 255.0;
            bR = (state == 1 ? 6.0  : 0.0);  bG = (state == 1 ? 106.0 : 92.0);  bB = (state == 1 ? 240.0 : 224.0);
            tA = (state == 1 ? 0.78 : (state == 2 ? 0.60 : 0.72));
            lift = 6.0; boost = (state == 1 ? 0.44 : (state == 2 ? -0.06 : 0.26));
            satBoost = 1.48; contactDark = 0.05; maxLum = 142.0; contourStr = 0.20;
        } else if (group == 4) { // Modal Secondary & Modal Close — Luminous Crystal Slate over modalComposite
            bevel = Math.Min(10.0 * scale, hh * 0.54);
            refractPx = (state == 1 ? 4.6 : 3.8) * scale;
            chromaPx = 0.65 * scale; fineShare = 0.22; detailLift = -0.04; ior = 1.48;
            tR = (state == 1 ? 54.0 : 38.0); tG = (state == 1 ? 70.0 : 50.0); tB = (state == 1 ? 98.0 : 74.0);
            bR = (state == 1 ? 36.0 : 26.0); bG = (state == 1 ? 48.0 : 35.0); bB = (state == 1 ? 70.0 : 54.0);
            tA = (state == 1 ? 0.30 : (state == 2 ? 0.48 : 0.38));
            lift = (state == 1 ? 14.0 : 10.0); boost = (state == 1 ? 0.40 : (state == 2 ? -0.06 : 0.20));
            satBoost = 1.40; contactDark = 0.05; maxLum = 132.0; contourStr = 0.18;
        } else if (group == 5) { // Nested Neutral Crystal Drop ("Сайт ↗") over two-pass `through` VPN card
            bevel = Math.Min(9.5 * scale, hh * 0.54);
            refractPx = (state == 1 ? 4.8 : 4.0) * scale;
            chromaPx = 0.78 * scale; fineShare = 0.34; detailLift = -0.05; ior = 1.48;
            tR = (state == 1 ? 36.0 : 24.0); tG = (state == 1 ? 48.0 : 34.0); tB = (state == 1 ? 70.0 : 52.0);
            bR = (state == 1 ? 24.0 : 16.0); bG = (state == 1 ? 32.0 : 22.0); bB = (state == 1 ? 48.0 : 36.0);
            tA = (state == 1 ? 0.22 : (state == 2 ? 0.44 : 0.28));
            lift = (state == 1 ? 16.0 : 10.0); boost = (state == 1 ? 0.46 : (state == 2 ? -0.06 : 0.24));
            satBoost = (state == 1 ? 1.56 : 1.48); contactDark = 0.05; maxLum = 134.0; contourStr = 0.20;
        } else if (group == 6) { // Nested Ice-Blue Crystal Drop ("Telegram ↗") over two-pass `through` VPN card
            bevel = Math.Min(9.5 * scale, hh * 0.54);
            refractPx = (state == 1 ? 4.8 : 4.0) * scale;
            chromaPx = 0.78 * scale; fineShare = 0.34; detailLift = -0.05; ior = 1.48;
            tR = (state == 1 ? 38.0 : 24.0); tG = (state == 1 ? 162.0 : 148.0); tB = 255.0;
            bR = (state == 1 ? 14.0 : 4.0);  bG = (state == 1 ? 118.0 : 102.0); bB = (state == 1 ? 244.0 : 232.0);
            tA = (state == 1 ? 0.64 : (state == 2 ? 0.44 : 0.54));
            lift = (state == 1 ? 14.0 : 10.0); boost = (state == 1 ? 0.46 : (state == 2 ? -0.06 : 0.24));
            satBoost = (state == 1 ? 1.60 : 1.52); contactDark = 0.05; maxLum = 142.0; contourStr = 0.20;
        } else { // group == 7: Conflicts Secondary Footer Pills ("Выбрать доступные", "Закрыть", "Перезапустить…")
            bevel = Math.Min(10.5 * scale, hh * 0.54);
            refractPx = (state == 1 ? 4.8 : 4.0) * scale;
            chromaPx = 0.78 * scale; fineShare = 0.32; detailLift = -0.05; ior = 1.48;
            tR = (state == 1 ? 32.0 : 20.0); tG = (state == 1 ? 42.0 : 28.0); tB = (state == 1 ? 62.0 : 44.0);
            bR = (state == 1 ? 20.0 : 14.0); bG = (state == 1 ? 28.0 : 20.0); bB = (state == 1 ? 42.0 : 32.0);
            tA = (state == 1 ? 0.26 : (state == 2 ? 0.46 : 0.34));
            lift = (state == 1 ? 16.0 : 11.0); boost = (state == 1 ? 0.44 : (state == 2 ? -0.06 : 0.22));
            satBoost = 1.48; contactDark = 0.05; maxLum = (state == 1 ? 132.0 : 120.0); contourStr = 0.22;
        }

        double maxShadowDist = (PillBleed - 0.5) * scale;
        double shDecay = (isModal ? 2.8 : 2.6) * scale;
        double shPeak = isPri ? 0.36 : (isModal ? 0.28 : 0.30);

        Parallel.For(0, ph, ParallelOpts(), y => {
            for (int x = 0; x < pw; x++) {
                double d = SdSquircleBox(x, y, cx, cy, hw, hh, rad);
                int idx = (y * pw + x) * 4;
                if (d > maxShadowDist) {
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0; buf[idx + 3] = 0;
                    continue;
                }
                if (d > 0.5) {
                    double dSh = SdSquircleBox(x, y - 1.2 * scale, cx, cy, hw, hh, rad);
                    double fadeOut = 1.0 - SmoothStep(maxShadowDist * 0.55, maxShadowDist, d);
                    double shVal = Math.Exp(-Math.Max(0.0, dSh) / shDecay) * shPeak * fadeOut;
                    if (d < 1.5 * scale) {
                        double nx0, ny0;
                        SquircleNormal(x, y, cx, cy, hw, hh, rad, out nx0, out ny0);
                        shVal = Math.Max(shVal, OuterContourAlpha(d, nx0, ny0, scale, contourStr));
                    }
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0;
                    buf[idx + 3] = (byte)Math.Round(Clamp01(shVal) * 255.0);
                    continue;
                }
                double mask = Clamp01(0.5 - d);
                double nx, ny;
                SquircleNormal(x, y, cx, cy, hw, hh, rad, out nx, out ny);
                double vy = Clamp01((y - (cy - hh)) / Math.Max(1.0, 2.0 * hh));

                double gr, gg2, gb;
                RenderGlassPixel(sharpBg, ctrlBg, sw, sh, offX + x, offY + y, d, nx, ny, vy, scale,
                    bevel, refractPx, chromaPx, fineShare, detailLift, ior,
                    tR, tG, tB, bR, bG, bB, tA, lift, boost, satBoost, contactDark, maxLum,
                    out gr, out gg2, out gb);

                if (d > -0.5) {
                    double dSh2 = SdSquircleBox(x, y - 1.2 * scale, cx, cy, hw, hh, rad);
                    double shBase = Math.Exp(-Math.Max(0.0, dSh2) / shDecay) * shPeak;
                    double shA = Math.Max(shBase, OuterContourAlpha(d, nx, ny, scale, contourStr));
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

    public static BitmapSource[] RenderPillTriple(float[] sharpBg, float[] ctrlBg, int sceneW, int sceneH,
        double sceneX, double sceneY, int width, int height, double scale, int baseVariant) {
        var res = new BitmapSource[3];
        Parallel.For(0, 3, ParallelOpts(), k => {
            res[k] = RenderGlassPillAt(sharpBg, ctrlBg, sceneW, sceneH, sceneX, sceneY, width, height, scale, baseVariant + k);
        });
        return res;
    }

    private static object[] LoadOrRenderTexturesCore(string cachePath, int totalCount, int pillGroups, double scale, Func<object[]> renderer) {
        if (!string.IsNullOrEmpty(cachePath) && File.Exists(cachePath)) {
            try {
                byte[] rawCache = File.ReadAllBytes(cachePath);
                using (var ms = new MemoryStream(rawCache))
                using (var br = new BinaryReader(ms)) {
                    int magic = br.ReadInt32();
                    double cachedScale = br.ReadDouble();
                    int count = br.ReadInt32();
                    if (magic == 0x41474C36 && Math.Abs(cachedScale - scale) < 1e-4 && count == totalCount) {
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
                            bw.Write((int)0x41474C36);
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
        return LoadOrRenderTexturesCore(cachePath, 32, 10, scale, () => RenderAllGuiTextures(W, H, scale, kitRoot));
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

    private static float[] BuildModalBackdrop(float[] sceneComp, int pw, int ph, double scale) {
        float[] dimmed = new float[sceneComp.Length];
        // Blend scene behind the #9E030610 overlay scrim (62% deep space scrim, 38% underlying window)
        const float scrimA = 0.62f;
        const float keep = 1.0f - scrimA;
        for (int i = 0; i < sceneComp.Length; i += 3) {
            dimmed[i]     = sceneComp[i]     * keep + 3.0f  * scrimA;
            dimmed[i + 1] = sceneComp[i + 1] * keep + 6.0f  * scrimA;
            dimmed[i + 2] = sceneComp[i + 2] * keep + 16.0f * scrimA;
        }
        int modalBlurRad = Math.Max(6, (int)Math.Round(10.5 * scale));
        return MicroBlurWallpaper(dimmed, pw, ph, modalBlurRad, 2);
    }

    public static object[] RenderAllGuiTextures(int W, int H, double scale, string kitRoot) {
        int pw = (int)Math.Round(W * scale);
        int ph = (int)Math.Round(H * scale);
        float[] rawBg = BuildWallpaper(pw, ph, kitRoot);
        float[] wideBg = null;
        float[] ctrlBg = null;
        int wideRad = Math.Max(6, (int)Math.Round(9.5 * scale));
        int ctrlRad = Math.Max(3, (int)Math.Round(4.2 * scale));
        Parallel.Invoke(ParallelOpts(),
            () => { wideBg = MicroBlurWallpaper(rawBg, pw, ph, wideRad, 2); },
            () => { ctrlBg = MicroBlurWallpaper(rawBg, pw, ph, ctrlRad, 2); }
        );

        // Pass 0: Render scene & cards first so nested controls & modals perform authentic two-pass `through` refraction
        float[] sceneComp = null;
        var outArr = new object[12];
        outArr[0] = RenderSceneWithComposite(W, H, scale, rawBg, wideBg,
            18, 18, 624, 358, 28,
            0,  0,  0,   0,   1,
            0,  0,  0,   0,   1,
            38, 160, 584, 76, 20,
            38, 250, 584, 56, 20,
            out sceneComp);

        float[] throughCtrl = null;
        float[] modalBackdrop = null;
        Parallel.Invoke(ParallelOpts(),
            () => {
                float[] throughMix = new float[sceneComp.Length];
                for (int i = 0; i < sceneComp.Length; i++) {
                    float v = sceneComp[i] + rawBg[i] * 0.14f;
                    throughMix[i] = v > 255.0f ? 255.0f : v;
                }
                throughCtrl = MicroBlurWallpaper(throughMix, pw, ph, Math.Max(2, (int)Math.Round(3.6 * scale)), 2);
            },
            () => { modalBackdrop = BuildModalBackdrop(sceneComp, pw, ph, scale); }
        );

        // Pass 1: Render modal card (480x276 centered at 90, 59) with its own composite for unified modal buttons
        const int mCardW = 480;
        const int mCardH = 276;
        float[] modalComp = null;
        outArr[1] = RenderGlassCardWithComposite(modalBackdrop, modalBackdrop, W, H, 90, 59, mCardW, mCardH, 24, scale, out modalComp);
        int mcPw = (int)Math.Round(mCardW * scale);
        int mcPh = (int)Math.Round(mCardH * scale);
        float[] modalCtrlBg = MicroBlurWallpaper(modalComp, mcPw, mcPh, Math.Max(2, (int)Math.Round(3.4 * scale)), 2);

        // 0: scene, 1: resultCard, 2..11: ALL 10 pill triples (Install, Restore, Conflicts, Close, VpnTg, VpnWeb, ResultOk, ResultYes, ResultNo, ResultClose)
        // Indices 0..5 use window scene coords (660x394); indices 6..9 use local modal card coords (480x276)
        int[] xs   = new int[] { 38,  336, 430, 586, 376, 510, 136, 50,  270, 428 };
        int[] ys   = new int[] { 98,  98,  42,  42,  261, 261, 208, 208, 208, 20  };
        int[] ws   = new int[] { 286, 286, 148, 36,  126, 98,  208, 208, 160, 32  };
        int[] hs   = new int[] { 48,  48,  36,  36,  34,  34,  44,  44,  44,  32  };
        int[] vars = new int[] { 0,   3,   6,   6,   18,  15,  9,   9,   12,  12  };

        Parallel.For(0, 10, ParallelOpts(), idx => {
            if (idx >= 6) {
                outArr[2 + idx] = RenderPillTriple(modalComp, modalCtrlBg, mCardW, mCardH, xs[idx], ys[idx], ws[idx], hs[idx], scale, vars[idx]);
            } else {
                bool isNested = (idx == 4 || idx == 5);
                float[] sBuf = isNested ? sceneComp : rawBg;
                float[] bBuf = isNested ? throughCtrl : ctrlBg;
                outArr[2 + idx] = RenderPillTriple(sBuf, bBuf, W, H, xs[idx], ys[idx], ws[idx], hs[idx], scale, vars[idx]);
            }
        });
        return outArr;
    }

    public static object[] RenderConflictsGuiTextures(int W, int H, double scale, string kitRoot) {
        int pw = (int)Math.Round(W * scale);
        int ph = (int)Math.Round(H * scale);
        float[] rawBg = BuildWallpaper(pw, ph, kitRoot);
        float[] wideBg = null;
        float[] ctrlBg = null;
        int wideRad = Math.Max(6, (int)Math.Round(9.5 * scale));
        int ctrlRad = Math.Max(3, (int)Math.Round(4.2 * scale));
        Parallel.Invoke(ParallelOpts(),
            () => { wideBg = MicroBlurWallpaper(rawBg, pw, ph, wideRad, 2); },
            () => { ctrlBg = MicroBlurWallpaper(rawBg, pw, ph, ctrlRad, 2); }
        );

        // Pass 0: Render scene & cards with composite for two-pass modal backdrop
        float[] sceneComp = null;
        var outArr = new object[11];
        outArr[0] = RenderSceneWithComposite(W, H, scale, rawBg, wideBg,
            18, 18, 744, 524, 28,
            0, 0, 0, 0, 1,
            56, 134, 668, 254, 20,
            56, 398, 668, 48, 16,
            0, 0, 0, 0, 1,
            out sceneComp);

        // Pass 1: Modal card (500x290 centered at 140, 135) with composite for harmonized modal buttons
        float[] modalBackdrop = BuildModalBackdrop(sceneComp, pw, ph, scale);
        const int mCardW = 500;
        const int mCardH = 290;
        float[] modalComp = null;
        outArr[1] = RenderGlassCardWithComposite(modalBackdrop, modalBackdrop, W, H, 140, 135, mCardW, mCardH, 26, scale, out modalComp);
        int mcPw = (int)Math.Round(mCardW * scale);
        int mcPh = (int)Math.Round(mCardH * scale);
        float[] modalCtrlBg = MicroBlurWallpaper(modalComp, mcPw, mcPh, Math.Max(2, (int)Math.Round(3.4 * scale)), 2);

        // 0: scene, 1: resultCard, 2..10: pills (apply, selectAll, closeFooter, elevate, winClose, rOk, rYes, rNo, rCls)
        // Indices 0..4 use window scene coords (780x560); indices 5..8 use local modal card coords (500x290)
        int[] xs   = new int[] { 56,  232, 394, 500, 688, 146, 53,  279, 448 };
        int[] ys   = new int[] { 462, 462, 462, 462, 58,  222, 222, 222, 20  };
        int[] ws   = new int[] { 166, 152, 96,  224, 36,  208, 212, 168, 32  };
        int[] hs   = new int[] { 42,  42,  42,  42,  36,  44,  44,  44,  32  };
        int[] vars = new int[] { 0,   21,  21,  21,  6,   9,   9,   12,  12  };

        Parallel.For(0, 9, ParallelOpts(), idx => {
            if (idx >= 5) {
                outArr[2 + idx] = RenderPillTriple(modalComp, modalCtrlBg, mCardW, mCardH, xs[idx], ys[idx], ws[idx], hs[idx], scale, vars[idx]);
            } else {
                outArr[2 + idx] = RenderPillTriple(rawBg, ctrlBg, W, H, xs[idx], ys[idx], ws[idx], hs[idx], scale, vars[idx]);
            }
        });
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
    private readonly bool[] _inPill;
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
    private float _clickFlash;
    private float _renderedFlash;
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
        _inPill = new bool[_w * _h];
        for (int i = 0, p = 0; i < _mask.Length; i++, p += 4) {
            byte a = _normPx[p + 3];
            _mask[i] = a;
            int rgbSum = _normPx[p] + _normPx[p + 1] + _normPx[p + 2];
            _inPill[i] = (a >= 150) || (a > 0 && rgbSum > 8);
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

    private float MapToTexX(double ux, double aw) {
        double bleed = LiquidGlassRenderer.PillBleed;
        return (float)((ux + bleed) * _w / (aw + bleed * 2.0));
    }

    private float MapToTexY(double uy, double ah) {
        double bleed = LiquidGlassRenderer.PillBleed;
        return (float)((uy + bleed) * _h / (ah + bleed * 2.0));
    }

    private void InjectWavelet(double ux, double uy, double radius, float amp) {
        if (!Btn.IsEnabled) return;
        double aw = Btn.ActualWidth > 1 ? Btn.ActualWidth : Btn.Width;
        double ah = Btn.ActualHeight > 1 ? Btn.ActualHeight : Btn.Height;
        if (aw <= 1 || ah <= 1) return;

        float cx = MapToTexX(ux, aw);
        float cy = MapToTexY(uy, ah);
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
                if (!_inPill[idx]) continue;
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

        float cx = MapToTexX(ux, aw);
        float cy = MapToTexY(uy, ah);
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
                if (!_inPill[idx]) continue;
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
            _ptrX = MapToTexX(ux, aw);
            _ptrY = MapToTexY(uy, ah);
        }
    }

    public void OnEnter(double x, double y) {
        if (!Btn.IsEnabled) return;
        _lastX = x; _lastY = y; _hasLast = true;
        _hoverGlow = 1.0f;
        UpdatePointerCoords(x, y);
        InjectWavelet(x, y, 8.8f * _scale, -5.4f);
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
        _clickFlash = 1.0f;
        UpdatePointerCoords(x, y);
        InjectSplash(x, y, 11.0f * _scale, -12.5f);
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

            int pMinY = Math.Max(1, _safeMinY - 2);
            int pMaxY = Math.Min(h - 2, _safeMaxY + 2);
            for (int y = pMinY; y <= pMaxY; y++) {
                int row = y * w;
                float rowMax = 0.0f;
                int pMinX = Math.Max(1, _safeMinX[y] - 2);
                int pMaxX = Math.Min(w - 2, _safeMaxX[y] + 2);
                for (int x = pMinX; x <= pMaxX; x++) {
                    int i = row + x;
                    if (!_inPill[i]) {
                        pBuf[i] = 0.0f;
                        continue;
                    }
                    float sum = (c[i - 1] + c[i + 1] + c[i - w] + c[i + w]) * 0.38f
                              + (c[i - w - 1] + c[i - w + 1] + c[i + w - 1] + c[i + w + 1]) * 0.12f;
                    float next = (sum - pBuf[i]) * damping;
                    if (!_inPill[i - 1] || !_inPill[i + 1] || !_inPill[i - w] || !_inPill[i + w]) {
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

        if (_clickFlash > 0.001f) {
            _clickFlash *= (float)Math.Exp(-dtMs / 115.0);
            if (_clickFlash < 0.004f) _clickFlash = 0.0f;
        }

        bool waveQuiet = (maxEnergy < 0.005f);
        bool pressedNow = Btn.IsPressed;
        bool pressChanged = (pressedNow != _wasPressed);
        bool flashActive = (_clickFlash > 0.004f);
        bool glowActive = (_hoverGlow > 0.01f) || flashActive;
        bool glowChanged = Math.Abs(_hoverGlow - _renderedGlow) > 0.008f
            || flashActive || Math.Abs(_clickFlash - _renderedFlash) > 0.004f
            || ((_hoverGlow > 0.01f) && (Math.Abs(_ptrX - _renderedPtrX) > 0.4f || Math.Abs(_ptrY - _renderedPtrY) > 0.4f));

        if (waveQuiet) {
            Array.Clear(_h1, 0, _h1.Length);
            Array.Clear(_h2, 0, _h2.Length);
            _physAccum = 0.0;
            if (!glowActive) {
                _prevDirtyMinY = -1;
                _prevDirtyMaxY = -1;
                _renderedGlow = 0.0f;
                _renderedFlash = 0.0f;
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
        int renderMinY = dMaxY >= dMinY ? Math.Max(0, dMinY - Math.Max(4, (int)Math.Ceiling(10.0f * _scale))) : h - 1;
        int renderMaxY = dMaxY >= dMinY ? Math.Min(h - 1, dMaxY + Math.Max(4, (int)Math.Ceiling(10.0f * _scale))) : 0;
        if (_hoverGlow > 0.01f || _renderedGlow > 0.01f || flashActive || _renderedFlash > 0.004f) {
            renderMinY = 0;
            renderMaxY = h - 1;
        }
        if (renderMaxY < renderMinY) { renderMinY = 0; renderMaxY = h - 1; }
        int writeMinY = (_prevDirtyMinY >= 0 && _prevDirtyMinY < renderMinY) ? _prevDirtyMinY : renderMinY;
        int writeMaxY = (_prevDirtyMaxY >= 0 && _prevDirtyMaxY > renderMaxY) ? _prevDirtyMaxY : renderMaxY;
        _prevDirtyMinY = renderMinY;
        _prevDirtyMaxY = renderMaxY;
        _renderedGlow = _hoverGlow;
        _renderedFlash = _clickFlash;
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
        float flashCur = _clickFlash;
        float energize = 1.0f + glowCur * 0.06f;
        float ptrXCur = _ptrX;
        float ptrYCur = _ptrY;
        float invGlowR2 = 1.0f / (glowRadPx * glowRadPx);

        Action<int> renderRow = y => {
            int row = y * w;
            bool innerY = (y > 2 && y < h - 3);
            float dyPtr = y - ptrYCur;
            float dyPtr2 = dyPtr * dyPtr;
            bool rowNearPtr = (glowCur > 0.01f) && (dyPtr2 < glowRadPx * glowRadPx * 2.2f);
            for (int x = 0; x < w; x++) {
                int i = row + x;
                int p = i * 4;
                byte a = mask[i];
                if (a == 0) {
                    dst[p] = 0; dst[p + 1] = 0; dst[p + 2] = 0; dst[p + 3] = 0;
                    continue;
                }
                if (!_inPill[i] || !innerY || x <= 2 || x >= w - 3) {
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
                float hL = 0.0f, hR = 0.0f, hU = 0.0f, hD = 0.0f;
                if (!waveQuiet) {
                    hL = prev[i - 1] * invAlpha + curr[i - 1] * alpha;
                    hR = prev[i + 1] * invAlpha + curr[i + 1] * alpha;
                    hU = prev[i - w] * invAlpha + curr[i - w] * alpha;
                    hD = prev[i + w] * invAlpha + curr[i + w] * alpha;
                    rawNx = (hL - hR) * 0.46f;
                    rawNy = (hU - hD) * 0.46f;
                    rawS2 = rawNx * rawNx + rawNy * rawNy;
                }
                if (rawS2 < 0.00008f && ptrEnv < 0.004f && flashCur < 0.004f && glowCur < 0.01f) {
                    dst[p] = src[p]; dst[p + 1] = src[p + 1]; dst[p + 2] = src[p + 2]; dst[p + 3] = src[p + 3];
                    continue;
                }

                bool nearRim = (mask[i - 2] < 240 || mask[i + 2] < 240 || mask[i - 2 * w] < 240 || mask[i + 2 * w] < 240);
                float r, g, b;
                if (rawS2 >= 0.00008f) {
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

                if (glowCur > 0.01f) {
                    r *= energize; g *= energize; b *= energize;
                }
                if (ptrEnv >= 0.004f) {
                    float rimBoost = nearRim ? 2.65f : 0.95f;
                    float pStr = ptrEnv * rimBoost;
                    r += pStr * 32.0f;
                    g += pStr * 44.0f;
                    b += pStr * 60.0f;
                }
                if (flashCur >= 0.004f) {
                    float flStr = flashCur * (nearRim ? 0.38f : 0.24f);
                    r += flStr * 185.0f;
                    g += flStr * 222.0f;
                    b += flStr * 255.0f;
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
        Attach(btn, normBmp, hovBmp, pressBmp, System.Windows.Media.Color.FromRgb(165, 215, 255));
    }

    public static void Attach(Button btn, BitmapSource normBmp, BitmapSource hovBmp, BitmapSource pressBmp,
        System.Windows.Media.Color glowColor) {
        if (btn == null || normBmp == null) return;
        btn.ApplyTemplate();
        if (btn.Template == null) return;
        var img = btn.Template.FindName("ImgWater", btn) as System.Windows.Controls.Image;
        if (img == null) return;
        var root = btn.Template.FindName("BtnRoot", btn) as FrameworkElement;
        var glowBorder = btn.Template.FindName("BtnGlow", btn) as Border;
        if (glowBorder != null) {
            double dpiSc = Math.Max(1.0, normBmp.DpiY / 96.0);
            double pillDipH = Math.Max(16.0, normBmp.PixelHeight / dpiSc - LiquidGlassRenderer.PillBleed * 2.0);
            glowBorder.CornerRadius = new CornerRadius(pillDipH * 0.5);
            var fx = new DropShadowEffect();
            fx.Color = glowColor;
            fx.BlurRadius = 18.0;
            fx.ShadowDepth = 0.0;
            fx.Opacity = 0.58;
            fx.RenderingBias = RenderingBias.Performance;
            glowBorder.Effect = fx;
            glowBorder.Opacity = 0.0;
        }
        // Apply ScaleTransform directly on the Button (never inside its template) so WPF LayoutClip cannot slice expanded glass or glow
        btn.ClipToBounds = false;
        btn.UseLayoutRounding = false;
        var btnScale = new ScaleTransform(1.0, 1.0);
        btn.RenderTransformOrigin = new System.Windows.Point(0.5, 0.5);
        btn.RenderTransform = btnScale;
        if (root != null) {
            root.ClipToBounds = false;
            root.UseLayoutRounding = false;
            root.RenderTransform = null;
        }
        double dpiScaleX = Math.Max(1.0, normBmp.DpiX / 96.0);
        double pillDipW = normBmp.PixelWidth / dpiScaleX - LiquidGlassRenderer.PillBleed * 2.0;
        double pillDipH2 = normBmp.PixelHeight / Math.Max(1.0, normBmp.DpiY / 96.0) - LiquidGlassRenderer.PillBleed * 2.0;
        bool isCircle = pillDipW <= pillDipH2 * 1.15;
        double hovScale = isCircle ? 1.09 : (pillDipW >= 180.0 ? 1.036 : 1.052);
        double pressScale = isCircle ? 0.94 : (pillDipW >= 180.0 ? 0.972 : 0.960);
        var rowPanel = VisualTreeHelper.GetParent(btn) as FrameworkElement;
        var rowGrand = (rowPanel is StackPanel) ? (VisualTreeHelper.GetParent(rowPanel) as FrameworkElement) : null;

        var session = new LiquidWaterSession(btn, img, normBmp, hovBmp, pressBmp);
        _sessions.Add(session);

        var pressEase = new CubicEase(); pressEase.EasingMode = EasingMode.EaseOut; pressEase.Freeze();
        var leaveEase = new CubicEase(); leaveEase.EasingMode = EasingMode.EaseOut; leaveEase.Freeze();
        var springEase = new BackEase(); springEase.Amplitude = 0.36; springEase.EasingMode = EasingMode.EaseOut; springEase.Freeze();
        var glowEase = new QuadraticEase(); glowEase.EasingMode = EasingMode.EaseOut; glowEase.Freeze();

        MouseEventHandler onEnter = delegate(object s, MouseEventArgs e) {
            var pt = e.GetPosition(btn);
            session.OnEnter(pt.X, pt.Y);
            if (!btn.IsEnabled) return;
            Panel.SetZIndex(btn, 60);
            if (rowPanel != null) Panel.SetZIndex(rowPanel, 60);
            if (rowGrand != null) Panel.SetZIndex(rowGrand, 60);
            if (btnScale != null) AnimateBtnScale(btnScale, hovScale, 260, springEase);
            if (glowBorder != null) {
                var ga = new DoubleAnimation(1.0, TimeSpan.FromMilliseconds(180));
                ga.EasingFunction = glowEase;
                glowBorder.BeginAnimation(UIElement.OpacityProperty, ga);
            }
        };
        MouseEventHandler onMove = delegate(object s, MouseEventArgs e) {
            var pt = e.GetPosition(btn);
            session.OnMove(pt.X, pt.Y);
        };
        MouseEventHandler onLeave = delegate(object s, MouseEventArgs e) {
            session.OnLeave();
            Panel.SetZIndex(btn, 0);
            if (rowPanel != null && !rowPanel.IsMouseOver) Panel.SetZIndex(rowPanel, 0);
            if (rowGrand != null && !rowGrand.IsMouseOver) Panel.SetZIndex(rowGrand, 0);
            if (btnScale != null) AnimateBtnScale(btnScale, 1.0, 210, leaveEase);
            if (glowBorder != null) {
                var ga = new DoubleAnimation(0.0, TimeSpan.FromMilliseconds(210));
                ga.EasingFunction = glowEase;
                glowBorder.BeginAnimation(UIElement.OpacityProperty, ga);
            }
        };
        MouseButtonEventHandler onDown = delegate(object s, MouseButtonEventArgs e) {
            var pt = e.GetPosition(btn);
            session.OnDown(pt.X, pt.Y);
            if (btnScale != null && btn.IsEnabled) AnimateBtnScale(btnScale, pressScale, 85, pressEase);
        };
        MouseButtonEventHandler onUp = delegate(object s, MouseButtonEventArgs e) {
            session.OnUp();
            if (btnScale != null && btn.IsEnabled) {
                AnimateBtnScale(btnScale, btn.IsMouseOver ? hovScale : 1.0, 260, springEase);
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
    if ($null -eq $script:Sha256Cache) { $script:Sha256Cache = @{} }
    $fi = New-Object System.IO.FileInfo($Path)
    if ($fi.Exists) {
        $cacheKey = "$($fi.FullName)|$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)"
        if ($script:Sha256Cache.ContainsKey($cacheKey)) { return $script:Sha256Cache[$cacheKey] }
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($Path)
    try {
        $hex = ([BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '').ToLowerInvariant()
        if ($fi.Exists) { $script:Sha256Cache[$cacheKey] = $hex }
        return $hex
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
        $fastProcs = @([System.Diagnostics.Process]::GetProcessesByName('Antigravity')) + @([System.Diagnostics.Process]::GetProcessesByName('language_server'))
        if ($fastProcs.Count -gt 0) {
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
            $repoParent = Split-Path -Path $KitRoot -Parent
            $locSrc = Join-Path $KitRoot 'localization'
            if (!(Test-Path -LiteralPath (Join-Path $locSrc 'localize.cjs'))) {
                $altLoc = Join-Path $repoParent 'localization'
                if (Test-Path -LiteralPath (Join-Path $altLoc 'localize.cjs')) { $locSrc = $altLoc }
            }
            $locScript = Join-Path $locSrc 'localize.cjs'
            if (!(Test-Path -LiteralPath $locScript)) {
                throw 'Не найдены файлы русификатора. Полностью распакуйте ZIP-архив и повторите.'
            }

            $runnerExe = $null
            $useElectronNode = $false
            $bundledNode = Join-Path $KitRoot 'runtime\node.exe'
            $targetElectron = Join-Path $TargetApp 'Antigravity.exe'
            $targetIcu = Join-Path $TargetApp 'icudtl.dat'
            if (Test-Path -LiteralPath $bundledNode -PathType Leaf) {
                $runnerExe = $bundledNode
            } elseif ((Test-Path -LiteralPath $targetElectron -PathType Leaf) -and (Test-Path -LiteralPath $targetIcu -PathType Leaf)) {
                $runnerExe = $targetElectron
                $useElectronNode = $true
            } else {
                $altNode = Join-Path $repoParent 'dist\build\windows-x64\node.exe'
                if (Test-Path -LiteralPath $altNode -PathType Leaf) { $runnerExe = $altNode }
                else {
                    $cmdNode = Get-Command node.exe -ErrorAction SilentlyContinue
                    if ($cmdNode) { $runnerExe = $cmdNode.Source }
                }
            }
            if ([string]::IsNullOrWhiteSpace($runnerExe) -or !(Test-Path -LiteralPath $runnerExe -PathType Leaf)) {
                throw 'Не найден движок Node.js для сборки перевода. Убедитесь, что Antigravity установлен корректно.'
            }

            $fakeApp = Join-Path $work 'app'
            New-Item -ItemType Directory -Force -Path (Join-Path $fakeApp 'resources') | Out-Null
            Copy-Item -LiteralPath $originalAsar -Destination (Join-Path $fakeApp 'resources\app.asar')
            $stagedAsar = Join-Path $work 'app.asar.preview'

            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $runnerExe
            $psi.WorkingDirectory = $locSrc
            $psi.Arguments = ('"{0}" build "{1}" "{2}"' -f $locScript, $fakeApp, $stagedAsar)
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            if ($useElectronNode) {
                $psi.EnvironmentVariables['ELECTRON_RUN_AS_NODE'] = '1'
            }
            $proc = [System.Diagnostics.Process]::Start($psi)
            $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
            $stderrText = $proc.StandardError.ReadToEnd()
            [void]$stdoutTask.Result
            $proc.WaitForExit()
            if ($proc.ExitCode -ne 0 -or !(Test-Path -LiteralPath $stagedAsar -PathType Leaf)) {
                throw ("Не удалось подготовить русский перевод. " + $stderrText)
            }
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
    $fastAgy = @([System.Diagnostics.Process]::GetProcessesByName('Antigravity'))
    $fastLs  = @([System.Diagnostics.Process]::GetProcessesByName('language_server'))
    if ($fastAgy.Count -eq 0 -and $fastLs.Count -eq 0) {
        return [object[]]@()
    }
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

$W = 660; $H = 394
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
$btnVpnTgNorm      = $tex[6][0];  $btnVpnTgHov       = $tex[6][1];  $btnVpnTgPress     = $tex[6][2]
$btnVpnWebNorm     = $tex[7][0];  $btnVpnWebHov      = $tex[7][1];  $btnVpnWebPress    = $tex[7][2]
$btnResultOkNorm   = $tex[8][0];  $btnResultOkHov    = $tex[8][1];  $btnResultOkPress  = $tex[8][2]
$btnResultYesNorm  = $tex[9][0];  $btnResultYesHov   = $tex[9][1];  $btnResultYesPress = $tex[9][2]
$btnResultNoNorm   = $tex[10][0]; $btnResultNoHov    = $tex[10][1]; $btnResultNoPress  = $tex[10][2]
$btnResultClsNorm  = $tex[11][0]; $btnResultClsHov   = $tex[11][1]; $btnResultClsPress = $tex[11][2]

$subHintText = if ($WithRussian) { 'Патч и русский язык' } else { 'Патч региона' }
$winTitle = "Russki Antigravity — Antigravity $($script:ExpectedVersion)"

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
            <Grid x:Name="BtnRoot" Background="Transparent" ClipToBounds="False" UseLayoutRounding="False">
                <Border x:Name="BtnGlow" CornerRadius="24" Margin="1" Opacity="0" IsHitTestVisible="False" Background="#06FFFFFF" BorderBrush="#48FFFFFF" BorderThickness="1"/>
                <Image x:Name="ImgNorm" Margin="-8" Stretch="Fill" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="HighQuality" Source="{Binding Tag.Normal, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgHov" Margin="-8" Stretch="Fill" Opacity="0" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="HighQuality" Source="{Binding Tag.Hover, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgPress" Margin="-8" Stretch="Fill" Opacity="0" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="HighQuality" Source="{Binding Tag.Pressed, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgWater" Margin="-8" Stretch="Fill" Visibility="Collapsed" IsHitTestVisible="False" RenderOptions.BitmapScalingMode="LowQuality"/>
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
                    <Setter TargetName="BtnRoot" Property="Opacity" Value="0.52"/>
                </Trigger>
            </ControlTemplate.Triggers>
        </ControlTemplate>
    </Window.Resources>
    <Grid x:Name="DragSurface" Width="$W" Height="$H" Background="Transparent" ClipToBounds="False" UseLayoutRounding="False" SnapsToDevicePixels="False">
        <Grid x:Name="WinGlassShell" Opacity="0" ClipToBounds="False" RenderTransformOrigin="0.5,0.5">
        <Image x:Name="SceneImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
        <Border Margin="18" CornerRadius="28" Background="Transparent" ClipToBounds="False">
            <Grid ClipToBounds="False">
                <Grid Margin="20,18,20,14" ClipToBounds="False">
                    <!-- Clean Header (Height 48, bottom at 84) -->
                    <Grid VerticalAlignment="Top" Height="48" ClipToBounds="False">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" VerticalAlignment="Center">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <TextBlock Text="Russki Antigravity" Foreground="#FFFFFFFF" FontSize="22" FontWeight="SemiBold"/>
                                <Border CornerRadius="9" BorderThickness="1"
                                        Padding="8,2.5" Margin="10,3,0,0" VerticalAlignment="Center">
                                    <Border.Background>
                                        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                                            <GradientStop Color="#36FFFFFF" Offset="0"/>
                                            <GradientStop Color="#16FFFFFF" Offset="1"/>
                                        </LinearGradientBrush>
                                    </Border.Background>
                                    <Border.BorderBrush>
                                        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                                            <GradientStop Color="#66FFFFFF" Offset="0"/>
                                            <GradientStop Color="#22FFFFFF" Offset="1"/>
                                        </LinearGradientBrush>
                                    </Border.BorderBrush>
                                    <TextBlock Text="$($script:ExpectedVersion)" Foreground="#F2F8FF" FontSize="11" FontWeight="SemiBold"/>
                                </Border>
                            </StackPanel>
                            <TextBlock Text="$subHintText" Foreground="#D4E8FA" FontSize="12.5" Margin="0,2,0,0"/>
                        </StackPanel>
                        <Button Grid.Column="1" Width="148" Height="36" Margin="0,0,8,0" VerticalAlignment="Center" Cursor="Hand"
                                x:Name="ConflictsBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                ToolTip="Поиск прошлых установленных патчеров на Antigravity">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="12" Height="12" Margin="0,1,7,0" VerticalAlignment="Center"
                                      Stroke="#EAF4FF" StrokeThickness="1.55" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                      Stretch="Uniform" Data="M 4.6,1.2 A 3.4,3.4 0 1 1 4.59,1.2 M 7.2,7.2 L 10.2,10.2"/>
                                <TextBlock x:Name="ConflictsLabel" Text="Старые патчи" Foreground="#FFFFFFFF" FontSize="12.5" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Grid.Column="2" Width="36" Height="36" VerticalAlignment="Center" Cursor="Hand"
                                x:Name="CloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#F2F8FF" StrokeThickness="1.65"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                    </Grid>

                    <TextBox x:Name="PathBox" Visibility="Collapsed"/>

                    <!-- Action Pills (y=98, h=48, gap=12) -->
                    <Grid VerticalAlignment="Top" Margin="0,62,0,0" ClipToBounds="False">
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
                                      Stroke="#FFFFFFFF" StrokeThickness="1.75" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Stretch="Uniform" Data="M 7,1.5 L 7,9.5 M 3.5,6.5 L 7,10 L 10.5,6.5 M 2,12.5 L 12,12.5"/>
                                <TextBlock x:Name="InstallLabel" Text="Установить" Foreground="#FFFFFFFF" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button Grid.Column="2" Height="48" Cursor="Hand"
                                x:Name="RestoreBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                <Path Width="14" Height="14" Margin="0,0,8,0" VerticalAlignment="Center"
                                      Stroke="#F2F8FF" StrokeThickness="1.7" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Stretch="Uniform" Data="M 2.5,5.5 L 2.5,2 L 6,2 M 2.5,3.8 A 5.2,5.2 0 1 1 2.2,9.2"/>
                                <TextBlock x:Name="RestoreLabel" Text="Восстановить" Foreground="#FFFFFFFF" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </Grid>

                    <!-- Status Glass Card (y=160, h=76) -->
                    <Grid VerticalAlignment="Top" Margin="0,124,0,0" Height="76">
                        <StackPanel Margin="18,0,18,0" VerticalAlignment="Center">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Ellipse x:Name="StatusDot" Width="8" Height="8" SnapsToDevicePixels="False"
                                         Fill="#30D158" VerticalAlignment="Center">
                                    <Ellipse.Effect>
                                        <DropShadowEffect x:Name="StatusDotGlow" Color="#30D158" BlurRadius="8" ShadowDepth="0" Opacity="0.85"/>
                                    </Ellipse.Effect>
                                </Ellipse>
                                <TextBlock x:Name="StatusText" Foreground="#FFFFFFFF" FontSize="14" FontWeight="SemiBold"
                                           Margin="10,0,0,0" VerticalAlignment="Center"
                                           ToolTip="{Binding Text, ElementName=PathBox}"
                                           Text="Antigravity $($script:ExpectedVersion)"/>
                                <Border x:Name="StatusBadge" CornerRadius="9" Padding="8,2" Margin="10,0,0,0"
                                        Background="#3816522C" BorderBrush="#7034D862" BorderThickness="1"
                                        Visibility="Collapsed" VerticalAlignment="Center">
                                    <TextBlock x:Name="StatusBadgeText" FontSize="11" FontWeight="SemiBold" Foreground="#A2FBB9"/>
                                </Border>
                            </StackPanel>
                            <TextBlock x:Name="StatusSubText" Margin="18,4,0,0" FontSize="12.2" Foreground="#D8ECFF"
                                       TextWrapping="Wrap" TextTrimming="CharacterEllipsis" MaxHeight="34"
                                       ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}"
                                       Text="Проверка состояния Antigravity…"/>
                        </StackPanel>
                        <ProgressBar x:Name="BusyBar" Height="3.5" Margin="18,0,18,7" VerticalAlignment="Bottom"
                                     IsIndeterminate="True" Visibility="Collapsed"
                                     Foreground="#5AC8FA" Background="#33FFFFFF" BorderThickness="0"/>
                    </Grid>

                    <!-- Compact Single-Row VPN Card (y=250, h=56) -->
                    <Grid VerticalAlignment="Top" Margin="0,214,0,0" Height="56" ClipToBounds="False">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" Margin="18,0,10,0" VerticalAlignment="Center">
                            <TextBlock Text="Рекомендованный VPN для Antigravity"
                                       Foreground="#FFFFFFFF" FontSize="12.8" FontWeight="SemiBold"/>
                            <TextBlock Text="Стабильный доступ для работы"
                                       Foreground="#CCE4F9" FontSize="11.4" Margin="0,1.5,0,0"/>
                        </StackPanel>
                        <StackPanel Grid.Column="1" Orientation="Horizontal" Margin="0,0,14,0" VerticalAlignment="Center" ClipToBounds="False">
                            <Button Width="126" Height="34" Cursor="Hand"
                                    x:Name="VpnTgBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                    ToolTip="https://t.me/Geodema_bot?start=p_aa8d022b">
                                <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                    <Path Width="12" Height="11" Margin="0,0,6,0" VerticalAlignment="Center" Fill="#EAF6FF" Stretch="Uniform"
                                          Data="M 11.8,0.8 L 0.6,5.1 C -0.1,5.4 -0.1,5.9 0.5,6.1 L 3.3,7 L 9.9,2.8 C 10.2,2.6 10.5,2.7 10.3,2.9 L 4.9,7.8 L 4.7,10.7 C 5.0,10.7 5.2,10.5 5.4,10.3 L 6.9,8.8 L 9.9,11 C 10.4,11.3 10.8,11.1 10.9,10.5 L 12.6,1.6 C 12.8,0.9 12.3,0.6 11.8,0.8 Z"/>
                                    <TextBlock Text="Telegram ↗" Foreground="#FFFFFFFF" FontSize="12.2" FontWeight="SemiBold" VerticalAlignment="Center"/>
                                </StackPanel>
                            </Button>
                            <Button Width="98" Height="34" Margin="8,0,0,0" Cursor="Hand"
                                    x:Name="VpnWebBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                    ToolTip="https://magnit.help/paa8d022b">
                                <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Center">
                                    <Canvas Width="12" Height="12" Margin="0,0,6,0" VerticalAlignment="Center">
                                        <Ellipse Width="11" Height="11" Canvas.Left="0.5" Canvas.Top="0.5" Stroke="#E6F3FF" StrokeThickness="1.25"/>
                                        <Ellipse Width="5" Height="11" Canvas.Left="3.5" Canvas.Top="0.5" Stroke="#E6F3FF" StrokeThickness="1.1"/>
                                        <Line X1="0.8" Y1="6" X2="11.2" Y2="6" Stroke="#E6F3FF" StrokeThickness="1.15"/>
                                    </Canvas>
                                    <TextBlock Text="Сайт ↗" Foreground="#FFFFFFFF" FontSize="12.2" FontWeight="SemiBold" VerticalAlignment="Center"/>
                                </StackPanel>
                            </Button>
                        </StackPanel>
                    </Grid>

                    <!-- Subtle bottom hint over scrim -->
                    <TextBlock VerticalAlignment="Bottom" HorizontalAlignment="Center" Margin="0,0,0,2"
                               Foreground="#E6F2FF" FontSize="12"
                               Text="Резервная копия оригиналов сохраняется автоматически"/>
                </Grid>

                <!-- Auto-detection failure prompt menu (unified iOS 27 Liquid Glass modal card) -->
                <Grid x:Name="NotFoundOverlay" Visibility="Collapsed" ClipToBounds="False">
                    <Border CornerRadius="28" Background="#9E030610"/>
                    <Grid x:Name="NotFoundCardShell" Width="480" Height="276" HorizontalAlignment="Center" VerticalAlignment="Center" ClipToBounds="False">
                        <Image x:Name="NotFoundCardImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
                        <Button Width="32" Height="32" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,20,20,0" Cursor="Hand"
                                x:Name="ModalCloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#F0F7FF" StrokeThickness="1.65"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="414" Margin="32,10,32,82">
                            <Border Width="46" Height="46" CornerRadius="14" HorizontalAlignment="Center"
                                    BorderThickness="1" BorderBrush="#55FFFFFF" Margin="0,0,0,11">
                                <Border.Background>
                                    <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                                        <GradientStop Color="#F2FF9F0A" Offset="0"/>
                                        <GradientStop Color="#F2FF5E3A" Offset="1"/>
                                    </LinearGradientBrush>
                                </Border.Background>
                                <TextBlock Text="!" Foreground="#FFFFFFFF" FontSize="22" FontWeight="Bold"
                                           HorizontalAlignment="Center" VerticalAlignment="Center"/>
                            </Border>
                            <TextBlock Text="Расположение Antigravity не найдено" Foreground="#FFFFFFFF"
                                       FontSize="18.5" FontWeight="SemiBold" HorizontalAlignment="Center"
                                       TextAlignment="Center"/>
                            <TextBlock Text="Автоматически определить путь к Antigravity не удалось. Выберите папку установки вручную (где находится Antigravity.exe)."
                                       Foreground="#E2F0FC" FontSize="12.8" LineHeight="18.5" TextWrapping="Wrap" TextAlignment="Center"
                                       Margin="0,7,0,0"/>
                            <TextBlock x:Name="ModalHintText" Visibility="Collapsed"
                                       Foreground="#FFD479" FontSize="11.8" TextWrapping="Wrap" TextAlignment="Center"
                                       MaxHeight="42" TextTrimming="CharacterEllipsis"
                                       Margin="0,8,0,0"/>
                        </StackPanel>
                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Bottom" Margin="0,0,0,24" ClipToBounds="False">
                            <Button Width="208" Height="44" Cursor="Hand"
                                    x:Name="ModalBrowseBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock Text="Выбрать папку" Foreground="#FFFFFFFF" FontSize="14" FontWeight="SemiBold"/>
                            </Button>
                            <Button Width="160" Height="44" Margin="12,0,0,0" Cursor="Hand"
                                    x:Name="ModalManualBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock Text="Повторить поиск" Foreground="#F2F8FF" FontSize="13.5" FontWeight="SemiBold"/>
                            </Button>
                        </StackPanel>
                    </Grid>
                </Grid>

                <!-- iOS 27 Liquid Glass result & confirmation modal -->
                <Grid x:Name="ResultOverlay" Visibility="Collapsed" ClipToBounds="False">
                    <Border CornerRadius="28" Background="#9E030610"/>
                    <Grid x:Name="ResultCardShell" Width="480" Height="276" HorizontalAlignment="Center" VerticalAlignment="Center" ClipToBounds="False">
                        <Image x:Name="ResultCardImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
                        <Button Width="32" Height="32" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,20,20,0" Cursor="Hand"
                                x:Name="ResultCloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <Path Width="10" Height="10" Stroke="#F0F7FF" StrokeThickness="1.65"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform"
                                  Data="M 1,1 L 9,9 M 9,1 L 1,9"/>
                        </Button>
                        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="414" Margin="32,10,32,82">
                            <Border x:Name="ResultIconBadge" Width="46" Height="46" CornerRadius="14" HorizontalAlignment="Center"
                                    BorderThickness="1" BorderBrush="#55FFFFFF" Margin="0,0,0,11">
                                <Border.Background>
                                    <LinearGradientBrush x:Name="ResultBadgeBrush" StartPoint="0,0" EndPoint="1,1">
                                        <GradientStop Color="#F234C759" Offset="0"/>
                                        <GradientStop Color="#F200C7BE" Offset="1"/>
                                    </LinearGradientBrush>
                                </Border.Background>
                                <TextBlock x:Name="ResultIconGlyph" Text="✓" Foreground="#FFFFFFFF" FontSize="22" FontWeight="Bold"
                                           HorizontalAlignment="Center" VerticalAlignment="Center"/>
                            </Border>
                            <TextBlock x:Name="ResultTitleText" Text="Готово" Foreground="#FFFFFFFF"
                                       FontSize="19" FontWeight="SemiBold" HorizontalAlignment="Center"
                                       TextAlignment="Center"/>
                            <TextBlock x:Name="ResultMessageText" Text=""
                                       Foreground="#E2F0FC" FontSize="13" LineHeight="19" TextWrapping="Wrap" TextAlignment="Center"
                                       MaxHeight="82" TextTrimming="CharacterEllipsis"
                                       Margin="0,7,0,0"/>
                        </StackPanel>
                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Bottom" Margin="0,0,0,24" ClipToBounds="False">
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
                                <TextBlock x:Name="ResultNoText" Text="Позже" Foreground="#F2F8FF" FontSize="14" FontWeight="SemiBold"/>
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
try {
    $icoCand = Join-Path $PSScriptRoot 'installer.ico'
    if (!(Test-Path -LiteralPath $icoCand -PathType Leaf)) {
        $icoCand = Join-Path (Split-Path -Parent $PSScriptRoot) 'assets\installer.ico'
    }
    if (Test-Path -LiteralPath $icoCand -PathType Leaf) {
        $win.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$icoCand)
    }
} catch {}

$SceneImg = $win.FindName('SceneImg'); $SceneImg.Source = $sceneBmp
$DragSurface = $win.FindName('DragSurface')
$WinGlassShell = $win.FindName('WinGlassShell')
$ConflictsBtn = $win.FindName('ConflictsBtn')
$CloseBtn = $win.FindName('CloseBtn')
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
$NotFoundCardImg = $win.FindName('NotFoundCardImg'); $NotFoundCardImg.Source = $resultCardBmp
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
$ModalCloseBtn.Tag  = [pscustomobject]@{ Normal = $btnResultClsNorm; Hover = $btnResultClsHov; Pressed = $btnResultClsPress }
$ConflictsBtn.Tag   = [pscustomobject]@{ Normal = $btnConflictsNorm; Hover = $btnConflictsHov; Pressed = $btnConflictsPress }
$InstallBtn.Tag     = [pscustomobject]@{ Normal = $btnPriNorm;   Hover = $btnPriHov;   Pressed = $btnPriPress }
$RestoreBtn.Tag     = [pscustomobject]@{ Normal = $btnSecNorm;   Hover = $btnSecHov;   Pressed = $btnSecPress }
$VpnTgBtn.Tag       = [pscustomobject]@{ Normal = $btnVpnTgNorm; Hover = $btnVpnTgHov; Pressed = $btnVpnTgPress }
$VpnWebBtn.Tag      = [pscustomobject]@{ Normal = $btnVpnWebNorm; Hover = $btnVpnWebHov; Pressed = $btnVpnWebPress }
$ModalBrowseBtn.Tag = [pscustomobject]@{ Normal = $btnResultYesNorm; Hover = $btnResultYesHov; Pressed = $btnResultYesPress }
$ModalManualBtn.Tag = [pscustomobject]@{ Normal = $btnResultNoNorm;  Hover = $btnResultNoHov;  Pressed = $btnResultNoPress }
$ResultCloseBtn.Tag = [pscustomobject]@{ Normal = $btnResultClsNorm; Hover = $btnResultClsHov; Pressed = $btnResultClsPress }
$ResultOkBtn.Tag    = [pscustomobject]@{ Normal = $btnResultOkNorm;  Hover = $btnResultOkHov;  Pressed = $btnResultOkPress }
$ResultYesBtn.Tag   = [pscustomobject]@{ Normal = $btnResultYesNorm; Hover = $btnResultYesHov; Pressed = $btnResultYesPress }
$ResultNoBtn.Tag    = [pscustomobject]@{ Normal = $btnResultNoNorm;  Hover = $btnResultNoHov;  Pressed = $btnResultNoPress }

$glowBlue = [System.Windows.Media.Color]::FromRgb(40, 155, 255)
$glowIce  = [System.Windows.Media.Color]::FromRgb(56, 175, 255)
$glowCris = [System.Windows.Media.Color]::FromRgb(185, 225, 255)
foreach ($gb in @($InstallBtn, $ModalBrowseBtn, $ResultOkBtn, $ResultYesBtn)) {
    [LiquidWaterManager]::Attach($gb, $gb.Tag.Normal, $gb.Tag.Hover, $gb.Tag.Pressed, $glowBlue)
}
[LiquidWaterManager]::Attach($VpnTgBtn, $VpnTgBtn.Tag.Normal, $VpnTgBtn.Tag.Hover, $VpnTgBtn.Tag.Pressed, $glowIce)
foreach ($gb in @(
    $CloseBtn, $ConflictsBtn, $RestoreBtn, $VpnWebBtn,
    $ModalCloseBtn, $ModalManualBtn, $ResultCloseBtn, $ResultNoBtn
)) {
    [LiquidWaterManager]::Attach($gb, $gb.Tag.Normal, $gb.Tag.Hover, $gb.Tag.Pressed, $glowCris)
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
    BusyBar              = $BusyBar
    InstallBtn           = $InstallBtn
    RestoreBtn           = $RestoreBtn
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
    $ui.StatusSubText.Foreground = $bc.ConvertFromString($(if ($WarnSub) { '#FFD479' } else { '#D8ECFF' }))
    if ([string]::IsNullOrWhiteSpace($Badge)) {
        $ui.StatusBadge.Visibility = 'Collapsed'
    } else {
        switch ($BadgeTone) {
            'neutral' {
                $ui.StatusBadge.Background = $bc.ConvertFromString('#2EFFFFFF')
                $ui.StatusBadge.BorderBrush = $bc.ConvertFromString('#4AFFFFFF')
                $ui.StatusBadgeText.Foreground = $bc.ConvertFromString('#E8F4FF')
            }
            'warn' {
                $ui.StatusBadge.Background = $bc.ConvertFromString('#445C3506')
                $ui.StatusBadge.BorderBrush = $bc.ConvertFromString('#78FFA629')
                $ui.StatusBadgeText.Foreground = $bc.ConvertFromString('#FFD27D')
            }
            default {
                $ui.StatusBadge.Background = $bc.ConvertFromString('#3816522C')
                $ui.StatusBadge.BorderBrush = $bc.ConvertFromString('#7034D862')
                $ui.StatusBadgeText.Foreground = $bc.ConvertFromString('#A2FBB9')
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
    $found = Find-AntigravityDir
    if (-not [string]::IsNullOrWhiteSpace($found) -and (Test-AntigravityDir $found)) {
        $ui.PathBox.Text = $found
        $ui.ModalHintText.Visibility = 'Collapsed'
        [LiquidWaterManager]::AnimateModalClose($ui.NotFoundOverlay, $null)
        Start-LiveStatusCheck
    } else {
        $ui.ModalHintText.Text = 'Antigravity по-прежнему не найден автоматически. Нажмите «Выбрать папку».'
        $ui.ModalHintText.Visibility = 'Visible'
    }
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
    $ui.ConflictsBtn.IsEnabled = -not $busy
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
        $msg = "У вас сейчас открыт или работает в фоне Antigravity (процессов: $($running.Count)).`r`nНажмите на кнопку, чтобы закрыть все процессы Antigravity перед $actionWord."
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
            $VpnTgBtn, $VpnWebBtn,
            $ModalCloseBtn, $ModalBrowseBtn, $ModalManualBtn,
            $ResultCloseBtn, $ResultOkBtn, $ResultYesBtn, $ResultNoBtn
        )
        [LiquidWaterManager]::CleanupWindow($ui.Win, $ui.ResultOverlay, $ui.NotFoundOverlay)
    } catch {}
}).GetNewClosure())

[void]$win.ShowDialog()
