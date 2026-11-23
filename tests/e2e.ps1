# Opens a test text box, selects $Text, presses Ctrl+Alt+C, and prints what the helper pasted back.
param([string]$Text)
Add-Type -AssemblyName System.Windows.Forms
Add-Type -Name K -Namespace W -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte v, byte s, uint f, UIntPtr e); [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);'
$f = [System.Windows.Forms.Form]@{ Text = 'clcx test'; Width = 600; Height = 300; TopMost = $true }
$tb = [System.Windows.Forms.TextBox]@{ Multiline = $true; Dock = 'Fill'; Text = $Text }
$f.Controls.Add($tb)
$f.Show(); [W.K]::SetForegroundWindow($f.Handle) | Out-Null; $tb.Focus() | Out-Null; $tb.SelectAll()
for ($i = 0; $i -lt 20; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 25 }
[W.K]::keybd_event(0x11,0,0,[UIntPtr]::Zero); [W.K]::keybd_event(0x12,0,0,[UIntPtr]::Zero); [W.K]::keybd_event(0x43,0,0,[UIntPtr]::Zero)
[W.K]::keybd_event(0x43,0,2,[UIntPtr]::Zero); [W.K]::keybd_event(0x12,0,2,[UIntPtr]::Zero); [W.K]::keybd_event(0x11,0,2,[UIntPtr]::Zero)
$deadline = (Get-Date).AddSeconds(150)
while ((Get-Date) -lt $deadline -and $tb.Text -eq $Text) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
for ($i = 0; $i -lt 10; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
"RESULT: [$($tb.Text)]"
$f.Close()
