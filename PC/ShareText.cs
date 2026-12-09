using System.Runtime.InteropServices;
using Windows.ApplicationModel.DataTransfer;

namespace Proactiview;

internal sealed class ShareText
{
    [ComImport, Guid("3A3DCD6C-3EAB-43DC-BCDE-45671CE800C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDataTransferManagerInterop
    {
        IntPtr GetForWindow(IntPtr window, in Guid iid);
        void ShowShareUIForWindow(IntPtr window);
    }

    private readonly IDataTransferManagerInterop interop = DataTransferManager.As<IDataTransferManagerInterop>();
    private readonly DataTransferManager manager;
    private readonly IntPtr window;
    private (string Title, string Text)? pending;

    public ShareText(IntPtr window)
    {
        this.window = window;
        var iid = new Guid("A5CAEE9B-8708-49D1-8D36-67D25A8DA00C");
        var pointer = interop.GetForWindow(window, in iid);
        try { manager = WinRT.MarshalInterface<DataTransferManager>.FromAbi(pointer); }
        finally { Marshal.Release(pointer); }
        manager.DataRequested += SupplyText;
    }

    public void Open(string title, string text)
    {
        pending = (title, text);
        try { interop.ShowShareUIForWindow(window); }
        catch
        {
            pending = null;
            throw;
        }
    }

    private void SupplyText(DataTransferManager sender, DataRequestedEventArgs args)
    {
        if (pending is not { } share) return;
        pending = null;
        args.Request.Data.Properties.Title = share.Title;
        args.Request.Data.SetText(share.Text);
    }

    public void Close()
    {
        manager.DataRequested -= SupplyText;
        pending = null;
    }
}
