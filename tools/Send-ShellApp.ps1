#requires -Version 7.7
<#
.SYNOPSIS
Copy a script into a debuggable app's private storage without launching it or changing the profile.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory,Position=0)][string[]] $Path,
    [Parameter(Mandatory)][ValidatePattern('\Adev\.mansfieldplumbing\.pwsh(\.[a-z0-9_]+)?\z')][string] $Package,
    [string] $Adb='adb',
    [string] $Serial,
    [switch] $Replace
)
$ErrorActionPreference='Stop'
$device=if ($Serial) { @('-s',$Serial) }
function Invoke-PrivateCommand([string]$Command) {
    $result=& $Adb @device shell run-as $Package sh -c "'$Command'"
    if ($LASTEXITCODE) { throw "Private app storage unavailable or command refused ($LASTEXITCODE). $result" }
    $result
}
$folder='files/scripts/Apps'
Invoke-PrivateCommand "test ! -L files/scripts && test ! -L $folder && mkdir -p $folder"
foreach ($source in $Path) {
    $file=Get-Item -LiteralPath $source
    if ($file -isnot [IO.FileInfo] -or $file.LinkTarget -or $file.Name -cnotmatch '\A[\p{L}\p{N}_-][\p{L}\p{N}_. -]*\.ps1\z') {
        throw 'Supply a regular .ps1 or .canvas.ps1 file with a simple name.'
    }
    $target=$folder+'/'+$file.Name
    $hash=(Get-FileHash -LiteralPath $file.FullName).Hash
    $temp=$folder+'/.'+[guid]::NewGuid().ToString('N')
    try {
        # Write bytes directly so the PowerShell host cannot transcode the script.
        $start=[Diagnostics.ProcessStartInfo]::new((Get-Command $Adb -CommandType Application).Source)
        $start.UseShellExecute=$false
        $start.CreateNoWindow=$true
        $start.RedirectStandardInput=$true
        foreach ($value in @($device)+@('exec-in','run-as',$Package,'sh','-c',"cat > $temp")) {
            if ($value) { $start.ArgumentList.Add($value) }
        }
        $proc=[Diagnostics.Process]::Start($start)
        try {
            $stream=$file.OpenRead()
            try { $stream.CopyTo($proc.StandardInput.BaseStream) }
            finally { $stream.Dispose(); $proc.StandardInput.Close() }
            if (!$proc.WaitForExit(30000) -or $proc.ExitCode) { throw 'Transfer failed' }
        } finally { $proc.Dispose() }
        $actual=Invoke-PrivateCommand "sha256sum $temp"
        if (($actual -split '\s+')[0] -ne $hash) { throw 'Transfer digest mismatch' }
        # Toybox mv -n leaves the source in place on a name collision.
        $flag=if ($Replace) { '-f' } else { '-n' }
        Invoke-PrivateCommand "test ! -d `"$target`" && mv $flag $temp `"$target`" && test ! -e $temp"
        [pscustomobject]@{Package=$Package;Path=$target;Sha256=$hash}
    } finally { Invoke-PrivateCommand "rm -f $temp" }
}
