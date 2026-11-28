param(
    [string]$Config = "configs\collapse_64k_ultra.ini"
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$cfgPath = Join-Path $root $Config
if (-not (Test-Path $cfgPath)) { throw "Config not found: $cfgPath" }

# Parse output.dir from INI
$outRel = "out\collapse_64k_ultra"
foreach ($line in Get-Content $cfgPath) {
    if ($line -match '^\s*dir\s*=\s*(.+)$') { $outRel = $Matches[1].Trim() }
}
$outDir = Join-Path $root $outRel
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$benchLog = Join-Path $outDir "hw_bench.log"

Write-Host "=== [1/4] Building GrapeSim.exe ==="
& (Join-Path $root "sw\GrapeHost\build_sim.ps1")

$exe = Join-Path $root "sw\GrapeHost\GrapeSim.exe"

Write-Host "`n=== [2/4] On-Silicon Plummer FP64 Verify & Multi-N Speed Benchmarks (16K / 64K / 128K / 256K) ==="
& $exe --verify --benchmark 16384 | Tee-Object -FilePath $benchLog
& $exe --benchmark 65536          | Tee-Object -FilePath $benchLog -Append
& $exe --benchmark 131072         | Tee-Object -FilePath $benchLog -Append
& $exe --benchmark 262144         | Tee-Object -FilePath $benchLog -Append

Write-Host "`n=== [3/4] Running Core-Collapse, Mass Segregation & Negative Heat Capacity ($Config) ==="
& $exe --config $cfgPath

Write-Host "`n=== [4/4] Generating Matplotlib Figures & Pilot-Production Bundle ==="
python (Join-Path $root "scripts\analyze_collapse.py") $outDir

Write-Host "`nALL DONE! Upload $outDir\pilot_production_bundle.zip to generate the formal Pilot-Production Report."
