# Answers one line of JSON for each line read: "<process id>|<png or nothing>|<x,y;x,y...>".
# windows: the process's visible top-level windows and all their children, with class and place, in pixels from the
# top left of the window's content. pixels: the colours at the points asked for, as Windows shows the window, native
# views included: PrintWindow draws it wherever it is, off-screen too.
$ErrorActionPreference = "Stop"
Add-Type -ReferencedAssemblies System.Runtime.InteropServices, System.Collections, System.Drawing.Common, System.Drawing.Primitives, System.Private.Windows.GdiPlus, System.Private.Windows.Core -TypeDefinition @'
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Drawing;
public static class Look {
    delegate bool Each(IntPtr h, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int l, t, r, b; }
    [StructLayout(LayoutKind.Sequential)] struct Pt { public int x, y; }
    [DllImport("user32")] static extern bool EnumWindows(Each p, IntPtr l);
    [DllImport("user32")] static extern bool EnumChildWindows(IntPtr h, Each p, IntPtr l);
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
    [DllImport("user32")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32")] static extern bool PrintWindow(IntPtr h, IntPtr dc, uint f);
    [DllImport("user32")] static extern bool GetWindowRect(IntPtr h, out Rect r);
    [DllImport("user32")] static extern bool ClientToScreen(IntPtr h, ref Pt p);
    [DllImport("user32")] static extern bool SetProcessDpiAwarenessContext(IntPtr c);
    static Look() { SetProcessDpiAwarenessContext((IntPtr)(-4)); }

    static string One(IntPtr h, Pt o, bool child) {
        var s = new StringBuilder(256); GetClassName(h, s, 256); Rect r; GetWindowRect(h, out r);
        return "{\"class\":\"" + s.ToString().Replace("\\", "\\\\").Replace("\"", "") + "\",\"child\":" + (child ? "true" : "false") + ",\"visible\":" + (IsWindowVisible(h) ? "true" : "false")
            + ",\"x\":" + (r.l - o.x) + ",\"y\":" + (r.t - o.y) + ",\"w\":" + (r.r - r.l) + ",\"h\":" + (r.b - r.t) + "}";
    }
    public static string At(uint pid, string file, string points) {
        var windows = new List<string>(); var pixels = new List<string>(); bool first = true;
        EnumWindows((h, l) => {
            uint p; GetWindowThreadProcessId(h, out p);
            if (p != pid || !IsWindowVisible(h)) return true;
            Rect r; GetWindowRect(h, out r); var o = new Pt(); ClientToScreen(h, ref o);
            windows.Add(One(h, o, false));
            EnumChildWindows(h, (c, x) => { windows.Add(One(c, o, true)); return true; }, IntPtr.Zero);
            if (first && (file != "" || points != "") && r.r > r.l && r.b > r.t) {
                first = false;
                using (var b = new Bitmap(r.r - r.l, r.b - r.t)) {
                    using (var g = Graphics.FromImage(b)) { var dc = g.GetHdc(); PrintWindow(h, dc, 2); g.ReleaseHdc(dc); }
                    foreach (var q in points.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries)) {
                        var at = q.Split(','); int px = int.Parse(at[0]) + o.x - r.l, py = int.Parse(at[1]) + o.y - r.t;
                        if (px < 0 || py < 0 || px >= b.Width || py >= b.Height) { pixels.Add("\"outside\""); continue; }
                        var c = b.GetPixel(px, py); pixels.Add("\"#" + c.R.ToString("x2") + c.G.ToString("x2") + c.B.ToString("x2") + "\"");
                    }
                    if (file != "") b.Save(file);
                }
            }
            return true;
        }, IntPtr.Zero);
        return "{\"windows\":[" + string.Join(",", windows) + "],\"pixels\":[" + string.Join(",", pixels) + "]}";
    }
}
'@
while ($null -ne ($line = [Console]::In.ReadLine())) {
    $part = $line.Split('|')
    try { $answer = [Look]::At([uint32]$part[0], $part[1], $part[2]) } catch { $answer = '{"error":' + (ConvertTo-Json "$_") + '}' }
    [Console]::Out.WriteLine($answer)
}
