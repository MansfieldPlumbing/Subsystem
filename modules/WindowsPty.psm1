#requires -Version 7.7
# Windows 64-bit counterpart of the ConsoleNative PTY operations.
if (!$IsWindows -or [IntPtr]::Size -ne 8) { throw 'ConPTY requires 64-bit Windows for this binding.' }
Import-Module (Join-Path $PSScriptRoot AndroidCanvas.psm1) -Scope Local
$ErrorActionPreference='Stop'
$ptr=[IntPtr]
$m=[Runtime.InteropServices.Marshal]
$api=@{
    Create=Get-NativeExport kernel32.dll CreatePseudoConsole ([int]) @([int],$ptr,$ptr,[uint32],$ptr)
    Resize=Get-NativeExport kernel32.dll ResizePseudoConsole ([int]) @($ptr,[int])
    Release=Get-NativeExport kernel32.dll ClosePseudoConsole ([void]) @($ptr)
    Init=Get-NativeExport kernel32.dll InitializeProcThreadAttributeList ([int]) @($ptr,[int],[int],$ptr) -CaptureError
    Update=Get-NativeExport kernel32.dll UpdateProcThreadAttribute ([int]) @($ptr,[int],$ptr,$ptr,$ptr,$ptr,$ptr) -CaptureError
    Delete=Get-NativeExport kernel32.dll DeleteProcThreadAttributeList ([void]) @($ptr)
    Launch=Get-NativeExport kernel32.dll CreateProcessW ([int]) @($ptr,$ptr,$ptr,$ptr,[int],[int],$ptr,$ptr,$ptr,$ptr) -CaptureError
    Close=Get-NativeExport kernel32.dll CloseHandle ([int]) @($ptr)
}

function Start-PwshPty {
    param([Parameter(Mandatory)][string]$Name,[string[]]$ArgumentList=@(),
        [ValidateRange(1,32767)][int]$Columns=80,[ValidateRange(1,32767)][int]$Rows=24)
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected -or [Console]::IsErrorRedirected) {
        throw 'Launch the Windows PTY from an attached console with no redirected standard streams.'
    }
    $path=(Get-Command -Name $Name -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    if (!$path -or [IO.Path]::GetExtension($path) -ine '.exe') { throw 'Select a Windows executable.' }
    # Quote argv for the Windows CRT, including embedded quotes and final slashes.
    $quoted=foreach ($value in @($path)+$ArgumentList) {
        if ($value.Contains([char]0)) { throw 'NUL in argument' }
        '"'+($value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$','$1$1')+'"'
    }
    $pty=@{Columns=$Columns;Rows=$Rows;Exited=$false;ExitCode=$null;Console=[IntPtr]::Zero
        Decoder=[Text.Encoding]::UTF8.GetDecoder();Bytes=[byte[]]::new(16384);Chars=[char[]]::new(16385)
        Pending=[IO.MemoryStream]::new()}
    $zero=[IntPtr]::Zero
    $attributes=$line=$exe=$block=$zero
    $ready=$false
    try {
        $pty.Input=[IO.Pipes.AnonymousPipeServerStream]::new([IO.Pipes.PipeDirection]::Out)
        $pty.Output=[IO.Pipes.AnonymousPipeServerStream]::new([IO.Pipes.PipeDirection]::In)
        # STARTUPINFOEXW (112), PROCESS_INFORMATION (24), HPCON and SIZE_T.
        $block=$m::AllocHGlobal(152)
        $m::Copy([byte[]]::new(152),0,$block,152)
        $info=[IntPtr]::Add($block,112)
        $slot=[IntPtr]::Add($block,136)
        $size=[IntPtr]::Add($block,144)
        $hr=$api.Create.Invoke(($Columns -bor ($Rows -shl 16)),$pty.Input.ClientSafePipeHandle.DangerousGetHandle(),$pty.Output.ClientSafePipeHandle.DangerousGetHandle(),0,$slot)
        $m::ThrowExceptionForHR($hr)
        $pty.Console=$m::ReadIntPtr($slot)
        [void]$api.Init.Invoke($zero,1,0,$size)
        $length=$m::ReadIntPtr($size)
        if ($length -eq $zero) { throw 'Unable to measure process attribute list' }
        $attributes=$m::AllocHGlobal($length)
        if (!$api.Init.Invoke($attributes,1,0,$size)) { throw [ComponentModel.Win32Exception]::new($m::GetLastPInvokeError()) }
        $ready=$true
        if (!$api.Update.Invoke($attributes,0,[IntPtr]0x20016,$pty.Console,[IntPtr]8,$zero,$zero)) { throw [ComponentModel.Win32Exception]::new($m::GetLastPInvokeError()) }
        $m::WriteInt32($block,112)
        $m::WriteIntPtr($block,104,$attributes)
        $exe=$m::StringToHGlobalUni($path)
        $line=$m::StringToHGlobalUni(($quoted -join ' '))
        if (!$api.Launch.Invoke($exe,$line,$zero,$zero,0,0x80000,$zero,$zero,$block,$info)) { throw [ComponentModel.Win32Exception]::new($m::GetLastPInvokeError()) }
        try {
            $pty.Id=$m::ReadInt32($info,16)
            $pty.Process=[Diagnostics.Process]::GetProcessById($pty.Id)
            $null=$pty.Process.Handle
        } finally {
            [void]$api.Close.Invoke($m::ReadIntPtr($info,8))
            [void]$api.Close.Invoke($m::ReadIntPtr($info))
        }
        $pty.Input.DisposeLocalCopyOfClientHandle()
        $pty.Output.DisposeLocalCopyOfClientHandle()
        $pty.Read=$pty.Output.ReadAsync($pty.Bytes,0,$pty.Bytes.Length)
        return $pty
    } catch { Stop-PwshPty $pty; throw }
    finally {
        if ($ready) { $api.Delete.Invoke($attributes) }
        foreach ($address in $block,$attributes,$line,$exe) { if ($address -ne $zero) { $m::FreeHGlobal($address) } }
    }
}

function Resize-PwshPty($Pty,[ValidateRange(1,32767)][int]$Columns,[ValidateRange(1,32767)][int]$Rows) {
    if ($Pty.Exited -or $Pty.Console -eq [IntPtr]::Zero) { return }
    $m::ThrowExceptionForHR($api.Resize.Invoke($Pty.Console,($Columns -bor ($Rows -shl 16))))
    $Pty.Columns=$Columns
    $Pty.Rows=$Rows
}

function Send-PwshPty($Pty,[string]$Text) {
    if ($Pty.Exited -or !$Text) { return }
    $bytes=[Text.Encoding]::UTF8.GetBytes($Text)
    if ($Pty.Pending.Length+$bytes.Length -gt 1MB) { throw 'Terminal input queue full' }
    $Pty.Pending.Write($bytes,0,$bytes.Length)
}

function Receive-PwshPty($Pty) {
    if ($Pty.Exited) { return '' }
    if ($Pty.Write -and $Pty.Write.IsCompleted) {
        $Pty.Write.GetAwaiter().GetResult()
        $Pty.Write=$null
    }
    if (!$Pty.Write -and $Pty.Pending.Length -and !$Pty.Process.HasExited) {
        $buffer=$Pty.Pending.ToArray()
        $Pty.Pending.SetLength(0)
        $Pty.Write=$Pty.Input.WriteAsync($buffer,0,$buffer.Length)
    }
    # The pseudoconsole holds the write end open even after the child exits.
    # Keep the pending asynchronous read alive to drain the final VT frame.
    if ($Pty.Process.HasExited -and $Pty.Console -ne [IntPtr]::Zero -and !$Pty.Read.IsCompleted) {
        $api.Release.Invoke($Pty.Console)
        $Pty.Console=[IntPtr]::Zero
    }
    if (!$Pty.Read.IsCompleted) { return '' }
    $count=$Pty.Read.GetAwaiter().GetResult()
    $n=$Pty.Decoder.GetChars($Pty.Bytes,0,$count,$Pty.Chars,0,(!$count))
    $text=[string]::new($Pty.Chars,0,$n)
    if ($count) { $Pty.Read=$Pty.Output.ReadAsync($Pty.Bytes,0,$Pty.Bytes.Length) }
    elseif ($Pty.Process.HasExited) { $Pty.ExitCode=$Pty.Process.ExitCode; Stop-PwshPty $Pty }
    return $text
}

function Stop-PwshPty($Pty) {
    if ($Pty.Exited) { return }
    $Pty.Exited=$true
    try {
        if ($Pty.Process -and !$Pty.Process.HasExited) { $Pty.Process.Kill(); $Pty.ExitCode=137 }
    } finally {
        if ($Pty.Output) { $Pty.Output.Dispose() }
        if ($Pty.Console -ne [IntPtr]::Zero) { $api.Release.Invoke($Pty.Console); $Pty.Console=[IntPtr]::Zero }
        if ($Pty.Input) { $Pty.Input.Dispose() }
        if ($Pty.Process) { $Pty.Process.Dispose() }
        $Pty.Pending.Dispose()
    }
}
Export-ModuleMember -Function Start-PwshPty,Send-PwshPty,Receive-PwshPty,Resize-PwshPty,Stop-PwshPty
