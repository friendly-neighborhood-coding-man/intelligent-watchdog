# Compiles exactly what clcx.ps1 compiles (its C# here-string plus src\Trial*.cs) without starting the helper.
# Run: pwsh -NoProfile -File tests\build.tests.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'clcx.ps1'), [ref]$null, [ref]$null)
$assign = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -in '$source', '$refs' }, $true)
$source = ($assign | Where-Object { $_.Left.Extent.Text -eq '$source' } | Select-Object -First 1).Right.Expression.Value
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$refs = 'System.Windows.Forms', 'System.Windows.Forms.Primitives', 'System.Drawing', 'System.Drawing.Common', 'System.Drawing.Primitives',
        'System.ComponentModel.Primitives', 'System.Diagnostics.Process', 'System.Text.RegularExpressions', 'System.Collections',
        'System.Threading', 'System.Threading.Thread', 'System.Runtime.InteropServices', 'System.Private.Windows.Core', 'System.Text.Encoding.Extensions', 'System.Runtime', 'System.Threading.Tasks', 'System.Memory',
        'System.Collections.Concurrent', 'System.Net.Http', 'System.Net.Primitives', 'System.Text.Json', 'System.Private.Windows.GdiPlus', 'System.Linq', 'System.ComponentModel',
        'System.Net.Sockets', 'System.Security.Cryptography', 'System.IO.FileSystem.Watcher', 'System.Threading.ThreadPool'
$refs = $refs | Where-Object { try { [void][System.Reflection.Assembly]::Load($_); $true } catch { $false } }
$work = Join-Path $PSScriptRoot '.work'; New-Item -ItemType Directory -Force $work | Out-Null
$main = Join-Path $work 'ClcxHelper.cs'; Set-Content $main $source -Encoding utf8
$out = Join-Path $work "build-$PID.dll"
Add-Type -ReferencedAssemblies $refs -Path $main, (Join-Path $root 'src\TrialCore.cs'), (Join-Path $root 'src\TrialUi.cs'), (Join-Path $root 'src\GoogleDrive.cs'), (Join-Path $root 'src\GoogleWorkspace.cs') -OutputAssembly $out -OutputType Library
$asm = [Reflection.Assembly]::LoadFile($out)
$names = 'ClcxHelper', 'MeetingAssist', 'MeetingPanel', 'AudioSource', 'Watchdog.TrialPanel', 'Watchdog.FileIndex', 'Watchdog.CompanionBridge'
$missing = $names | Where-Object { -not $asm.GetType($_) }
if ($missing) { Write-Host "build: FAIL, missing types $missing"; exit 1 }
foreach ($m in 'TranscribeChunk', 'TranscribeGroq', 'RunAssist', 'Ask', 'WriteNotes', 'FinishTrial', 'AddSegments') {
    if (-not $asm.GetType('MeetingAssist').GetMethod($m, [Reflection.BindingFlags]'Instance,NonPublic,Public')) { Write-Host "build: FAIL, MeetingAssist.$m missing"; exit 1 }
}
Write-Host 'build: PASS (classic helper + trial classes compile together; classic methods still present)'
