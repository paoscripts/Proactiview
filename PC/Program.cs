using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Windows;

namespace Proactiview;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        var call = Array.Exists(args, argument => argument.Equals("--call", StringComparison.OrdinalIgnoreCase));
        using var identity = WindowsIdentity.GetCurrent();
        var name = $"Proactiview.{identity.User!.Value}";
        using var instance = new Mutex(true, name, out var first);
        if (!first)
        {
            try
            {
                using var client = new NamedPipeClientStream(".", name, PipeDirection.Out, PipeOptions.CurrentUserOnly);
                client.Connect(2500);
                client.WriteByte(call ? (byte)1 : (byte)0);
            }
            catch (Exception ex) when (ex is IOException or TimeoutException or UnauthorizedAccessException) { }
            return;
        }

        using var shutdown = new CancellationTokenSource();
        var app = new Application();
        var window = new MainWindow(call);
        var listener = ListenAsync(name, window, shutdown.Token);
        try { app.Run(window); }
        finally
        {
            shutdown.Cancel();
            listener.GetAwaiter().GetResult();
            instance.ReleaseMutex();
        }
    }

    private static async Task ListenAsync(string name, MainWindow window, CancellationToken cancellation)
    {
        try
        {
            while (!cancellation.IsCancellationRequested)
            {
                await using var server = new NamedPipeServerStream(name, PipeDirection.In, 1,
                    PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                await server.WaitForConnectionAsync(cancellation).ConfigureAwait(false);
                var command = new byte[1];
                if (await server.ReadAsync(command, cancellation).ConfigureAwait(false) == 1)
                    _ = window.Dispatcher.BeginInvoke(() => window.ActivateWindow(command[0] == 1));
            }
        }
        catch (Exception ex) when (ex is IOException or OperationCanceledException or UnauthorizedAccessException) { }
    }
}
