# embed_ui.ps1 - Converts ui.html into C byte array header ui_html_gen.h
$ErrorActionPreference = "Stop"
$src = Join-Path $PSScriptRoot "ui.html"
$dst = Join-Path $PSScriptRoot "ui_html_gen.h"
$bytes = [System.IO.File]::ReadAllBytes($src)

$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("#ifndef CLASHIC_UI_HTML_GEN_H")
[void]$sb.AppendLine("#define CLASHIC_UI_HTML_GEN_H")
[void]$sb.AppendLine("static const unsigned char CLASHIC_UI_HTML[] = {")
for ($i = 0; $i -lt $bytes.Length; $i += 16) {
    $end = [Math]::Min($i + 16, $bytes.Length)
    $chunk = for ($j = $i; $j -lt $end; $j++) { "0x{0:X2}" -f $bytes[$j] }
    [void]$sb.AppendLine("    " + ($chunk -join ", ") + ",")
}
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("static const unsigned int CLASHIC_UI_HTML_LEN = $($bytes.Length)u;")
[void]$sb.AppendLine("#endif")

[System.IO.File]::WriteAllText($dst, $sb.ToString(), [System.Text.Encoding]::ASCII)
Write-Output "EMBED_UI: OK ($($bytes.Length) bytes -> $dst)"
