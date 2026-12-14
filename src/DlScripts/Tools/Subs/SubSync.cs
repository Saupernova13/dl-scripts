// Audio-to-subtitle alignment for dl subs. Compiled on first use by Sync.ps1 (Add-Type),
// so it stays C# 5: Windows PowerShell 5.1 compiles with the old in-box compiler.
//
// Method: ffmpeg decodes a few short windows spread over the film. Each 10 ms frame gets a
// speech score from how loud the centre is against the sides (dialogue is mixed to the
// centre; music and effects are wide). Every window is correlated against the subtitle cue
// mask over a range of offsets and frame-rate scales, and the best (scale, offset) must be
// confirmed by most windows on its own, start to end. Same idea as ffsubsync, minus Python.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Text;

namespace DlSubs
{
    public class WindowResult
    {
        public double Start;
        public double Length;
        public double Offset;
        public double Coverage;
        public double Z;
        public bool Informative;
        public bool Supports;
    }

    public class SyncResult
    {
        public double Scale;
        public double Offset;
        public double Z;
        public int Support;
        public int Informative;
        public double MaxResidual;
        public double Refinement;
        public WindowResult[] Windows;
    }

    public static class AudioReader
    {
        // Per-frame centre-over-sides level (dB) for one window. The filter must output two
        // channels: centre in c0, sides in c1.
        public static float[] ReadLevels(string ffmpeg, string file, int audioStream, string filter,
                                         double start, double length, int rate, double frameSec)
        {
            var psi = new ProcessStartInfo();
            psi.FileName = ffmpeg;
            psi.Arguments = string.Format(CultureInfo.InvariantCulture,
                "-nostdin -v error -ss {0:0.###} -t {1:0.###} -i \"{2}\" -map 0:a:{3} -vn -sn -dn -af \"{4}\" -ac 2 -ar {5} -f s16le -",
                start, length, file, audioStream, filter, rate);
            psi.UseShellExecute = false;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            psi.CreateNoWindow = true;
            var err = new StringBuilder();
            using (var p = new Process())
            {
                p.StartInfo = psi;
                p.ErrorDataReceived += (s, e) => { if (e.Data != null) lock (err) err.AppendLine(e.Data); };
                p.Start();
                p.BeginErrorReadLine();
                int frameLen = (int)Math.Round(rate * frameSec);
                var frames = new List<float>((int)(length / frameSec) + 16);
                var stream = p.StandardOutput.BaseStream;
                var buf = new byte[frameLen * 4 * 256];
                int carry = 0, n = 0;
                double a0 = 0, a1 = 0;
                while (true)
                {
                    int got = stream.Read(buf, carry, buf.Length - carry);
                    if (got <= 0) break;
                    int total = carry + got;
                    int usable = total - (total % 4);
                    for (int i = 0; i < usable; i += 4)
                    {
                        short c0 = (short)(buf[i] | (buf[i + 1] << 8));
                        short c1 = (short)(buf[i + 2] | (buf[i + 3] << 8));
                        a0 += (double)c0 * c0;
                        a1 += (double)c1 * c1;
                        if (++n == frameLen)
                        {
                            frames.Add((float)(10.0 * Math.Log10((a0 / n + 1.0) / (a1 / n + 1.0))));
                            a0 = 0; a1 = 0; n = 0;
                        }
                    }
                    carry = total - usable;
                    for (int i = 0; i < carry; i++) buf[i] = buf[usable + i];
                }
                p.WaitForExit();
                if (p.ExitCode != 0 && frames.Count == 0)
                    throw new InvalidOperationException("ffmpeg failed: " + err.ToString().Trim());
                return frames.ToArray();
            }
        }
    }

    public static class Aligner
    {
        const double Clip = 2.5;
        const int ModulationHalf = 25;   // +-0.25 s at 10 ms frames: syllable-rate modulation
        const int DetrendHalf = 250;     // +-2.5 s: removes the slow dialogue-density hump
        const double HeadSeconds = 1.5;  // cue start used by the final refinement
        const double RefineSeconds = 0.6;

        static double[] ClipZ(double[] y)
        {
            int n = y.Length;
            var r = new double[n];
            if (n == 0) return r;
            double mean = 0; for (int i = 0; i < n; i++) mean += y[i]; mean /= n;
            double sd = 0; for (int i = 0; i < n; i++) sd += (y[i] - mean) * (y[i] - mean);
            sd = Math.Sqrt(sd / n); if (sd < 1e-6) sd = 1;
            for (int i = 0; i < n; i++)
            {
                double z = (y[i] - mean) / sd;
                r[i] = z > Clip ? Clip : (z < -Clip ? -Clip : z);
            }
            return r;
        }

        // Speech score per frame: the centre-over-sides level plus its local modulation.
        public static double[] SpeechScore(float[] levels)
        {
            int n = levels.Length;
            var raw = new double[n];
            var mod = new double[n];
            var p = new double[n + 1];
            var q = new double[n + 1];
            for (int i = 0; i < n; i++)
            {
                raw[i] = levels[i];
                p[i + 1] = p[i] + levels[i];
                q[i + 1] = q[i] + (double)levels[i] * levels[i];
            }
            for (int i = 0; i < n; i++)
            {
                int a = Math.Max(0, i - ModulationHalf), b = Math.Min(n, i + ModulationHalf + 1), k = b - a;
                double m = (p[b] - p[a]) / k;
                mod[i] = Math.Sqrt(Math.Max(0, (q[b] - q[a]) / k - m * m));
            }
            raw = ClipZ(raw);
            mod = ClipZ(mod);
            for (int i = 0; i < n; i++) raw[i] += mod[i];
            return raw;
        }

        static double[] Prefix(double[] y)
        {
            var p = new double[y.Length + 1];
            for (int i = 0; i < y.Length; i++) p[i + 1] = p[i] + y[i];
            return p;
        }

        // Correlation of one window against the cue mask for lags lagFrom..lagTo frames.
        // Audio time of a cue = scale * subtitleTime + lag. head > 0 keeps only the first
        // head seconds of each cue.
        static double[] CurveRange(double[] prefix, int n, double winStart, double dt,
                                   double[] cs, double[] ce, double scale, int lagFrom, int lagTo, double head)
        {
            var curve = new double[lagTo - lagFrom + 1];
            double lo = winStart + lagFrom * dt, hi = winStart + n * dt + lagTo * dt;
            var idx = new List<int>();
            for (int k = 0; k < cs.Length; k++)
                if (scale * ce[k] >= lo && scale * cs[k] <= hi) idx.Add(k);
            for (int j = lagFrom; j <= lagTo; j++)
            {
                double b = j * dt, sum = 0;
                for (int q = 0; q < idx.Count; q++)
                {
                    int k = idx[q];
                    double end = head > 0 ? Math.Min(ce[k], cs[k] + head) : ce[k];
                    int a0 = (int)Math.Round((scale * cs[k] + b - winStart) / dt);
                    int a1 = (int)Math.Round((scale * end + b - winStart) / dt);
                    if (a1 <= 0 || a0 >= n) continue;
                    if (a0 < 0) a0 = 0;
                    if (a1 > n) a1 = n;
                    sum += prefix[a1] - prefix[a0];
                }
                curve[j - lagFrom] = sum;
            }
            return curve;
        }

        // Whole-cue correlation for lags -maxLag..maxLag, detrended.
        static double[] Curve(double[] prefix, int n, double winStart, double dt,
                              double[] cs, double[] ce, double scale, int maxLag)
        {
            var curve = CurveRange(prefix, n, winStart, dt, cs, ce, scale, -maxLag, maxLag, 0);
            var pc = Prefix(curve);
            var dc = new double[curve.Length];
            for (int i = 0; i < curve.Length; i++)
            {
                int a = Math.Max(0, i - DetrendHalf), b = Math.Min(curve.Length, i + DetrendHalf + 1);
                dc[i] = curve[i] - (pc[b] - pc[a]) / (b - a);
            }
            return dc;
        }

        static void Stats(double[] c, out double mean, out double sd)
        {
            mean = 0; foreach (var v in c) mean += v; mean /= c.Length;
            sd = 0; foreach (var v in c) sd += (v - mean) * (v - mean);
            sd = Math.Sqrt(sd / c.Length); if (sd < 1e-9) sd = 1e-9;
        }

        static int ArgMax(double[] c, int from, int to)
        {
            int best = from;
            for (int i = from; i <= to; i++) if (c[i] > c[best]) best = i;
            return best;
        }

        // Fraction of [start, start+len) covered by cues once mapped to audio time.
        static double Coverage(double[] cs, double[] ce, double scale, double offset, double start, double len)
        {
            double covered = 0, end = start + len;
            for (int k = 0; k < cs.Length; k++)
            {
                double a = Math.Max(start, scale * cs[k] + offset), b = Math.Min(end, scale * ce[k] + offset);
                if (b > a) covered += b - a;
            }
            return covered / len;
        }

        // windows: speech scores per window; winStarts: audio time of each window's first frame.
        // A window is informative when cues cover at least minCoverage of it, and supports the
        // answer when its own correlation at that answer reaches supportZ.
        public static SyncResult Align(double[] cueStart, double[] cueEnd, double[][] windows,
                                       double[] winStarts, double dt, double[] scales,
                                       double maxOffset, double tolerance, double supportZ,
                                       double minCoverage)
        {
            int maxLag = (int)Math.Round(maxOffset / dt);
            int tolLag = Math.Max(1, (int)Math.Round(tolerance / dt));
            var prefixes = new double[windows.Length][];
            for (int w = 0; w < windows.Length; w++) prefixes[w] = Prefix(windows[w]);

            SyncResult best = null;
            foreach (double scale in scales)
            {
                var curves = new double[windows.Length][];
                var means = new double[windows.Length];
                var sds = new double[windows.Length];
                var combined = new double[2 * maxLag + 1];
                for (int w = 0; w < windows.Length; w++)
                {
                    curves[w] = Curve(prefixes[w], windows[w].Length, winStarts[w], dt, cueStart, cueEnd, scale, maxLag);
                    Stats(curves[w], out means[w], out sds[w]);
                    for (int j = 0; j < combined.Length; j++) combined[j] += (curves[w][j] - means[w]) / sds[w];
                }
                double cm, csd;
                Stats(combined, out cm, out csd);
                int peak = ArgMax(combined, 0, combined.Length - 1);
                double z = (combined[peak] - cm) / csd;
                if (best != null && z <= best.Z) continue;

                var res = new SyncResult();
                res.Scale = scale;
                res.Offset = (peak - maxLag) * dt;
                res.Z = z;
                res.Windows = new WindowResult[windows.Length];
                var xs = new List<double>();
                var ys = new List<double>();
                for (int w = 0; w < windows.Length; w++)
                {
                    int lp = ArgMax(curves[w], Math.Max(0, peak - tolLag), Math.Min(curves[w].Length - 1, peak + tolLag));
                    var wr = new WindowResult();
                    wr.Start = winStarts[w];
                    wr.Length = windows[w].Length * dt;
                    wr.Offset = (lp - maxLag) * dt;
                    wr.Z = (curves[w][lp] - means[w]) / sds[w];
                    wr.Coverage = Coverage(cueStart, cueEnd, scale, res.Offset, wr.Start, wr.Length);
                    wr.Informative = wr.Coverage >= minCoverage;
                    wr.Supports = wr.Informative && wr.Z >= supportZ;
                    if (wr.Informative) res.Informative++;
                    if (wr.Supports)
                    {
                        res.Support++;
                        double mid = wr.Start + wr.Length / 2;
                        xs.Add((mid - wr.Offset) / scale);   // subtitle time
                        ys.Add(mid);                         // audio time
                    }
                    res.Windows[w] = wr;
                }
                // Least squares t_audio = A * t_sub + B over the supporting windows, to take
                // out a small residual drift the candidate scales do not cover exactly.
                if (xs.Count >= 3)
                {
                    double mx = 0, my = 0;
                    for (int i = 0; i < xs.Count; i++) { mx += xs[i]; my += ys[i]; }
                    mx /= xs.Count; my /= xs.Count;
                    double sxx = 0, sxy = 0;
                    for (int i = 0; i < xs.Count; i++) { sxx += (xs[i] - mx) * (xs[i] - mx); sxy += (xs[i] - mx) * (ys[i] - my); }
                    double A = sxx > 0 ? sxy / sxx : scale;
                    if (Math.Abs(A - scale) < 0.002)
                    {
                        res.Scale = A;
                        res.Offset = my - A * mx;
                    }
                    double maxr = 0;
                    for (int i = 0; i < xs.Count; i++)
                    {
                        double r = Math.Abs(ys[i] - (res.Scale * xs[i] + res.Offset));
                        if (r > maxr) maxr = r;
                    }
                    res.MaxResidual = maxr;
                }
                // Whole cues outlast the speech in them, which pulls the answer early. The
                // first HeadSeconds of a cue are almost all speech: re-centre on those.
                if (res.Support > 0)
                {
                    int span = (int)Math.Round(RefineSeconds / dt);
                    var sum = new double[2 * span + 1];
                    for (int w = 0; w < windows.Length; w++)
                    {
                        if (!res.Windows[w].Supports) continue;
                        int centre = (int)Math.Round(res.Offset / dt);
                        var c = CurveRange(prefixes[w], windows[w].Length, winStarts[w], dt, cueStart, cueEnd,
                                           res.Scale, centre - span, centre + span, HeadSeconds);
                        double m, s; Stats(c, out m, out s);
                        for (int j = 0; j < sum.Length; j++) sum[j] += (c[j] - m) / s;
                    }
                    res.Refinement = (ArgMax(sum, 0, sum.Length - 1) - span) * dt;
                    res.Offset += res.Refinement;
                }
                best = res;
            }
            return best;
        }
    }
}
