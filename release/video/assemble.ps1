# Cuts the raw screen recording into the segments listed in segments.json, burns an English caption bar into each,
# and concatenates them with the title cards. Writes watchdog-demo.mp4 (1920x1080, 30 fps) and watchdog-demo.srt.
# segments.json: [ { "start": 12.0, "end": 30.0, "caption": "..." , "speed": 1 }, ... ]   (seconds in raw.mp4)
param([string]$Raw = (Join-Path $PSScriptRoot 'raw.mp4'))   # each segment may set "file" and "layout" ("composite" or "full")
$ErrorActionPreference = 'Stop'
$d = $PSScriptRoot
$font = "C\:/Windows/Fonts/segoeui.ttf"
$segs = Get-Content (Join-Path $d 'segments.json') -Raw | ConvertFrom-Json
$parts = @(); $srt = @(); $t = 0.0; $n = 0
function Ts([double]$s) { $ts = [TimeSpan]::FromSeconds($s); '{0:00}:{1:00}:{2:00},{3:000}' -f [int]$ts.TotalHours, $ts.Minutes, $ts.Seconds, $ts.Milliseconds }
function Dur($f) { [double](ffprobe -v error -show_entries format=duration -of csv=p=0 $f) }
function AddCard($name, $caption) {
    $script:parts += (Join-Path $d "$name.mp4"); $len = Dur (Join-Path $d "$name.mp4")
    if ($caption) { $script:n++; $script:srt += "$script:n`n$(Ts $script:t) --> $(Ts ($script:t + $len))`n$caption`n" }
    $script:t += $len
}
AddCard 'card-intro' 'Most AI meeting assistants help you remember what happened. Intelligent Watchdog helps you while it is happening.'
AddCard 'card-synthetic' 'Live demo: the meeting lines are a synthetic script. Everything the AI does is real.'
$i = 0
foreach ($s in $segs) {
    $i++
    $out = Join-Path $d ("seg{0:00}.mp4" -f $i)
    $speed = if ($s.speed) { [double]$s.speed } else { 1.0 }
    $cap = $s.caption.Replace("'", "’").Replace(':', '\:').Replace(',', '\,').Replace('%', '\%')
    $vf = "fps=30,scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:color=0x17212B,setpts=PTS/$speed," +
          "drawbox=x=0:y=ih-96:w=iw:h=96:color=0x17212B@0.88:t=fill,drawtext=fontfile='$font':text='$cap':fontcolor=white:fontsize=34:x=(w-text_w)/2:y=h-66"
    $src = if ($s.file) { Join-Path $d $s.file } else { $Raw }
    $capf = "drawbox=x=0:y=ih-96:w=iw:h=96:color=0x17212B@0.88:t=fill,drawtext=fontfile='$font':text='$cap':fontcolor=white:fontsize=34:x=(w-text_w)/2:y=h-66"
    if ($s.layout -eq 'composite') {
        # Companion window (left) and the Watchdog popup (bottom right) only: the rest of the desktop is left out.
        $fc = "[0:v]fps=30,setpts=PTS/$speed,split=2[a][b];[a]crop=1580:1340:0:150,scale=-2:960[comp];[b]crop=630:620:1906:884,scale=640:-2[pop];" +
              "color=c=0x17212B:s=1920x1080:r=30[bg];[bg][comp]overlay=24:24:shortest=1[x];[x][pop]overlay=1250:220,$capf[v]"
        ffmpeg -hide_banner -loglevel error -y -ss $s.start -to $s.end -i $src -filter_complex $fc -map '[v]' -an -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p $out
    } elseif ($s.layout -eq 'terminal') {
        $tv = "fps=30,crop=2560:460:0:140,scale=1920:-2,pad=1920:1080:0:(oh-ih)/2-60:color=0x0C0C0C,$capf"
        ffmpeg -hide_banner -loglevel error -y -ss $s.start -to $s.end -i $src -vf $tv -an -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p $out
    } else {
        ffmpeg -hide_banner -loglevel error -y -ss $s.start -to $s.end -i $src -vf $vf -an -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p $out
    }
    $parts += $out
    $len = Dur $out
    $n++; $srt += "$n`n$(Ts $t) --> $(Ts ($t + $len))`n$($s.caption)`n"; $t += $len
    if ($s.after -eq 'arch') { AddCard 'card-arch' 'Hybrid by consent: meeting lines on device; the cloud only for a short query you asked for.' }
}
AddCard 'card-close' 'On-device AI for the meeting. The cloud only when you ask.'
$list = Join-Path $d 'concat.txt'
$parts | ForEach-Object { "file '$($_.Replace('\', '/'))'" } | Set-Content $list -Encoding ascii
$final = Join-Path $d 'watchdog-demo.mp4'
ffmpeg -hide_banner -loglevel error -y -f concat -safe 0 -i $list -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p -movflags +faststart $final
($srt -join "`n") | Set-Content (Join-Path $d 'watchdog-demo.srt') -Encoding utf8
"final: $final  duration $([math]::Round((Dur $final), 1)) s"
