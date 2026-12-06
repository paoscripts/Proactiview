The Sonic C sources are from [waywardgeek/sonic](https://github.com/waywardgeek/sonic/tree/b93885dcb70aae50c6f76b0fe4e0868f029a077e), revision `b93885dcb70aae50c6f76b0fe4e0868f029a077e`. Sonic is Copyright 2010–2011 Bill Cox and is distributed under the Apache 2.0 license in `LICENSE`.

The DLLs were built with Zig 0.15.2. Run these commands from this directory to rebuild them.

```powershell
zig cc -target x86_64-windows-gnu -O2 -shared -s sonic.c exports.def -o win-x64/sonic.dll
zig cc -target aarch64-windows-gnu -O2 -shared -s sonic.c exports.def -o win-arm64/sonic.dll
zig cc -target x86-windows-gnu -O2 -shared -s sonic.c exports.def -o win-x86/sonic.dll
```
