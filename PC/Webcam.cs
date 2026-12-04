using Windows.Devices.Enumeration;
using Windows.Graphics.Imaging;
using Windows.Media.Capture;
using Windows.Media.Capture.Frames;
using Windows.Media.MediaProperties;
using Windows.Storage.Streams;

namespace Proactiview;

internal sealed record CameraDevice(MediaFrameSourceGroup Group, string Name, bool Rear)
{
    public string Id => Group.Id;
    public override string ToString() => Name;
}

internal static class Webcam
{
    public static async Task<CameraDevice[]> FindAsync(CancellationToken cancellation)
    {
        var groups = await MediaFrameSourceGroup.FindAllAsync().AsTask(cancellation);
        return groups.Where(group => group.SourceInfos.Any(source => source.SourceKind == MediaFrameSourceKind.Color))
            .Select(group => new CameraDevice(group, group.DisplayName,
                group.SourceInfos.Any(source => source.DeviceInformation?.EnclosureLocation?.Panel == Panel.Back)))
            .OrderByDescending(device => device.Rear).ToArray();
    }

    public static async Task CaptureAsync(CameraDevice device, Action<byte[]> send, CancellationToken cancellation)
    {
        using var capture = new MediaCapture();
        using var stopped = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        stopped.CancelAfter(TimeSpan.FromSeconds(12));
        void OnFailure(MediaCapture _, MediaCaptureFailedEventArgs __) => stopped.Cancel();
        capture.Failed += OnFailure;
        try
        {
            await capture.InitializeAsync(new MediaCaptureInitializationSettings
            {
                SourceGroup = device.Group,
                StreamingCaptureMode = StreamingCaptureMode.Video,
                SharingMode = MediaCaptureSharingMode.SharedReadOnly,
                MemoryPreference = MediaCaptureMemoryPreference.Cpu
            }).AsTask(stopped.Token);
            var source = capture.FrameSources.Values.Where(value => value.Info.SourceKind == MediaFrameSourceKind.Color)
                .OrderByDescending(value => value.Info.MediaStreamType == MediaStreamType.VideoRecord).First();
            using var reader = await capture.CreateFrameReaderAsync(source, MediaEncodingSubtypes.Bgra8)
                .AsTask(stopped.Token);
            reader.AcquisitionMode = MediaFrameReaderAcquisitionMode.Realtime;
            if (await reader.StartAsync().AsTask(stopped.Token) != MediaFrameReaderStartStatus.Success)
                throw new InvalidOperationException("Camera reader failed to start.");
            try { await Task.Run(() => ForwardFramesAsync(reader, send, stopped), stopped.Token); }
            finally { await reader.StopAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(3)); }
        }
        finally { capture.Failed -= OnFailure; }
    }

    private static async Task ForwardFramesAsync(MediaFrameReader reader, Action<byte[]> send,
        CancellationTokenSource stopped)
    {
        while (true)
        {
            stopped.Token.ThrowIfCancellationRequested();
            var jpeg = await ReadJpegAsync(reader, stopped.Token);
            if (jpeg is not null)
            {
                send(jpeg);
                stopped.CancelAfter(TimeSpan.FromSeconds(12));
            }
            await Task.Delay(jpeg is null ? 120 : 1000, stopped.Token);
        }
    }

    private static async Task<byte[]?> ReadJpegAsync(MediaFrameReader reader, CancellationToken cancellation)
    {
        using var frame = reader.TryAcquireLatestFrame();
        using var bitmap = frame?.VideoMediaFrame?.SoftwareBitmap;
        if (bitmap is null) return null;

        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.JpegEncoderId, stream).AsTask(cancellation);
        encoder.SetSoftwareBitmap(bitmap);
        var scale = Math.Min(1, 640d / Math.Max(bitmap.PixelWidth, bitmap.PixelHeight));
        encoder.BitmapTransform.ScaledWidth = (uint)Math.Max(1, Math.Round(bitmap.PixelWidth * scale));
        encoder.BitmapTransform.ScaledHeight = (uint)Math.Max(1, Math.Round(bitmap.PixelHeight * scale));
        encoder.BitmapTransform.InterpolationMode = BitmapInterpolationMode.Linear;
        await encoder.FlushAsync().AsTask(cancellation);
        var data = new byte[checked((int)stream.Size)];
        using var input = new DataReader(stream.GetInputStreamAt(0));
        if (await input.LoadAsync((uint)data.Length).AsTask(cancellation) != data.Length) return null;
        input.ReadBytes(data);
        return data;
    }
}
