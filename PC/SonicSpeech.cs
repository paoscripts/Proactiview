using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Proactiview;

internal sealed class SonicSpeech : IDisposable
{
    private const string Library = "sonic.dll";
    private readonly StreamHandle stream;

    public SonicSpeech(int sampleRate, double speed)
    {
        if (!SupportsSpeed(speed)) throw new ArgumentOutOfRangeException(nameof(speed));
        stream = new StreamHandle(sonicCreateStream(sampleRate, 1));
        if (stream.IsInvalid) throw new InvalidOperationException("Sonic could not create an audio stream.");
        sonicSetSpeed(stream, (float)speed);
    }

    public static bool SupportsSpeed(double speed) => speed is >= 1 and <= 4;

    public void Write(byte[] pcm, int bytes)
    {
        if (sonicWriteShortToStream(stream, pcm, bytes / 2) == 0)
            throw new InvalidOperationException("Sonic could not process the PCM audio.");
    }

    public int Read(byte[] pcm) => 2 * sonicReadShortFromStream(stream, pcm, pcm.Length / 2);

    public void Flush()
    {
        if (sonicFlushStream(stream) == 0)
            throw new InvalidOperationException("Sonic could not finish processing the audio.");
    }

    public void Dispose() => stream.Dispose();

    private sealed class StreamHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        public StreamHandle(nint value) : base(ownsHandle: true) => SetHandle(value);

        protected override bool ReleaseHandle()
        {
            sonicDestroyStream(handle);
            return true;
        }
    }

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern nint sonicCreateStream(int sampleRate, int channels);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern void sonicDestroyStream(nint stream);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern void sonicSetSpeed(StreamHandle stream, float speed);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern int sonicWriteShortToStream(StreamHandle stream, [In] byte[] pcm, int samples);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern int sonicReadShortFromStream(StreamHandle stream, [Out] byte[] pcm, int maxSamples);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern int sonicFlushStream(StreamHandle stream);
}
