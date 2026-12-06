using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media.Imaging;

namespace Proactiview;

internal static class DesktopVideo
{
    private const int PrimaryWidth = 0;
    private const int PrimaryHeight = 1;
    private const int Halftone = 4;
    private const uint SourceCopy = 0x00CC0020;
    private const uint CaptureLayeredWindows = 0x40000000;

    public static Task CaptureAsync(Action<byte[]> send, CancellationToken cancellation) => Task.Run(async () =>
    {
        while (true)
        {
            cancellation.ThrowIfCancellationRequested();
            var jpeg = CapturePrimaryDisplay();
            cancellation.ThrowIfCancellationRequested();
            send(jpeg);
            await Task.Delay(TimeSpan.FromSeconds(1), cancellation);
        }
    }, cancellation);

    private static byte[] CapturePrimaryDisplay()
    {
        var width = GetSystemMetrics(PrimaryWidth);
        var height = GetSystemMetrics(PrimaryHeight);
        if (width <= 0 || height <= 0) throw new InvalidOperationException("Primary display is unavailable.");
        var scale = Math.Min(1, 1280d / Math.Max(width, height));
        var outputWidth = Math.Max(1, (int)Math.Round(width * scale));
        var outputHeight = Math.Max(1, (int)Math.Round(height * scale));

        var desktop = GetDC(0);
        if (desktop == 0) throw new Win32Exception();
        nint memory = 0, bitmap = 0, previous = 0;
        try
        {
            memory = CreateCompatibleDC(desktop);
            bitmap = CreateCompatibleBitmap(desktop, outputWidth, outputHeight);
            if (memory == 0 || bitmap == 0) throw new Win32Exception();
            previous = SelectObject(memory, bitmap);
            if (previous == 0 || previous == -1) throw new Win32Exception();
            SetStretchBltMode(memory, Halftone);
            if (!StretchBlt(memory, 0, 0, outputWidth, outputHeight, desktop, 0, 0, width, height,
                    SourceCopy | CaptureLayeredWindows)
                && !StretchBlt(memory, 0, 0, outputWidth, outputHeight, desktop, 0, 0, width, height, SourceCopy))
                throw new Win32Exception();

            SelectObject(memory, previous);
            previous = 0;
            var image = Imaging.CreateBitmapSourceFromHBitmap(bitmap, 0, Int32Rect.Empty,
                BitmapSizeOptions.FromEmptyOptions());
            var encoder = new JpegBitmapEncoder { QualityLevel = 85 };
            encoder.Frames.Add(BitmapFrame.Create(image));
            using var stream = new MemoryStream();
            encoder.Save(stream);
            return stream.ToArray();
        }
        finally
        {
            if (previous != 0 && previous != -1) SelectObject(memory, previous);
            if (bitmap != 0) DeleteObject(bitmap);
            if (memory != 0) DeleteDC(memory);
            ReleaseDC(0, desktop);
        }
    }

    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll", SetLastError = true)] private static extern nint GetDC(nint window);
    [DllImport("user32.dll")] private static extern int ReleaseDC(nint window, nint context);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern nint CreateCompatibleDC(nint context);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern nint CreateCompatibleBitmap(nint context, int width, int height);
    [DllImport("gdi32.dll")] private static extern nint SelectObject(nint context, nint value);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(nint value);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(nint context);
    [DllImport("gdi32.dll")] private static extern int SetStretchBltMode(nint context, int mode);
    [DllImport("gdi32.dll", SetLastError = true)]
    private static extern bool StretchBlt(nint destination, int x, int y, int width, int height,
        nint source, int sourceX, int sourceY, int sourceWidth, int sourceHeight, uint operation);
}
