function Protect-Path {
    <#
    .SYNOPSIS
      Restricts a file or folder to this Windows user, administrators and the system.
    #>
    # Only this Windows user, administrators and the system may read it.
    param([Parameter(Mandatory)][string]$Path)
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $rights = if (Test-Path -LiteralPath $Path -PathType Container) { '(OI)(CI)F' } else { 'F' }
    $output = & icacls.exe $Path /inheritance:r /grant:r "*${me}:$rights" "*S-1-5-18:$rights" "*S-1-5-32-544:$rights"
    if ($LASTEXITCODE -ne 0) { throw "Could not restrict access to ${Path}: $output" }
}
