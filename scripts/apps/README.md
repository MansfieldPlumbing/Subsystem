# Workspace apps

The PSC ConsoleHost build includes Notepad and Cube in the new-tab dropdown.
The builder compiles the admitted PowerPad document, caption and lexical declarations
and the Cube Surface into CoreLib-only assemblies, and packages `Notepad.ps1`
and `Cube.ps1` as their application entry scripts. The source for the generated
Notepad script is `scripts/probes/graphics/Notepad.template.ps1`.

Build the three apps in a fresh directory with PowerShell 7.7 from the repository root.

```powershell
./tools/New-WorkspaceApps.ps1 -PscPath ../psc/PSC.ps1 -PowerPadPath ../PowerPad/PowerPad.ps1 -OutputDirectory ./build/Apps
```

Copy each generated script into the test app's `$env:PWSH_USER_SCRIPTS/Apps` directory to exercise an independent copy. The built-in Notepad and Cube are already available in a PSC ConsoleHost build. Other samples can be opened from the dropdown in the tab strip.

- The generated Notepad.canvas.ps1 includes the PSC-compiled PowerPad document and lexer assembly. See tools/New-NotepadApp.ps1 for the source inputs and tools/Test-NotepadApp.ps1 for checks.
- CanvasDemo.canvas.ps1 comes from scripts/CellCanvas.ps1 and scripts/probes/graphics/CanvasDemo.template.ps1 via tools/Test-GraphicsCanvas.ps1 -OutputPath. Choose a new output file.
- [Clipping](../probes/graphics/Clipping.canvas.ps1) is already standalone.
- [Cube](../graphics/Cube.ps1) is the compiled stock Surface. `-SurfacePath` continues to admit a separate diagnostic Surface.

Edit the templates and regenerate the scripts when changing an adapter. Only open scripts you trust. They run in the host process.

## Use the phone

Open the tab dropdown. **Save clipboard as script** creates a new UTF-8 file in
`$env:PWSH_USER_SCRIPTS/Apps`. Choose the script separately to run it in
its own tab. **Workspace** opens a PowerShell tab with the folder in `$Apps`.

In Notepad use **File → Save as script…** to give a script a name and add it
to the tab menu. **Open script…** reads a regular script without executing it.
**Save** updates that document. Ordinary **Save as…** targets Notes. Canvas
apps and drafts stay out of the script chooser.

## Transfer from a computer

For a debuggable build, specify the installed application ID. Each package
has separate private storage. The sender checks SHA-256 before publishing,
leaves existing files alone unless given `-Replace`, and never launches code.
Reopen the tab menu to refresh. Close and reopen a previously loaded app to
use an updated version.

```powershell
./tools/Send-WorkspaceApp.ps1 -Package dev.mansfieldplumbing.pwsh.fileslab -Path ./build/Apps/Notepad.canvas.ps1
```

## Bundle a terminal program

Acquire the pinned Yazi archive and pass the resulting path and digest
directly to the ARM64 builder, along with your usual signing and output options.

```powershell
$tool = ./tools/Get-MuslTool.ps1 -Yazi -Directory (Join-Path $env:TEMP pwsh-tools)
./setup.ps1 -Console -Step 9 -Architecture arm64 -Startup ConsoleHost -PscPath ../PSC/PSC.ps1 @tool
```

For another tool, replace `-Yazi` with `-Name`, `-Uri`, `-Sha256` (download
digest) and optionally `-Entry` (exact ZIP member). Check redistribution
terms before sharing. The builder checks the executable. A static ARM64
ELF may still require unavailable Linux services, commands or fonts.

**Files · yazi** starts in the private scripts folder. Use ↑ and ↓ to
select, → to enter a directory, ← to go up and **ABC** to type.
**Hide** returns the keyboard space to the terminal. **^C** sends the
interrupt character. Android Back exits Settings. The Android process
uses a Unix PTY. The local Windows pipe test in `tools/Test-LocalPSRP.ps1`
checks remoting independently of the terminal and starts no network listener.

## Windows terminal qualification

Run `./tools/Test-WindowsPty.ps1` in an attached 64-bit Windows PowerShell
7.7 console with no redirected streams. Import `modules/WindowsPty.psm1`
for Windows and use `modules/ConsoleNative.psm1` with the Android host's
process bindings on Android. Both expose Start, Resize, Send, Receive and
Stop operations for PwshPty. The Windows name resolves an executable.
Android resolves an installer-packaged tool. The Windows test drives a real
pwsh child through ConPTY. It does not qualify a desktop UI or an SMA PSHost.
