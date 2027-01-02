# VisualCompare 1.27 for Far Manager 3

Build ARM64 as described in [README-ARM64.md](README-ARM64.md).
For Intel targets use a Free Pascal 3.3.1 compiler with matching Windows RTL
units and an LLVM-MinGW resource compiler. Run these commands in VisualCompare,
one target at a time because the resource file is shared.

```sh
# x86
OS=win32; RC=i686-w64-mingw32-windres; ARCH=x86
# For x64 use instead:
# OS=win64; RC=x86_64-w64-mingw32-windres; ARCH=x64

# Set FPC to the target compiler and RTL to its Windows RTL unit directory.
mkdir -p "out/$ARCH/units"
"$RC" -D Far3 -D "$ARCH" -i VisCompW.rc -O res -o VisCompW.res
"$FPC" -n -T"$OS" -Sd -Sx -dVCNativeFPC -Fi../MixLib -Fu../FarHints \
  -Fu../FarAPI -Fu../FarLib -Fu../MixLib -Fu../MixLib/Win -Fu../MixLib/FPC \
  -Fu"$RTL" -FU"out/$ARCH/units" -FE"out/$ARCH" VisComp.dpr
```

Install `VisComp.dll`, all three `Doc/*.lng` files and both `Doc/*.hlf` files
together in `Plugins/VisComp`. Choose the package matching the Far executable.
The interface supports English, Polish and Russian. Help is available in
Polish and Russian.

With LuaMacro installed, VisualCompare uses Far's native F5, F6 and F8
commands. No user macro or extra script is needed. Without LuaMacro the
plugin uses its built-in dialogs for each item. Built-in deletion is
permanent and requires confirmation.
