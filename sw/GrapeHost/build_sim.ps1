$ErrorActionPreference = "Stop"
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $csc)) {
    throw "csc.exe not found at $csc"
}
$src = Join-Path $PSScriptRoot "GrapeSim.cs"
$out = Join-Path $PSScriptRoot "GrapeSim.exe"
& $csc /nologo /optimize+ /platform:x64 /out:$out $src
if ($LASTEXITCODE -ne 0) { throw "Compilation failed." }
Write-Host "Built $out successfully."
