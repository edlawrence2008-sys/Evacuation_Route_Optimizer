# Runs the maintained headless harnesses and fails on the first non-zero exit.
# Usage: pwsh -File tools/run_tests.ps1
#        powershell -ExecutionPolicy Bypass -File tools/run_tests.ps1

$ErrorActionPreference = "Stop"
$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Godot = $env:GODOT
if (-not $Godot) {
    $Godot = "C:\Program Files (x86)\Steam\steamapps\common\Godot Engine\godot.windows.opt.tools.64.exe"
}
if (-not (Test-Path -LiteralPath $Godot)) {
    $cmd = Get-Command godot -ErrorAction SilentlyContinue
    if ($cmd) { $Godot = $cmd.Source }
}
if (-not (Test-Path -LiteralPath $Godot)) {
    Write-Error "Godot executable not found. Set `$env:GODOT to the Godot 4.7.2 binary."
}

$tests = @(
    @{ Name = "optimizer_phase1";     Mode = "script"; Path = "res://tests/optimizer_phase1_test.gd" },
    @{ Name = "optimizer_nav_api";    Mode = "script"; Path = "res://tests/optimizer_nav_api_test.gd" },
    @{ Name = "optimizer_phase3";     Mode = "script"; Path = "res://tests/optimizer_phase3_test.gd" },
    @{ Name = "optimizer_phase4";     Mode = "script"; Path = "res://tests/optimizer_phase4_test.gd" },
    @{ Name = "optimizer_phase2";     Mode = "scene";  Path = "res://tests/optimizer_phase2_test.tscn" },
    @{ Name = "optimizer_scale";      Mode = "scene";  Path = "res://tests/optimizer_scale_test.tscn" },
    @{ Name = "demo_ui";              Mode = "script"; Path = "res://tests/demo_ui_test.gd" },
    @{ Name = "demo_restore";         Mode = "scene";  Path = "res://tests/demo_restore_test.tscn" },
    @{ Name = "recording_control";    Mode = "scene";  Path = "res://tests/recording_control_test.tscn" },
    @{ Name = "procgen";              Mode = "script"; Path = "res://tests/procgen_test.gd" },
    @{ Name = "chunk_store";          Mode = "script"; Path = "res://tests/chunk_store_test.gd" },
    @{ Name = "voxel_lod";            Mode = "script"; Path = "res://tests/voxel_lod_test.gd" },
    @{ Name = "voxel_color";          Mode = "script"; Path = "res://tests/voxel_color_test.gd" },
    @{ Name = "heightmap_generator";  Mode = "script"; Path = "res://tests/heightmap_generator_test.gd" },
    @{ Name = "tectonic_worldgen";    Mode = "script"; Path = "res://tests/tectonic_worldgen_test.gd" },
    @{ Name = "png_map_generator";    Mode = "script"; Path = "res://tests/png_map_generator_test.gd" },
    @{ Name = "hazard";               Mode = "script"; Path = "res://tests/hazard_test.gd" },
    @{ Name = "optimizer_feedback";   Mode = "scene";  Path = "res://tests/optimizer_feedback_test.tscn" },
    @{ Name = "experiment_tools";     Mode = "scene";  Path = "res://tests/experiment_tools_test.tscn" },
    @{ Name = "player_movement";      Mode = "script"; Path = "res://tests/player_movement_test.gd" },
    @{ Name = "settings_ui";          Mode = "script"; Path = "res://tests/settings_ui_test.gd" },
    @{ Name = "foliage_batcher";      Mode = "script"; Path = "res://tests/foliage_batcher_test.gd" },
    @{ Name = "stability";            Mode = "script"; Path = "res://tests/stability_test.gd" },
    @{ Name = "sublevel";             Mode = "script"; Path = "res://tests/sublevel_test.gd" },
    @{ Name = "sublevel_parity";      Mode = "script"; Path = "res://tests/sublevel_parity_test.gd" },
    @{ Name = "sublevel_perf";        Mode = "script"; Path = "res://tests/sublevel_perf_test.gd" },
    @{ Name = "render_order_audit";   Mode = "script"; Path = "res://tests/render_order_audit_test.gd" },
    @{ Name = "useables";             Mode = "script"; Path = "res://tests/useables_test.gd" },
    @{ Name = "optimizer_benchmark";  Mode = "script"; Path = "res://tests/optimizer_benchmark.gd" },
    @{ Name = "water_pipe_benchmark"; Mode = "script"; Path = "res://tests/water_pipe_benchmark.gd" },
    @{ Name = "large_world_perf";     Mode = "script"; Path = "res://tests/large_world_perf_test.gd" },
    @{ Name = "cubic_world";          Mode = "script"; Path = "res://tests/cubic_world_test.gd" },
    @{ Name = "custom_blocks";        Mode = "script"; Path = "res://tests/custom_blocks_test.gd" },
    @{ Name = "chunk_rendering_opt";  Mode = "script"; Path = "res://tests/chunk_rendering_opt_test.gd" },
    @{ Name = "phase4_5_gpu";         Mode = "script"; Path = "res://tests/phase4_5_gpu_test.gd" },
    @{ Name = "acoustic_material";    Mode = "script"; Path = "res://tests/acoustic_material_test.gd" }
)

$results = @()
$failed = 0
foreach ($test in $tests) {
    Write-Host ""
    Write-Host "=== $($test.Name) ==="
    $outFile = [System.IO.Path]::GetTempFileName()
    $errFile = [System.IO.Path]::GetTempFileName()
    if ($test.Mode -eq "script") {
        $args = "--headless --path `"$Root`" --script $($test.Path)"
    } else {
        $args = "--headless --path `"$Root`" $($test.Path)"
    }
    $proc = Start-Process -FilePath $Godot -ArgumentList $args -Wait -PassThru -NoNewWindow `
        -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    $text = (Get-Content $outFile -Raw -ErrorAction SilentlyContinue) + "`n" +
            (Get-Content $errFile -Raw -ErrorAction SilentlyContinue)
    Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    $code = $proc.ExitCode
    $m = [regex]::Match($text, "checks=(\d+) failures=(\d+)")
    $checks = if ($m.Success) { [int]$m.Groups[1].Value } else { 0 }
    $fails = if ($m.Success) { [int]$m.Groups[2].Value } else { 0 }
    $ok = ($code -eq 0) -and ($fails -eq 0)
    if (-not $ok) { $failed++ }
    $results += [pscustomobject]@{
        Test = $test.Name
        Checks = $checks
        Failures = $fails
        Exit = $code
        Result = if ($ok) { "PASS" } else { "FAIL" }
    }
    if (-not $ok) {
        Write-Host $text
    } else {
        Write-Host ("PASS  checks={0} failures={1}" -f $checks, $fails)
    }
}

Write-Host ""
Write-Host "=== summary ==="
$results | Format-Table -AutoSize
$totalChecks = ($results | Measure-Object Checks -Sum).Sum
$totalFails = ($results | Measure-Object Failures -Sum).Sum
Write-Host ("total checks={0} failures={1} harnesses={2}" -f $totalChecks, $totalFails, $results.Count)
if ($failed -gt 0) {
    Write-Host ("{0} harness(es) failed" -f $failed)
    exit 1
}
Write-Host "ALL PASS"
exit 0
