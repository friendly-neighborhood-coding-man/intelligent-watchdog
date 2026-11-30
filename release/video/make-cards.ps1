# Title cards for the demo video (1920x1080, 30 fps). Text only; no logos or third-party marks.
$ErrorActionPreference = 'Stop'
$d = $PSScriptRoot
$font = "C\:/Windows/Fonts/segoeui.ttf"; $bold = "C\:/Windows/Fonts/seguisb.ttf"
function Card($name, $secs, $lines) {
    $f = @()
    foreach ($l in $lines) {
        $t = $l.t.Replace("'", "’").Replace(':', '\:').Replace(',', '\,')
        $f += "drawtext=fontfile='$(if ($l.b) { $bold } else { $font })':text='$t':fontcolor=$($l.c):fontsize=$($l.s):x=(w-text_w)/2:y=$($l.y)"
    }
    $vf = ($f -join ',') + ",fade=t=in:st=0:d=0.4,fade=t=out:st=$($secs - 0.4):d=0.4"
    ffmpeg -hide_banner -loglevel error -y -f lavfi -i "color=c=0x17212B:s=1920x1080:r=30:d=$secs" -vf $vf -c:v libx264 -preset veryfast -crf 18 -pix_fmt yuv420p (Join-Path $d "$name.mp4")
}
Card 'card-intro' 9 @(
    @{ t = 'Intelligent Watchdog'; s = 72; y = 330; c = 'white'; b = $true },
    @{ t = 'Most AI meeting assistants help you remember what happened.'; s = 40; y = 480; c = '0xC9D2DA' },
    @{ t = 'Intelligent Watchdog helps you while it is happening.'; s = 40; y = 540; c = '0x2FB3A6'; b = $true },
    @{ t = 'Gemini Nano on device + Gemini in the cloud, through Firebase AI Logic'; s = 30; y = 680; c = '0x8C99A6' }
)
Card 'card-synthetic' 4 @(
    @{ t = 'Live demo'; s = 56; y = 400; c = 'white'; b = $true },
    @{ t = 'The meeting lines are a synthetic script. Everything the AI does is real.'; s = 34; y = 500; c = '0xC9D2DA' }
)
Card 'card-arch' 14 @(
    @{ t = 'Hybrid by consent'; s = 60; y = 250; c = 'white'; b = $true },
    @{ t = 'Every meeting line: Gemini Nano in Chrome (Firebase AI Logic, ONLY_ON_DEVICE)'; s = 34; y = 400; c = '0x2FB3A6' },
    @{ t = 'Files: names and dates only, from folders you chose - never sent to a model'; s = 34; y = 470; c = '0xC9D2DA' },
    @{ t = 'Cloud: only a short query you asked for, after per-meeting consent'; s = 34; y = 540; c = '0xC9D2DA' },
    @{ t = 'Gemini + Google Search grounding, protected by Firebase App Check'; s = 34; y = 610; c = '0xC9D2DA' },
    @{ t = 'Network guard blocks every other cloud request. Transcript stays on the PC.'; s = 34; y = 680; c = '0xC9D2DA' }
)
Card 'card-close' 8 @(
    @{ t = 'Intelligent Watchdog'; s = 64; y = 380; c = 'white'; b = $true },
    @{ t = 'On-device AI for the meeting. The cloud only when you ask.'; s = 38; y = 500; c = '0x2FB3A6' },
    @{ t = 'github.com/friendly-neighborhood-coding-man/intelligent-watchdog  -  Apache-2.0'; s = 28; y = 640; c = '0x8C99A6' }
)
Get-ChildItem $d -Filter 'card-*.mp4' | ForEach-Object { "$($_.Name) $($_.Length)" }
