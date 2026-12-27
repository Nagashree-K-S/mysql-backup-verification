<#
.SYNOPSIS
  Downloads a fixed version of MySQL Server and MySQL Shell for the tests, and returns their folders.
  Nothing is installed: delete the folder to remove everything.
.EXAMPLE
  $mysql = .\Install-MySql.ps1 -Version 8.4 -Directory C:\Temp\mysql
  .\Invoke-Tests.ps1 @mysql
#>
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('8.0', '8.4')][string]$Version, [Parameter(Mandatory)][string]$Directory)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # the progress bar makes downloads many times slower in Windows PowerShell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$packages = @{
    '8.0' = @(
        @{ Name = 'mysql-8.0.40-winx64'; Folder = 'mysql-8.0'; Hash = '7c3f1c09ba1b4a82df32a8d889533fceaf2692383e386a04ee708a12de66f129' }
        @{ Name = 'mysql-shell-8.0.40-windows-x86-64bit'; Folder = 'mysql-shell'; Hash = 'c58aeeadac0855ac45baff0063e13ada380293b470e8ac1eac01bc9959a6277d' }
    )
    '8.4' = @(
        @{ Name = 'mysql-8.4.11-winx64'; Folder = 'mysql-8.4'; Hash = 'a492371d687d2bab088b0062581144a0044b8964baefdf4faa579292b423d25c' }
        @{ Name = 'mysql-shell-8.4.10-windows-x86-64bit'; Folder = 'mysql-shell'; Hash = 'f55a077b7332933dbf55ec56a938be3f1c7d24f0db2cc997d5c16aa170996aa6' }
    )
}
$null = New-Item -ItemType Directory -Force -Path $Directory
$root = (Resolve-Path -LiteralPath $Directory).ProviderPath
$bins = foreach ($package in $packages[$Version]) {
    $bin = Join-Path $root "$($package.Name)\bin"
    if (-not (Test-Path -LiteralPath $bin)) {
        $zip = Join-Path $root "$($package.Name).zip"
        if (-not (Test-Path -LiteralPath $zip)) { Invoke-WebRequest -UseBasicParsing -Uri "https://cdn.mysql.com/archives/$($package.Folder)/$($package.Name).zip" -OutFile $zip }
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $package.Hash) { throw "$zip does not have the expected checksum. Delete it and try again." }
        & "$env:SystemRoot\System32\tar.exe" -xf $zip -C $root --exclude '*.pdb' --exclude '*.lib'
        if ($LASTEXITCODE -ne 0) { throw "Could not unpack $zip" }
        Remove-Item -LiteralPath $zip
    }
    $bin
}
return @{ MySqlBin = $bins[0]; ShellBin = $bins[1] }
