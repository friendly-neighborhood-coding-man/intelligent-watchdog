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
# UI smoke (no window shown): the privacy panel lists configured vs observed lines; the viewer shows text only.
$ppType = $asm.GetType('Watchdog.PrivacyPanel'); $plType = $asm.GetType('Watchdog.PrivacyLine')
$line = [Activator]::CreateInstance($plType); $line.Item = 'Microphone'; $line.Configured = 'captured during a meeting'; $line.Observed = 'CAPTURING (0:05)'; $line.Active = $true
$listT = [System.Collections.Generic.List`1].MakeGenericType($plType); $lines = [Activator]::CreateInstance($listT); $lines.Add($line)
$funcT = [System.Func`1].MakeGenericType($listT)
$src = [System.Linq.Expressions.Expression]::Lambda($funcT, [System.Linq.Expressions.Expression]::Constant($lines, $listT)).Compile()
$panel = [Activator]::CreateInstance($ppType, @($src, $null, $null, $null))
$lv = $panel.Controls | Where-Object { $_ -is [System.Windows.Forms.ListView] }
if (-not $lv -or $lv.Items.Count -ne 1 -or $lv.Items[0].SubItems[3].Text -ne 'CAPTURING (0:05)' -or $lv.Items[0].SubItems[0].Text -ne '●') { Write-Host 'build: FAIL, privacy panel lines'; exit 1 }
$panel.Dispose()
$wv = [Activator]::CreateInstance($asm.GetType('Watchdog.WorkspaceViewer'), @('Synthetic plan', 'Google Docs (MOCK)', $null))
$wc = [Activator]::CreateInstance($asm.GetType('Watchdog.WorkspaceContent')); $wc.Text = "line one`nline two"; $wc.Truncated = $true
$wv.Show($wc)
$tb = $wv.Controls | Where-Object { $_ -is [System.Windows.Forms.TextBox] } | Select-Object -First 1
if (-not $tb.ReadOnly -or $tb.Text -notmatch 'line two' -or $tb.Text -notmatch 'cut for display') { Write-Host 'build: FAIL, workspace viewer'; exit 1 }
$wv.Dispose()
# Trial popup: the pairing code has its own line with a Copy button, and the synthetic demo's Start Demo button is
# disabled until the on-device model is ready. Every visible button must lie fully inside the window.
$tp = [Activator]::CreateInstance($asm.GetType('Watchdog.TrialPanel'), @('synthetic'))
$tp.Location = [System.Drawing.Point]::new(-3000, -3000); $tp.Show(); [System.Windows.Forms.Application]::DoEvents()
$tp.SetPairCode('123456'); $tp.SetDemo($true, $false); $tp.SetNote('a long status note that used to push the pairing code past the right edge of the window')
$all = @(); $q = [System.Collections.Generic.Queue[object]]::new(); $q.Enqueue($tp)
while ($q.Count) { $c = $q.Dequeue(); foreach ($k in $c.Controls) { $all += $k; $q.Enqueue($k) } }
$code = $all | Where-Object { $_ -is [System.Windows.Forms.Label] -and $_.AccessibleName -match '123456' }
$copy = $all | Where-Object { $_ -is [System.Windows.Forms.Button] -and $_.Text -eq 'Copy code' }
$demo = $all | Where-Object { $_ -is [System.Windows.Forms.Button] -and $_.Text -like 'Start Demo*' }
if (-not $code -or -not $copy -or -not $demo -or $demo.Enabled) { Write-Host 'build: FAIL, trial popup pairing row'; exit 1 }
$tp.SetDemo($true, $true); [System.Windows.Forms.Application]::DoEvents()
if (-not $demo.Enabled -or $demo.Text -ne 'Start Demo') { Write-Host 'build: FAIL, Start Demo not enabled when ready'; exit 1 }
$fT = $asm.GetType('Watchdog.IndexedFile'); $hT = $asm.GetType('Watchdog.FileHit')
$mk = { param($n, $path, $ext, $src) $f = [Activator]::CreateInstance($fT); $f.Name = $n; $f.Path = $path; $f.Ext = $ext; $f.Modified = [datetime]'2026-11-27'; $f.Source = $src; $h = [Activator]::CreateInstance($hT); $h.File = $f; $h.Score = 1; $h }
$lT = [System.Collections.Generic.List`1].MakeGenericType($hT)
$l1 = [Activator]::CreateInstance($lT); $l1.Add((& $mk 'Q3 Budget Report.csv' 'C:\demo\Finance\Q3 Budget Report.csv' '.csv' $null)); $tp.AddFiles('Q3 budget report', $l1, 'on_device')
$l2 = [Activator]::CreateInstance($lT); $l2.Add((& $mk 'Q4 launch plan' 'https://docs.google.com/document/d/x/edit' '.gdoc' 'drive')); $tp.AddFiles('Q4 launch plan', $l2, 'on_device')
$tp.AddWeb('latest IEA electricity forecast', 'Synthetic rendering check only: no cloud call is made by this test.', 'example source', 'https://example.org/', $true, 3)
$tp.SetClassifier('on-device ready'); [System.Windows.Forms.Application]::DoEvents()
$tp.PerformLayout()
$clip = foreach ($b in ($all | Where-Object { ($_ -is [System.Windows.Forms.Button] -or $_ -is [System.Windows.Forms.CheckBox] -or $_ -eq $code) -and $_.Visible })) {
    $r = $tp.RectangleToClient($b.RectangleToScreen($b.ClientRectangle)); if ($r.Right -gt $tp.ClientSize.Width -or $r.Bottom -gt $tp.ClientSize.Height) { $b.Text } }
if ($clip) { Write-Host "build: FAIL, controls clipped: $($clip -join ', ')"; exit 1 }
$bmp = [System.Drawing.Bitmap]::new($tp.Width, $tp.Height); $tp.DrawToBitmap($bmp, [System.Drawing.Rectangle]::new(0, 0, $tp.Width, $tp.Height)); $bmp.Save((Join-Path $work 'trial-popup.png')); $bmp.Dispose()
$tp.SetPairCode(''); $tp.SetDemo($false, $true); $tp.SetNote(''); [System.Windows.Forms.Application]::DoEvents()
$bmp = [System.Drawing.Bitmap]::new($tp.Width, $tp.Height); $tp.DrawToBitmap($bmp, [System.Drawing.Rectangle]::new(0, 0, $tp.Width, $tp.Height)); $bmp.Save((Join-Path $work 'trial-popup-meeting.png')); $bmp.Dispose()
$tp.Close(); $tp.Dispose()
Write-Host 'ui smoke: PASS (privacy panel shows configured vs observed, viewer is read-only, popup pairing row and Start Demo fit)'
Write-Host 'build: PASS (classic helper + trial classes compile together; classic methods still present)'
