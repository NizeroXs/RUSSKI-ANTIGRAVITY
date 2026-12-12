param(
    [switch]$WithRussian,
    [switch]$NoGui,
    [switch]$SkipConflictScan,
    [ValidateSet('gui', 'install', 'restore', 'status')][string]$Action = 'gui',
    [string]$AppPath
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, PresentationFramework, PresentationCore, WindowsBase

Add-Type -ReferencedAssemblies System.Drawing, System.Windows.Forms, PresentationCore, WindowsBase -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

public class Win32WindowOwner : System.Windows.Forms.IWin32Window {
    private readonly IntPtr _hwnd;
    public Win32WindowOwner(IntPtr hwnd) { _hwnd = hwnd; }
    public IntPtr Handle { get { return _hwnd; } }
}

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
        int threads = Math.Max(2, Math.Min(6, Environment.ProcessorCount / 2));
        var opts = new ParallelOptions();
        opts.MaxDegreeOfParallelism = threads;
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
                                // Pure OLED black crush for near-black pixels
                                if (r <= 4 && gr <= 4 && b <= 5) { r = 0; gr = 0; b = 0; }
                                bg[dOff + x * 3] = r;
                                bg[dOff + x * 3 + 1] = gr;
                                bg[dOff + x * 3 + 2] = b;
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
        for (int pass = 0; pass < 2; pass++) {
            BoxBlurH(a, b, w, h, radius);
            BoxBlurV(b, a, w, h, radius);
        }
        return a;
    }

    // Crystal-clear iOS 26/27 Liquid Glass shader: ZERO dark mud, sharp Snell meniscus refraction, true RGB dispersion, razor-sharp 1px Fresnel rim
    private static void RenderGlassPixel(float[] rawBg, float[] microBg, int pw, int ph, double x, double y,
        double d, double nx, double ny, double vy, double scale,
        double bevel, double refract, double chroma,
        double tintR, double tintG, double tintB, double tintAlpha,
        double specBoost, double minCrisp, out double rOut, out double gOut, out double bOut) {

        double edge = Clamp01(1.0 + d / bevel);
        double slope = Math.Pow(edge, 2.25);
        double disp = refract * slope;
        double chEdge = edge > 0.30 ? Math.Pow((edge - 0.30) / 0.70, 1.45) : 0.0;
        double ch = chroma * chEdge;

        double sx = x - nx * disp;
        double sy = y - ny * disp;
        double dummy1, dummy2;

        // Sharp unblurred background in edge meniscus; crisp micro-clarity or frosted interior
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

        // Clean optical saturation boost without muting or darkening colors
        double lum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
        double sat = 1.16;
        rr = lum + (rr - lum) * sat;
        gg = lum + (gg - lum) * sat;
        bb = lum + (bb - lum) * sat;

        // Pure clear optical tint (air-glass Fresnel reflection or Apple sapphire glass tint)
        double gr = rr * (1.0 - tintAlpha) + tintR * tintAlpha;
        double gg2 = gg * (1.0 - tintAlpha) + tintG * tintAlpha;
        double gb = bb * (1.0 - tintAlpha) + tintB * tintAlpha;

        // Ultra-subtle top meniscus reflection (no milky haze across body)
        double dome = Math.Exp(-vy * 6.5) * (0.045 + 0.045 * specBoost);
        gr += (255.0 - gr) * dome;
        gg2 += (255.0 - gg2) * dome;
        gb += (255.0 - gb) * dome;

        // Razor-sharp 1px iOS 26/27 Fresnel specular rim (135° primary catchlight + 315° internal bounce)
        double dirSpec = Clamp01((-nx - ny) * 0.70710678);
        double bounceSpec = Clamp01((nx + ny) * 0.70710678);
        double rimLine = SmoothStep(-1.45 * scale, -0.15 * scale, d);
        double rimWeight = rimLine * (0.16 + (0.80 + 0.12 * specBoost) * Math.Pow(dirSpec, 1.45) + 0.48 * Math.Pow(bounceSpec, 1.75));
        if (rimWeight > 0.94) rimWeight = 0.94;

        gr = gr * (1.0 - rimWeight) + 255.0 * rimWeight;
        gg2 = gg2 * (1.0 - rimWeight) + 255.0 * rimWeight;
        gb = gb * (1.0 - rimWeight) + 255.0 * rimWeight;

        // Crisp subtle refractive dispersion glint strictly on the 1.8px outer edge
        double prismLine = SmoothStep(-2.6 * scale, -0.8 * scale, d) * (1.0 - SmoothStep(-0.7 * scale, 0.2 * scale, d));
        gr += prismLine * (Math.Max(0.0, -nx) * 26.0 + Math.Max(0.0, -ny) * 14.0);
        gb += prismLine * (Math.Max(0.0, nx) * 28.0 + Math.Max(0.0, ny) * 16.0);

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

        double bevel = 15.0 * scale;
        double refract = 20.0 * scale;
        double chroma = 4.6 * scale;

        Parallel.For(0, ph, ParallelOpts(), y => {
            for (int x = 0; x < pw; x++) {
                double dw = SdSquircleBox(x, y, wCx, wCy, wHw, wHh, wRad);
                int pIdx = (y * pw + x) * 4;
                if (dw > 16.0 * scale) {
                    outBytes[pIdx] = 0; outBytes[pIdx + 1] = 0; outBytes[pIdx + 2] = 0; outBytes[pIdx + 3] = 0;
                    continue;
                }
                if (dw > 0.5) {
                    double sh = Math.Exp(-dw / (5.2 * scale)) * 0.55;
                    outBytes[pIdx] = 0; outBytes[pIdx + 1] = 0; outBytes[pIdx + 2] = 0;
                    outBytes[pIdx + 3] = (byte)Math.Round(Clamp01(sh) * 255.0);
                    continue;
                }

                double winMask = Clamp01(0.5 - dw);
                int bIdx = (y * pw + x) * 3;
                double r = rawBg[bIdx];
                double g = rawBg[bIdx + 1];
                double b = rawBg[bIdx + 2];

                // Knife-sharp outer window glass bezel
                double winRim = SmoothStep(-1.3 * scale, 0.0, dw) * (1.0 - SmoothStep(-0.2 * scale, 0.5, dw));
                if (winRim > 0.0) {
                    double nx, ny;
                    SquircleNormal(x, y, wCx, wCy, wHw, wHh, wRad, out nx, out ny);
                    double spec = Math.Pow(Clamp01((-nx - ny) * 0.707 * 0.5 + 0.5), 1.6);
                    double rimAlpha = (0.14 + 0.34 * spec) * winRim;
                    r = r * (1.0 - rimAlpha) + 255.0 * rimAlpha;
                    g = g * (1.0 - rimAlpha) + 255.0 * rimAlpha;
                    b = b * (1.0 - rimAlpha) + 255.0 * rimAlpha;
                }

                // Main Crystal-Clear iOS 26/27 Liquid Glass Card (no dark mud!)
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
                        bevel, refract, chroma, 240.0, 248.0, 255.0, 0.035, 0.0, 0.72,
                        out gr, out gg2, out gb);
                    r = r * (1.0 - cardMask) + gr * cardMask;
                    g = g * (1.0 - cardMask) + gg2 * cardMask;
                    b = b * (1.0 - cardMask) + gb * cardMask;
                }

                // Crystal-clear thin-walled Glass Capsules (path bar, status bar, VPN card)
                double dp = SdSquircleBox(x, y, pCx, pCy, pHw, pHh, pRad);
                double ds = SdSquircleBox(x, y, sCx, sCy, sHw, sHh, sRad);
                double dv = SdSquircleBox(x, y, vCx, vCy, vHw, vHh, vRad);
                double dIn = dp;
                double iCx = pCx, iCy = pCy, iHw = pHw, iHh = pHh, iRad = pRad;
                if (ds < dIn) { dIn = ds; iCx = sCx; iCy = sCy; iHw = sHw; iHh = sHh; iRad = sRad; }
                if (dv < dIn) { dIn = dv; iCx = vCx; iCy = vCy; iHw = vHw; iHh = vHh; iRad = vRad; }
                if (dIn < 0.6) {
                    double m = Clamp01(0.5 - dIn);
                    double nx, ny;
                    SquircleNormal(x, y, iCx, iCy, iHw, iHh, iRad, out nx, out ny);
                    double vyIn = Clamp01((y - (iCy - iHh)) / (2.0 * iHh));
                    double ir, ig, ib;
                    RenderGlassPixel(rawBg, microBg, pw, ph, x, y, dIn, nx, ny, vyIn, scale,
                        10.0 * scale, 12.0 * scale, 3.0 * scale, 242.0, 248.0, 255.0, 0.045, 0.15, 0.72,
                        out ir, out ig, out ib);
                    r = r * (1.0 - m) + ir * m;
                    g = g * (1.0 - m) + ig * m;
                    b = b * (1.0 - m) + ib * m;
                }

                int bi = (int)Math.Round(b); if (bi < 0) bi = 0; if (bi > 255) bi = 255;
                int gi = (int)Math.Round(g); if (gi < 0) gi = 0; if (gi > 255) gi = 255;
                int ri = (int)Math.Round(r); if (ri < 0) ri = 0; if (ri > 255) ri = 255;
                outBytes[pIdx] = (byte)bi;
                outBytes[pIdx + 1] = (byte)gi;
                outBytes[pIdx + 2] = (byte)ri;
                outBytes[pIdx + 3] = (byte)Math.Round(winMask * 255.0);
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
        double bevel = 16.0 * scale;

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
                    bevel, 18.0 * scale, 4.4 * scale,
                    12.0, 22.0, 44.0, 0.56, 0.55, 0.08, out gr, out gg2, out gb);

                int ri = (int)Math.Round(gr); if (ri < 0) ri = 0; if (ri > 255) ri = 255;
                int gi = (int)Math.Round(gg2); if (gi < 0) gi = 0; if (gi > 255) gi = 255;
                int bi = (int)Math.Round(gb); if (bi < 0) bi = 0; if (bi > 255) bi = 255;
                buf[idx] = (byte)bi;
                buf[idx + 1] = (byte)gi;
                buf[idx + 2] = (byte)ri;
                buf[idx + 3] = (byte)Math.Round(mask * 255.0);
            }
        });
        var bmp = BitmapSource.Create(pw, ph, 96.0 * scale, 96.0 * scale, PixelFormats.Bgra32, null, buf, pw * 4);
        bmp.Freeze();
        return bmp;
    }

    public static BitmapSource RenderGlassPillAt(float[] rawBg, float[] microBg, int sceneW, int sceneH,
        double sceneX, double sceneY, int width, int height, double scale, int variant) {
        // variant: 0=pri norm, 1=pri hov, 2=pri press, 3=sec norm, 4=sec hov, 5=sec press, 6=mini norm, 7=mini hov, 8=mini press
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
        bool primary = (variant <= 2);
        int state = variant % 3; // 0=normal, 1=hover, 2=pressed
        double bevel = Math.Min(13.0 * scale, hh * 0.58);

        double tR = primary ? 10.0 : 244.0;
        double tG = primary ? 132.0 : 249.0;
        double tB = 255.0;
        double tA = primary
            ? (state == 1 ? 0.42 : (state == 2 ? 0.24 : 0.30))
            : (state == 1 ? 0.14 : (state == 2 ? 0.02 : 0.055));
        double boost = state == 1 ? 0.90 : (state == 2 ? -0.10 : 0.30);

        Parallel.For(0, ph, ParallelOpts(), y => {
            for (int x = 0; x < pw; x++) {
                double d = SdSquircleBox(x, y, cx, cy, hw, hh, rad);
                int idx = (y * pw + x) * 4;
                if (d > 2.5 * scale) {
                    buf[idx] = 0; buf[idx + 1] = 0; buf[idx + 2] = 0; buf[idx + 3] = 0;
                    continue;
                }
                if (d > 0.5) {
                    double shVal = Math.Exp(-d / (1.8 * scale)) * (primary ? 0.30 : 0.22);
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
                    bevel, (primary ? 13.0 : 12.0) * scale, 4.5 * scale,
                    tR, tG, tB, tA, boost, 0.14, out gr, out gg2, out gb);

                int ri = (int)Math.Round(gr); if (ri < 0) ri = 0; if (ri > 255) ri = 255;
                int gi = (int)Math.Round(gg2); if (gi < 0) gi = 0; if (gi > 255) gi = 255;
                int bi = (int)Math.Round(gb); if (bi < 0) bi = 0; if (bi > 255) bi = 255;
                buf[idx] = (byte)bi;
                buf[idx + 1] = (byte)gi;
                buf[idx + 2] = (byte)ri;
                buf[idx + 3] = (byte)Math.Round(mask * 255.0);
            }
        });
        var bmp = BitmapSource.Create(pw, ph, 96.0 * scale, 96.0 * scale, PixelFormats.Bgra32, null, buf, pw * 4);
        bmp.Freeze();
        return bmp;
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

function Get-InstallStatus([string]$TargetApp) {
    try {
        $t = Test-AppTarget $TargetApp $true
        $s = Select-RegionBuild $t.Server
        $a = Get-FileSha256 $t.Asar
        $reg = if ($s -eq $script:RegionPatched) { 'патч установлен' } elseif ($s -eq $script:RegionOriginal) { 'оригинал' } else { 'неизвестный' }
        $ui = if ($a -eq $script:AsarRussian) { 'русский (актуальный)' } elseif ($a -in $script:AsarPrevRussian) { 'русский (прежняя сборка)' } elseif ($a -eq $script:AsarOriginal) { 'оригинал' } else { 'неизвестный' }
        return @{ Ok = $true; Text = "Найдено: Antigravity $($script:ExpectedVersion) ($reg, интерфейс: $ui)" }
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
            $st = Get-InstallStatus $targetDir
            Write-Output $st.Text
            if (-not $st.Ok) { exit 1 }
        }
    }
    return
}

if ($NoGui) { return }

# Render refractive iOS 27 Liquid Glass scene and button textures over the OLED planet backdrop
$dpiScale = 1.25
try {
    $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
    $dpiScale = [Math]::Max(1.0, [Math]::Min(2.0, $g.DpiX / 96.0))
    $g.Dispose()
} catch {}
$renderScale = [Math]::Max(1.5, $dpiScale)

$W = 660; $H = 616
$pw = [int][Math]::Round($W * $renderScale)
$ph = [int][Math]::Round($H * $renderScale)
$rawBg = [LiquidGlassRenderer]::BuildWallpaper($pw, $ph, $PSScriptRoot)
$microBg = [LiquidGlassRenderer]::MicroBlurWallpaper($rawBg, $pw, $ph, [Math]::Max(2, [int][Math]::Round(2.0 * $renderScale)))
$pillBg = [LiquidGlassRenderer]::MicroBlurWallpaper($rawBg, $pw, $ph, [Math]::Max(5, [int][Math]::Round(5.5 * $renderScale)))

$sceneBmp = [LiquidGlassRenderer]::RenderScene($W, $H, $renderScale, $rawBg, $microBg,
    18, 18, 624, 580, 34,
    36, 36, 588, 544, 30,
    58, 134, 544, 58, 18,
    58, 290, 544, 68, 18,
    58, 372, 544, 146, 18)

$btnPriNorm        = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 58, 218, 264, 52, $renderScale, 3)
$btnPriHov         = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 58, 218, 264, 52, $renderScale, 4)
$btnPriPress       = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 58, 218, 264, 52, $renderScale, 5)
$btnSecNorm        = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 338, 218, 264, 52, $renderScale, 3)
$btnSecHov         = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 338, 218, 264, 52, $renderScale, 4)
$btnSecPress       = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 338, 218, 264, 52, $renderScale, 5)
$btnMiniNorm       = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 485, 145, 106, 36, $renderScale, 6)
$btnMiniHov        = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 485, 145, 106, 36, $renderScale, 7)
$btnMiniPress      = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 485, 145, 106, 36, $renderScale, 8)
$btnConflictsNorm  = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 424, 58, 138, 32, $renderScale, 6)
$btnConflictsHov   = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 424, 58, 138, 32, $renderScale, 7)
$btnConflictsPress = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 424, 58, 138, 32, $renderScale, 8)
$btnCloseNorm      = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 570, 58, 32, 32, $renderScale, 6)
$btnCloseHov       = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 570, 58, 32, 32, $renderScale, 7)
$btnClosePress     = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 570, 58, 32, 32, $renderScale, 8)
$btnVpnTgNorm      = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 74, 474, 248, 32, $renderScale, 6)
$btnVpnTgHov       = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 74, 474, 248, 32, $renderScale, 7)
$btnVpnTgPress     = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 74, 474, 248, 32, $renderScale, 8)
$btnVpnWebNorm     = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 338, 474, 248, 32, $renderScale, 6)
$btnVpnWebHov      = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 338, 474, 248, 32, $renderScale, 7)
$btnVpnWebPress    = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 338, 474, 248, 32, $renderScale, 8)
$resultCardBmp     = [LiquidGlassRenderer]::RenderGlassCardAt($rawBg, $pillBg, $W, $H, 80, 163, 500, 290, 28, $renderScale)
$btnResultOkNorm   = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 226, 385, 208, 46, $renderScale, 0)
$btnResultOkHov    = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 226, 385, 208, 46, $renderScale, 1)
$btnResultOkPress  = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 226, 385, 208, 46, $renderScale, 2)
$btnResultYesNorm  = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 133, 385, 212, 46, $renderScale, 0)
$btnResultYesHov   = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 133, 385, 212, 46, $renderScale, 1)
$btnResultYesPress = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 133, 385, 212, 46, $renderScale, 2)
$btnResultNoNorm   = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 359, 385, 168, 46, $renderScale, 3)
$btnResultNoHov    = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 359, 385, 168, 46, $renderScale, 4)
$btnResultNoPress  = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 359, 385, 168, 46, $renderScale, 5)
$btnResultClsNorm  = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 532, 179, 32, 32, $renderScale, 6)
$btnResultClsHov   = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 532, 179, 32, 32, $renderScale, 7)
$btnResultClsPress = [LiquidGlassRenderer]::RenderGlassPillAt($rawBg, $pillBg, $W, $H, 532, 179, 32, 32, $renderScale, 8)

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
        FontFamily="Segoe UI">
    <Window.Resources>
        <DropShadowEffect x:Key="CrispTextShadow" Color="#000000" BlurRadius="4.5" ShadowDepth="2.2" Direction="300" Opacity="1" RenderingBias="Quality"/>
        <DropShadowEffect x:Key="AmbientTextHalo" Color="#000000" BlurRadius="10" ShadowDepth="0" Opacity="0.98" RenderingBias="Quality"/>
        <ControlTemplate x:Key="GlassButtonTemplate" TargetType="Button">
            <Grid x:Name="BtnRoot" Background="Transparent" ClipToBounds="True">
                <Image x:Name="ImgNorm" Stretch="Fill" Source="{Binding Tag.Normal, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgHov" Stretch="Fill" Opacity="0" IsHitTestVisible="False" Source="{Binding Tag.Hover, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Image x:Name="ImgPress" Stretch="Fill" Opacity="0" IsHitTestVisible="False" Source="{Binding Tag.Pressed, RelativeSource={RelativeSource TemplatedParent}}"/>
                <Canvas x:Name="RippleCanvas" IsHitTestVisible="False" ClipToBounds="True"/>
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True" Effect="{StaticResource AmbientTextHalo}"/>
            </Grid>
            <ControlTemplate.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Setter TargetName="ImgHov" Property="Opacity" Value="1"/>
                </Trigger>
                <Trigger Property="IsPressed" Value="True">
                    <Setter TargetName="ImgPress" Property="Opacity" Value="1"/>
                    <Setter TargetName="BtnRoot" Property="Margin" Value="0,1,0,-1"/>
                </Trigger>
                <Trigger Property="IsEnabled" Value="False">
                    <Setter TargetName="BtnRoot" Property="Opacity" Value="0.55"/>
                </Trigger>
            </ControlTemplate.Triggers>
        </ControlTemplate>
    </Window.Resources>
    <Grid x:Name="DragSurface" Width="$W" Height="$H" Background="Transparent" UseLayoutRounding="True" SnapsToDevicePixels="True">
        <Image x:Name="SceneImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
        <Border Margin="36,36,36,36" CornerRadius="30" Background="Transparent">
            <Grid>
                <Grid Margin="22,22,22,20" Effect="{StaticResource AmbientTextHalo}">
                    <!-- Clean Header -->
                    <Grid VerticalAlignment="Top" Height="54">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" VerticalAlignment="Center">
                            <TextBlock Text="Antigravity" Foreground="#FFFFFFFF" FontSize="23" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
                            <TextBlock Text="$subHintText" Foreground="#E6F2FF" FontSize="12.5" Margin="0,3,0,0"
                                       Effect="{StaticResource CrispTextShadow}"/>
                        </StackPanel>
                        <Button Grid.Column="1" Width="138" Height="32" Margin="0,0,8,0" VerticalAlignment="Top" Cursor="Hand"
                                x:Name="ConflictsBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                ToolTip="Проверить следы старых модов и DNS-патчей Antigravity">
                            <TextBlock Text="Старые моды…" Foreground="#FFFFFFFF" FontSize="12" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
                        </Button>
                        <Button Grid.Column="2" Width="32" Height="32" VerticalAlignment="Top" Cursor="Hand"
                                x:Name="CloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <TextBlock Text="✕" Foreground="#FFFFFFFF" FontSize="12.5" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
                        </Button>
                    </Grid>

                    <!-- Path Capsule -->
                    <Grid VerticalAlignment="Top" Margin="0,76,0,0" Height="58">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" VerticalAlignment="Center" Margin="16,0,10,0">
                            <TextBlock Text="Папка Antigravity" Foreground="#CCFFFFFF" FontSize="11" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
                            <TextBox x:Name="PathBox" Background="Transparent" BorderThickness="0"
                                     Foreground="#FFFFFFFF" CaretBrush="#5AC8FA" FontSize="12.5"
                                     Padding="0,2,0,0" VerticalContentAlignment="Center"
                                     Effect="{StaticResource CrispTextShadow}"/>
                        </StackPanel>
                        <Button Grid.Column="1" Width="106" Height="36" Margin="0,0,11,0" Cursor="Hand"
                                x:Name="BrowseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <TextBlock Text="Выбрать…" Foreground="#FFFFFFFF" FontSize="12.5" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
                        </Button>
                    </Grid>

                    <!-- Action Pills -->
                    <Grid VerticalAlignment="Top" Margin="0,158,0,0" Height="56">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="16"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Button Grid.Column="0" Height="52" Cursor="Hand"
                                x:Name="InstallBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <TextBlock x:Name="InstallLabel" Text="Установить" Foreground="#FFFFFFFF" FontSize="15" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
                        </Button>
                        <Button Grid.Column="2" Height="52" Cursor="Hand"
                                x:Name="RestoreBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                            <TextBlock x:Name="RestoreLabel" Text="Восстановить" Foreground="#FFFFFFFF" FontSize="15" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
                        </Button>
                    </Grid>

                    <!-- Status Glass Footer -->
                    <Grid VerticalAlignment="Top" Margin="0,232,0,0" Height="68">
                        <Grid Margin="16,10,16,10">
                            <Grid.RowDefinitions>
                                <RowDefinition Height="*"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Ellipse x:Name="StatusDot" Width="10" Height="10" SnapsToDevicePixels="False"
                                         Fill="#30D158" Margin="0,5,10,0" VerticalAlignment="Top"/>
                                <TextBlock x:Name="StatusText" TextWrapping="Wrap" Foreground="#FFFFFFFF" FontSize="12.5"
                                           MaxWidth="492" VerticalAlignment="Center"
                                           Effect="{StaticResource CrispTextShadow}"
                                           Text="Закройте Antigravity перед установкой."/>
                            </StackPanel>
                            <ProgressBar x:Name="BusyBar" Grid.Row="1" Height="4" Margin="0,6,0,0"
                                         IsIndeterminate="True" Visibility="Collapsed"
                                         Foreground="#5AC8FA" Background="#33FFFFFF" BorderThickness="0"/>
                        </Grid>
                    </Grid>

                    <!-- VPN Requirement & Sponsor Links Glass Capsule -->
                    <Grid VerticalAlignment="Top" Margin="0,314,0,0" Height="146">
                        <StackPanel Margin="16,12,16,48" VerticalAlignment="Top">
                            <TextBlock Text="Для использования Antigravity нужен VPN"
                                       Foreground="#FFFFFFFF" FontSize="12.5" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
                            <TextBlock TextWrapping="Wrap" Foreground="#EBF4FF" FontSize="11.5" Margin="0,4,0,0"
                                       Effect="{StaticResource CrispTextShadow}"
                                       Text="🌐 Если вам нужен хороший VPN, который работает с Gemini и NotebookLM, также подойдёт для смены региона Epic Games Store, с рабочими белыми списками и большим количеством серверов, то можете его купить по одной из ссылок:"/>
                        </StackPanel>
                        <Grid VerticalAlignment="Bottom" Margin="16,0,16,12" Height="32">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="16"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Button Grid.Column="0" Height="32" Cursor="Hand"
                                    x:Name="VpnTgBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                    ToolTip="https://t.me/Geodema_bot?start=p_aa8d022b">
                                <TextBlock Text="Telegram: t.me/Geodema_bot" Foreground="#FFFFFFFF" FontSize="12" FontWeight="SemiBold"
                                           Effect="{StaticResource CrispTextShadow}"/>
                            </Button>
                            <Button Grid.Column="2" Height="32" Cursor="Hand"
                                    x:Name="VpnWebBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0"
                                    ToolTip="https://magnit.help/paa8d022b">
                                <TextBlock Text="Сайт VPN: magnit.help/paa8d022b" Foreground="#FFFFFFFF" FontSize="12" FontWeight="SemiBold"
                                           Effect="{StaticResource CrispTextShadow}"/>
                            </Button>
                        </Grid>
                    </Grid>

                    <!-- Subtle bottom hint -->
                    <TextBlock VerticalAlignment="Bottom" HorizontalAlignment="Center" Margin="0,0,0,2"
                               Foreground="#E6FFFFFF" FontSize="11"
                               Effect="{StaticResource CrispTextShadow}"
                               Text="Резервная копия оригиналов сохраняется автоматически · Для использования Antigravity нужен VPN"/>
                </Grid>

                <!-- Auto-detection failure prompt menu -->
                <Border x:Name="NotFoundOverlay" Visibility="Collapsed" CornerRadius="30"
                        Background="#EB070B16" BorderBrush="#99FFFFFF" BorderThickness="1">
                    <Grid Margin="22,22,22,20" Effect="{StaticResource AmbientTextHalo}">
                        <Button Width="32" Height="32" HorizontalAlignment="Right" VerticalAlignment="Top" Cursor="Hand"
                                x:Name="ModalCloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <TextBlock Text="✕" Foreground="#FFFFFFFF" FontSize="12.5" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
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
                                           HorizontalAlignment="Center" VerticalAlignment="Center"
                                           Effect="{StaticResource CrispTextShadow}"/>
                            </Border>
                            <TextBlock Text="Расположение Antigravity не найдено" Foreground="#FFFFFFFF"
                                       FontSize="19" FontWeight="SemiBold" HorizontalAlignment="Center"
                                       TextAlignment="Center" Effect="{StaticResource CrispTextShadow}"/>
                            <TextBlock Text="Автоматически определить путь к Antigravity при запуске не удалось. Выберите папку установки вручную (где находится файл Antigravity.exe)."
                                       Foreground="#E6F2FF" FontSize="13" TextWrapping="Wrap" TextAlignment="Center"
                                       Margin="0,10,0,0" Effect="{StaticResource CrispTextShadow}"/>
                            <TextBlock x:Name="ModalHintText" Visibility="Collapsed"
                                       Foreground="#FFD60A" FontSize="12" TextWrapping="Wrap" TextAlignment="Center"
                                       Margin="0,12,0,0" Effect="{StaticResource CrispTextShadow}"/>
                            <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,22,0,0">
                                <Button Width="212" Height="46" Cursor="Hand"
                                        x:Name="ModalBrowseBtn" Template="{StaticResource GlassButtonTemplate}"
                                        FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                    <TextBlock Text="Выбрать папку…" Foreground="#FFFFFFFF" FontSize="14" FontWeight="SemiBold"
                                               Effect="{StaticResource CrispTextShadow}"/>
                                </Button>
                                <Button Width="182" Height="46" Margin="14,0,0,0" Cursor="Hand"
                                        x:Name="ModalManualBtn" Template="{StaticResource GlassButtonTemplate}"
                                        FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                    <TextBlock Text="Указать вручную" Foreground="#FFFFFFFF" FontSize="14" FontWeight="SemiBold"
                                               Effect="{StaticResource CrispTextShadow}"/>
                                </Button>
                            </StackPanel>
                        </StackPanel>
                    </Grid>
                </Border>

                <!-- iOS 27 Liquid Glass result & confirmation modal -->
                <Grid x:Name="ResultOverlay" Visibility="Collapsed">
                    <Border CornerRadius="30" Background="#9E02050D"/>
                    <Grid Width="500" Height="290" HorizontalAlignment="Center" VerticalAlignment="Center">
                        <Image x:Name="ResultCardImg" Stretch="Fill" RenderOptions.BitmapScalingMode="HighQuality"/>
                        <Button Width="32" Height="32" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,16,16,0" Cursor="Hand"
                                x:Name="ResultCloseBtn" Template="{StaticResource GlassButtonTemplate}"
                                FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" ToolTip="Закрыть">
                            <TextBlock Text="✕" Foreground="#FFFFFFFF" FontSize="12.5" FontWeight="SemiBold"
                                       Effect="{StaticResource CrispTextShadow}"/>
                        </Button>
                        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="436" Margin="28,18,28,74">
                            <Border x:Name="ResultIconBadge" Width="52" Height="52" CornerRadius="17" HorizontalAlignment="Center"
                                    BorderThickness="1" BorderBrush="#99FFFFFF" Margin="0,0,0,14">
                                <Border.Background>
                                    <LinearGradientBrush x:Name="ResultBadgeBrush" StartPoint="0,0" EndPoint="1,1">
                                        <GradientStop Color="#E634C759" Offset="0"/>
                                        <GradientStop Color="#E600C7BE" Offset="1"/>
                                    </LinearGradientBrush>
                                </Border.Background>
                                <TextBlock x:Name="ResultIconGlyph" Text="✓" Foreground="#FFFFFFFF" FontSize="24" FontWeight="Bold"
                                           HorizontalAlignment="Center" VerticalAlignment="Center"
                                           Effect="{StaticResource CrispTextShadow}"/>
                            </Border>
                            <TextBlock x:Name="ResultTitleText" Text="Готово" Foreground="#FFFFFFFF"
                                       FontSize="19" FontWeight="SemiBold" HorizontalAlignment="Center"
                                       TextAlignment="Center" Effect="{StaticResource CrispTextShadow}"/>
                            <TextBlock x:Name="ResultMessageText" Text=""
                                       Foreground="#EBF4FF" FontSize="13.2" LineHeight="18.5" TextWrapping="Wrap" TextAlignment="Center"
                                       MaxHeight="88" TextTrimming="CharacterEllipsis"
                                       Margin="0,10,0,0" Effect="{StaticResource CrispTextShadow}"/>
                        </StackPanel>
                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Bottom" Margin="0,0,0,22">
                            <Button Width="208" Height="46" Cursor="Hand"
                                    x:Name="ResultOkBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock Text="ОК" Foreground="#FFFFFFFF" FontSize="14.5" FontWeight="SemiBold"
                                           Effect="{StaticResource CrispTextShadow}"/>
                            </Button>
                            <Button Width="212" Height="46" Cursor="Hand" Visibility="Collapsed"
                                    x:Name="ResultYesBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock Text="Открыть и удалить" Foreground="#FFFFFFFF" FontSize="14" FontWeight="SemiBold"
                                           Effect="{StaticResource CrispTextShadow}"/>
                            </Button>
                            <Button Width="168" Height="46" Margin="14,0,0,0" Cursor="Hand" Visibility="Collapsed"
                                    x:Name="ResultNoBtn" Template="{StaticResource GlassButtonTemplate}"
                                    FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0">
                                <TextBlock Text="Позже" Foreground="#FFFFFFFF" FontSize="14" FontWeight="SemiBold"
                                           Effect="{StaticResource CrispTextShadow}"/>
                            </Button>
                        </StackPanel>
                    </Grid>
                </Grid>
            </Grid>
        </Border>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$win = [Windows.Markup.XamlReader]::Load($reader)

$SceneImg = $win.FindName('SceneImg'); $SceneImg.Source = $sceneBmp
$DragSurface = $win.FindName('DragSurface')
$ConflictsBtn = $win.FindName('ConflictsBtn')
$CloseBtn = $win.FindName('CloseBtn')
$BrowseBtn = $win.FindName('BrowseBtn')
$InstallBtn = $win.FindName('InstallBtn')
$RestoreBtn = $win.FindName('RestoreBtn')
$PathBox = $win.FindName('PathBox'); $PathBox.Text = $targetDir
$StatusDot = $win.FindName('StatusDot')
$StatusText = $win.FindName('StatusText')
$BusyBar = $win.FindName('BusyBar')
$NotFoundOverlay = $win.FindName('NotFoundOverlay')
$ModalCloseBtn = $win.FindName('ModalCloseBtn')
$ModalBrowseBtn = $win.FindName('ModalBrowseBtn')
$ModalManualBtn = $win.FindName('ModalManualBtn')
$ModalHintText = $win.FindName('ModalHintText')
$VpnTgBtn = $win.FindName('VpnTgBtn')
$VpnWebBtn = $win.FindName('VpnWebBtn')
$ResultOverlay = $win.FindName('ResultOverlay')
$ResultCardImg = $win.FindName('ResultCardImg'); $ResultCardImg.Source = $resultCardBmp
$ResultCloseBtn = $win.FindName('ResultCloseBtn')
$ResultIconBadge = $win.FindName('ResultIconBadge')
$ResultIconGlyph = $win.FindName('ResultIconGlyph')
$ResultTitleText = $win.FindName('ResultTitleText')
$ResultMessageText = $win.FindName('ResultMessageText')
$ResultOkBtn = $win.FindName('ResultOkBtn')
$ResultYesBtn = $win.FindName('ResultYesBtn')
$ResultNoBtn = $win.FindName('ResultNoBtn')

$CloseBtn.Tag       = [pscustomobject]@{ Normal = $btnCloseNorm; Hover = $btnCloseHov; Pressed = $btnClosePress }
$ModalCloseBtn.Tag  = [pscustomobject]@{ Normal = $btnCloseNorm; Hover = $btnCloseHov; Pressed = $btnClosePress }
$ConflictsBtn.Tag   = [pscustomobject]@{ Normal = $btnConflictsNorm; Hover = $btnConflictsHov; Pressed = $btnConflictsPress }
$BrowseBtn.Tag      = [pscustomobject]@{ Normal = $btnMiniNorm;  Hover = $btnMiniHov;  Pressed = $btnMiniPress }
$InstallBtn.Tag     = [pscustomobject]@{ Normal = $btnPriNorm;   Hover = $btnPriHov;   Pressed = $btnPriPress }
$RestoreBtn.Tag     = [pscustomobject]@{ Normal = $btnSecNorm;   Hover = $btnSecHov;   Pressed = $btnSecPress }
$ModalBrowseBtn.Tag = [pscustomobject]@{ Normal = $btnPriNorm;   Hover = $btnPriHov;   Pressed = $btnPriPress }
$ModalManualBtn.Tag = [pscustomobject]@{ Normal = $btnSecNorm;   Hover = $btnSecHov;   Pressed = $btnSecPress }
$VpnTgBtn.Tag       = [pscustomobject]@{ Normal = $btnVpnTgNorm; Hover = $btnVpnTgHov; Pressed = $btnVpnTgPress }
$VpnWebBtn.Tag      = [pscustomobject]@{ Normal = $btnVpnWebNorm; Hover = $btnVpnWebHov; Pressed = $btnVpnWebPress }
$ResultCloseBtn.Tag = [pscustomobject]@{ Normal = $btnResultClsNorm; Hover = $btnResultClsHov; Pressed = $btnResultClsPress }
$ResultOkBtn.Tag    = [pscustomobject]@{ Normal = $btnResultOkNorm;  Hover = $btnResultOkHov;  Pressed = $btnResultOkPress }
$ResultYesBtn.Tag   = [pscustomobject]@{ Normal = $btnResultYesNorm; Hover = $btnResultYesHov; Pressed = $btnResultYesPress }
$ResultNoBtn.Tag    = [pscustomobject]@{ Normal = $btnResultNoNorm;  Hover = $btnResultNoHov;  Pressed = $btnResultNoPress }

$script:GlassStrokeHoverBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(148, 215, 244, 255))
$script:GlassStrokeHoverBrush.Freeze()
$script:GlassStrokeClickBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(232, 238, 250, 255))
$script:GlassStrokeClickBrush.Freeze()
$script:GlassStrokeEchoBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(172, 130, 224, 255))
$script:GlassStrokeEchoBrush.Freeze()

$script:WaterHoverFillBrush = New-Object System.Windows.Media.RadialGradientBrush
$script:WaterHoverFillBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(52, 125, 220, 255)), 0.0))
$script:WaterHoverFillBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(30, 235, 248, 255)), 0.65))
$script:WaterHoverFillBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(0, 255, 255, 255)), 1.0))
$script:WaterHoverFillBrush.Freeze()

$script:WaterClickFillBrush = New-Object System.Windows.Media.RadialGradientBrush
$script:WaterClickFillBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(88, 100, 210, 255)), 0.0))
$script:WaterClickFillBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(46, 200, 242, 255)), 0.62))
$script:WaterClickFillBrush.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Color]::FromArgb(0, 255, 255, 255)), 1.0))
$script:WaterClickFillBrush.Freeze()

$script:WaterEaseCubic = New-Object System.Windows.Media.Animation.CubicEase
$script:WaterEaseCubic.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
$script:WaterEaseCubic.Freeze()
$script:WaterEaseQuart = New-Object System.Windows.Media.Animation.QuarticEase
$script:WaterEaseQuart.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
$script:WaterEaseQuart.Freeze()

function Sync-ButtonRippleClip($btn, $canvas) {
    if ($null -eq $canvas) { return }
    $bw = if ($btn.ActualWidth -gt 4) { $btn.ActualWidth } else { $btn.Width }
    $bh = if ($btn.ActualHeight -gt 4) { $btn.ActualHeight } else { $btn.Height }
    if ($bw -le 4 -or $bh -le 4 -or [double]::IsNaN($bw) -or [double]::IsNaN($bh)) { return }
    $rad = [Math]::Max(4.0, ($bh - 4.0) * 0.5)
    $rect = New-Object System.Windows.Rect 2.0, 2.0, ($bw - 4.0), ($bh - 4.0)
    $clip = New-Object System.Windows.Media.RectangleGeometry $rect, $rad, $rad
    $clip.Freeze()
    $canvas.Clip = $clip
}

function Spawn-WaterWave($btn, [double]$x, [double]$y, [bool]$isClick) {
    if (-not $btn.IsEnabled) { return }
    $btn.ApplyTemplate() | Out-Null
    $canvas = $btn.Template.FindName('RippleCanvas', $btn)
    if ($null -eq $canvas) { return }
    if ($null -eq $canvas.Clip) { Sync-ButtonRippleClip $btn $canvas }

    while ($canvas.Children.Count -ge 10) {
        $canvas.Children.RemoveAt(0)
    }

    $bw = [Math]::Max(32.0, $btn.ActualWidth)
    $bh = [Math]::Max(32.0, $btn.ActualHeight)
    $waves = if ($isClick) {
        $maxSpan = [Math]::Max($bw, $bh) * 1.35
        @(
            @{ Base = 18.0; Target = [Math]::Max(86.0, $maxSpan); StartOp = 0.78; Dur = 560; Delay = 0;  Thick = 2.1; Stroke = $script:GlassStrokeClickBrush; Fill = $script:WaterClickFillBrush; Ease = $script:WaterEaseQuart },
            @{ Base = 16.0; Target = [Math]::Max(72.0, $maxSpan * 0.86); StartOp = 0.62; Dur = 640; Delay = 90; Thick = 1.4; Stroke = $script:GlassStrokeEchoBrush;  Fill = $null;                      Ease = $script:WaterEaseCubic }
        )
    } else {
        $hoverSpan = [Math]::Min(128.0, [Math]::Max(68.0, $bw * 0.48))
        @(
            @{ Base = 18.0; Target = $hoverSpan; StartOp = 0.46; Dur = 540; Delay = 0; Thick = 1.35; Stroke = $script:GlassStrokeHoverBrush; Fill = $script:WaterHoverFillBrush; Ease = $script:WaterEaseCubic }
        )
    }

    foreach ($w in $waves) {
        $el = New-Object System.Windows.Shapes.Ellipse
        $el.Width = $w.Base
        $el.Height = $w.Base
        $el.Stroke = $w.Stroke
        $el.StrokeThickness = $w.Thick
        if ($null -ne $w.Fill) { $el.Fill = $w.Fill }
        $el.Opacity = 0.0
        $el.IsHitTestVisible = $false
        $el.RenderTransformOrigin = New-Object System.Windows.Point 0.5, 0.5
        $sc = New-Object System.Windows.Media.ScaleTransform 0.45, 0.45
        $el.RenderTransform = $sc
        [System.Windows.Controls.Canvas]::SetLeft($el, $x - ($w.Base * 0.5))
        [System.Windows.Controls.Canvas]::SetTop($el, $y - ($w.Base * 0.5))
        [void]$canvas.Children.Add($el)

        $endScale = $w.Target / $w.Base
        $dur = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds($w.Dur))
        $scAnim = New-Object System.Windows.Media.Animation.DoubleAnimation 0.45, $endScale, $dur
        $scAnim.EasingFunction = $w.Ease

        $opAnim = New-Object System.Windows.Media.Animation.DoubleAnimation $w.StartOp, 0.0, $dur
        $opAnim.EasingFunction = $script:WaterEaseCubic
        if ($w.Delay -gt 0) {
            $begin = [TimeSpan]::FromMilliseconds($w.Delay)
            $scAnim.BeginTime = $begin
            $opAnim.BeginTime = $begin
        }

        $targetCanvas = $canvas
        $targetEl = $el
        $opAnim.Add_Completed({
            try { [void]$targetCanvas.Children.Remove($targetEl) } catch {}
        }.GetNewClosure())

        $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $scAnim)
        $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $scAnim)
        $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $opAnim)
    }
}

function Attach-GlassWaterRipples($btn) {
    if ($null -eq $btn) { return }
    $btn.Resources['RippleState'] = @{ LastTicks = [Environment]::TickCount - 1000; LastX = -999.0; LastY = -999.0 }
    $btn.Add_Loaded({
        param($s, $e)
        try {
            [void]$s.ApplyTemplate()
            if ($null -ne $s.Template) {
                $c = $s.Template.FindName('RippleCanvas', $s)
                if ($null -ne $c) { Sync-ButtonRippleClip $s $c }
            }
        } catch {}
    })
    $btn.Add_SizeChanged({
        param($s, $e)
        try {
            if ($null -ne $s.Template -and $s.IsLoaded) {
                $c = $s.Template.FindName('RippleCanvas', $s)
                if ($null -ne $c) { Sync-ButtonRippleClip $s $c }
            }
        } catch {}
    })
    $btn.Add_MouseEnter({
        param($s, $e)
        $pos = $e.GetPosition($s)
        $st = $s.Resources['RippleState']
        $st.LastTicks = [Environment]::TickCount
        $st.LastX = $pos.X; $st.LastY = $pos.Y
        Spawn-WaterWave $s $pos.X $pos.Y $false
    })
    $btn.Add_MouseMove({
        param($s, $e)
        $pos = $e.GetPosition($s)
        $st = $s.Resources['RippleState']
        $now = [Environment]::TickCount
        if (($now - $st.LastTicks) -lt 45) { return }
        $dx = $pos.X - $st.LastX; $dy = $pos.Y - $st.LastY
        if (($dx * $dx + $dy * $dy) -lt 121.0) { return }
        $st.LastTicks = $now
        $st.LastX = $pos.X; $st.LastY = $pos.Y
        Spawn-WaterWave $s $pos.X $pos.Y $false
    })
    $btn.Add_PreviewMouseLeftButtonDown({
        param($s, $e)
        $pos = $e.GetPosition($s)
        Spawn-WaterWave $s $pos.X $pos.Y $true
    })
}

foreach ($glassBtn in @(
    $CloseBtn, $ConflictsBtn, $BrowseBtn, $InstallBtn, $RestoreBtn,
    $VpnTgBtn, $VpnWebBtn, $ModalCloseBtn, $ModalBrowseBtn, $ModalManualBtn,
    $ResultCloseBtn, $ResultOkBtn, $ResultYesBtn, $ResultNoBtn
)) {
    Attach-GlassWaterRipples $glassBtn
}

$script:ResultOnYes = $null
function Hide-ResultModal {
    $ResultOverlay.Visibility = 'Collapsed'
    $script:ResultOnYes = $null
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
        $ResultYesBtn.Content.Text = $YesText
        $ResultNoBtn.Content.Text = $NoText
    } else {
        $ResultOkBtn.Visibility = 'Visible'
        $ResultYesBtn.Visibility = 'Collapsed'
        $ResultNoBtn.Visibility = 'Collapsed'
    }
    $ResultOverlay.Visibility = 'Visible'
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
$CloseBtn.Add_Click({ $win.Close() })

$script:LastStatusTicks = [Environment]::TickCount
function Apply-StatusResult($st) {
    $script:LastStatusTicks = [Environment]::TickCount
    if ($st.Ok) {
        $StatusDot.Fill = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#30D158')
        $StatusText.Text = $st.Text + '. Закройте Antigravity перед изменением.'
    } else {
        $StatusDot.Fill = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#FF9F0A')
        $StatusText.Text = $st.Text
    }
}
function Update-LiveStatus {
    Apply-StatusResult (Get-InstallStatus $PathBox.Text.Trim())
}
$script:StatusWorker = $null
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
        if ($null -ne $res) { Apply-StatusResult $res }
    } catch {} finally {
        $sw.Ps.Dispose()
        $sw.Pool.Close()
        $sw.Pool.Dispose()
    }
})
function Start-LiveStatusCheck {
    if ($null -ne $script:Worker -or $null -ne $script:StatusWorker) { return }
    $curPath = $PathBox.Text.Trim()
    try {
        $pool = [RunspaceFactory]::CreateRunspacePool(1, 1)
        $pool.Open()
        $ps = [PowerShell]::Create()
        $ps.RunspacePool = $pool
        [void]$ps.AddScript({
            param($scriptFile, $appDir)
            $ErrorActionPreference = 'Stop'
            $global:LASTEXITCODE = 0
            $txt = & $scriptFile -Action status -AppPath $appDir 2>&1 | Out-String
            return @{ Ok = ($global:LASTEXITCODE -eq 0); Text = $txt.Trim() }
        }).AddArgument($PSCommandPath).AddArgument($curPath)
        $handle = $ps.BeginInvoke()
        $script:StatusWorker = @{ Ps = $ps; Pool = $pool; Handle = $handle }
        $script:StatusTimer.Start()
    } catch {
        Update-LiveStatus
    }
}
$StatusDot.Fill = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#64D2FF')
$StatusText.Text = 'Проверка состояния Antigravity…'
$PathBox.Add_LostFocus({ if ($null -eq $script:Worker) { Start-LiveStatusCheck } })
$win.Add_Activated({
    if ($null -eq $script:Worker -and $ResultOverlay.Visibility -ne 'Visible' -and $NotFoundOverlay.Visibility -ne 'Visible') {
        if (([Environment]::TickCount - $script:LastStatusTicks) -gt 10000) {
            Start-LiveStatusCheck
        }
    }
})

function Select-AntigravityFolder {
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
        Update-LiveStatus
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
    $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$conflicts`"")
    if ($AutoSelect) { $argsList += '-AutoSelect' }
    $curPath = $PathBox.Text.Trim()
    if (-not [string]::IsNullOrWhiteSpace($curPath)) {
        $argsList += @('-AppPath', "`"$curPath`"")
    }
    if ($ElevateIfPossible) {
        try {
            Start-Process -FilePath 'powershell.exe' -ArgumentList $argsList -Verb RunAs
            return
        } catch {}
    }
    Start-Process -FilePath 'powershell.exe' -ArgumentList $argsList
}

$ConflictsBtn.Add_Click({
    if (-not $ConflictsBtn.IsEnabled) { return }
    Open-ConflictsDialog $false $false
})

$ModalCloseBtn.Add_Click({ $win.Close() })
$ModalManualBtn.Add_Click({
    $NotFoundOverlay.Visibility = 'Collapsed'
    $PathBox.Focus()
})
$ModalBrowseBtn.Add_Click({
    $picked = Select-AntigravityFolder
    if ([string]::IsNullOrWhiteSpace($picked)) { return }
    if (Test-AntigravityDir $picked) {
        $ModalHintText.Visibility = 'Collapsed'
        $NotFoundOverlay.Visibility = 'Collapsed'
    } else {
        $ModalHintText.Text = "В выбранной папке ($picked) не найдена установка Antigravity. Выберите папку с Antigravity.exe."
        $ModalHintText.Visibility = 'Visible'
    }
})

if ((-not $explicitPath) -and (-not $detected.Found)) {
    $NotFoundOverlay.Visibility = 'Visible'
}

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
        $StatusDot.Fill = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#30D158')
        $StatusText.Text = $msg
        $script:LastStatusTicks = [Environment]::TickCount
        Show-ResultModal 'Готово' $msg $false
    } catch {
        $errMsg = $_.Exception.InnerException.Message
        if ([string]::IsNullOrWhiteSpace($errMsg)) { $errMsg = $_.Exception.Message }
        $StatusDot.Fill = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#FF453A')
        $StatusText.Text = $errMsg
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
    $chosen = $PathBox.Text.Trim()
    Set-Busy $true
    $StatusDot.Fill = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#64D2FF')
    $StatusText.Text = if ($rollback) { 'Восстановление исходных файлов…' } elseif ($WithRussian) { 'Проверка файлов и сборка русского перевода…' } else { 'Применение регионального патча…' }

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
}

$InstallBtn.Add_Click({ Start-Action $false })
$RestoreBtn.Add_Click({ Start-Action $true })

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
        if ($candidates.Count -gt 0) {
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
    if (-not $script:InitialStatusDone) {
        $script:InitialStatusDone = $true
        Start-LiveStatusCheck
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
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath -ReadOnly
            } else {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath -ReadOnly -AppPath $appDir
            }
        }).AddArgument($conflicts).AddArgument($PathBox.Text.Trim())
        $handle = $ps.BeginInvoke()
        $script:ConflictWorker = @{ Ps = $ps; Pool = $pool; Handle = $handle }
        $script:ConflictTimer.Start()
    } catch {}
})

[void]$win.ShowDialog()
