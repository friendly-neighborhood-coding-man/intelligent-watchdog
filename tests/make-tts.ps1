# Makes a synthetic-speech WAV plus exact timings with Windows TTS (System.Speech, Windows PowerShell 5.1).
# Input: a text file, one utterance per line; a line "[pause N]" inserts N seconds of silence.
# Output: <out>.wav and <out>.json = [{ line, text, startMs, endMs, words: [{ w, startMs, endMs }] }]
# Run: powershell.exe -NoProfile -File tests\make-tts.ps1 -In lines.txt -Out D:\...\name   (no extension)
param([Parameter(Mandatory)] [string]$In, [Parameter(Mandatory)] [string]$Out, [int]$GapMs = 900, [int]$Rate = 0)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Speech
$src = @'
using System; using System.Collections.Generic; using System.Speech.Synthesis;
public class TtsTimer {
    public List<string> Log = new List<string>();
    public void Hook(SpeechSynthesizer s) {
        s.SpeakProgress += (o, e) => Log.Add("W\t" + (long)e.AudioPosition.TotalMilliseconds + "\t" + e.CharacterPosition + "\t" + e.CharacterCount + "\t" + e.Text);
        s.BookmarkReached += (o, e) => Log.Add("B\t" + (long)e.AudioPosition.TotalMilliseconds + "\t" + e.Bookmark);
    }
}
'@
Add-Type -TypeDefinition $src -ReferencedAssemblies System.Speech
$lines = Get-Content $In | Where-Object { $_.Trim() }
$s = New-Object System.Speech.Synthesis.SpeechSynthesizer
$v = $s.GetInstalledVoices() | Where-Object { $_.VoiceInfo.Culture.Name -like 'en-*' } | Select-Object -First 1
if ($v) { $s.SelectVoice($v.VoiceInfo.Name) }
$s.Rate = $Rate
$t = New-Object TtsTimer; $t.Hook($s)
$pb = New-Object System.Speech.Synthesis.PromptBuilder
$i = 0
foreach ($l in $lines) {
    if ($l -match '^\[pause (\d+)\]$') { $pb.AppendBreak([TimeSpan]::FromSeconds([int]$Matches[1])); continue }
    # Inline "{pause NNN}" inserts NNN ms of silence inside an utterance (pauses within a sentence).
    $pb.AppendBookmark("start:$i")
    foreach ($part in [regex]::Split($l, '(\{pause \d+\})')) {
        if ($part -match '^\{pause (\d+)\}$') { $pb.AppendBreak([TimeSpan]::FromMilliseconds([int]$Matches[1])) }
        elseif ($part.Trim()) { $pb.AppendText($part) }
    }
    $pb.AppendBookmark("end:$i"); $pb.AppendBreak([TimeSpan]::FromMilliseconds($GapMs)); $i++
}
$s.SetOutputToWaveFile("$Out.wav")
$s.Speak($pb)
$s.Dispose()
$utt = @(); $cur = $null; $idx = -1
$texts = @($lines | Where-Object { $_ -notmatch '^\[pause \d+\]$' } | ForEach-Object { ($_ -replace '\{pause \d+\}', '') -replace '\s+', ' ' })
foreach ($e in $t.Log) {
    $f = $e -split "`t"
    if ($f[0] -eq 'B' -and $f[2] -like 'start:*') { $idx = [int]$f[2].Substring(6); $cur = [ordered]@{ line = $idx; text = [string]$texts[$idx]; startMs = [long]$f[1]; endMs = 0; words = @() } }
    elseif ($f[0] -eq 'B' -and $f[2] -like 'end:*') { $cur.endMs = [long]$f[1]; $utt += $cur; $cur = $null }
    elseif ($f[0] -eq 'W' -and $cur) { $cur.words += [ordered]@{ w = $f[4]; startMs = [long]$f[1] } }
}
foreach ($u in $utt) { for ($k = 0; $k -lt $u.words.Count; $k++) { $u.words[$k].endMs = if ($k + 1 -lt $u.words.Count) { $u.words[$k + 1].startMs } else { $u.endMs } } }
$utt | ConvertTo-Json -Depth 5 | Set-Content "$Out.json" -Encoding UTF8
Write-Host "$Out.wav: $($utt.Count) utterances, $([math]::Round($utt[-1].endMs / 1000, 1)) s"
