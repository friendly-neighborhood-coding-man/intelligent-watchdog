# Compiles src\TrialCore.cs on its own (no UI, no hotkeys) for the tests. Dot-source this file.
$ErrorActionPreference = 'Stop'
$script:Root = Split-Path $PSScriptRoot -Parent
if (-not ('Watchdog.FileIndex' -as [type])) {
    $refs = 'System.Runtime', 'System.Collections', 'System.Linq', 'System.Text.Json', 'System.Text.RegularExpressions', 'System.Net.Primitives',
            'System.Net.Sockets', 'System.Security.Cryptography', 'System.Threading', 'System.Memory', 'System.IO.FileSystem.Watcher',
            'System.ComponentModel.Primitives', 'System.Diagnostics.Process', 'System.Collections.Concurrent', 'System.Threading.Thread',
            'System.Text.Encoding.Extensions', 'System.Threading.Tasks', 'System.Threading.ThreadPool', 'System.Private.CoreLib', 'netstandard', 'System.Net.Http', 'System.Runtime.InteropServices'
    $refs = $refs | Where-Object { try { [void][Reflection.Assembly]::Load($_); $true } catch { $false } }
    # PowerShell script blocks can't safely run on the bridge's pool threads, so the tests use C# sinks (TestSink.cs).
    Add-Type -Path (@((Join-Path $script:Root 'src\TrialCore.cs'), (Join-Path $script:Root 'src\GoogleDrive.cs'), (Join-Path $script:Root 'src\GoogleWorkspace.cs'), (Join-Path $PSScriptRoot 'TestSink.cs')) + @($ExtraTestSources | Where-Object { $_ })) -ReferencedAssemblies $refs
}

$script:Failures = 0; $script:Passes = 0
function Assert-That([bool]$cond, [string]$name, [string]$detail = '') {
    if ($cond) { $script:Passes++; Write-Host "  PASS  $name" -ForegroundColor Green }
    else { $script:Failures++; Write-Host "  FAIL  $name  $detail" -ForegroundColor Red }
}
function Complete-Tests([string]$suite) {
    Write-Host "$suite : $script:Passes passed, $script:Failures failed"
    if ($script:Failures -gt 0) { exit 1 }
}
function Wait-Until([scriptblock]$cond, [int]$ms = 5000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $ms) { if (& $cond) { return $true }; Start-Sleep -Milliseconds 50 }
    return [bool](& $cond)
}
