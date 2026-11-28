# Compile GrapeHost.exe using stock Windows .NET Framework csc (no VS/SDK required)
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
& $csc /nologo /optimize+ /platform:x64 /out:sw\GrapeHost\GrapeHost.exe sw\GrapeHost\GrapeHost.cs
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Write-Host "Built sw\GrapeHost\GrapeHost.exe successfully."
