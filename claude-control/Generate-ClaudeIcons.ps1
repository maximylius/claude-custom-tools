# ============================================================
# Generate-ClaudeIcons.ps1
# Pre-generates all 663 Claude icons:
#   51 arc steps (0,2,4,...,100%) x 13 time labels = 663 icons
#
# Output structure:
#   .\claude-icons\5h\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\4h\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\3h\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\2h\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\1.5h\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\60m\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\45m\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\30m\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\20m\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\15m\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\10m\icon_000.ico, icon_002.ico ... icon_100.ico
#   .\claude-icons\5m\icon_000.ico,  icon_002.ico ... icon_100.ico
#
# REQUIREMENTS: PowerShell 5.1+ on Windows (no extra installs)
# USAGE: Run once. Takes ~1-2 minutes. Re-run to regenerate.
# ============================================================

Add-Type -AssemblyName System.Drawing

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
$OutputDir     = Join-Path $PSScriptRoot "claude-icons"
$IconSize      = 256
$ArcWidth      = 60
$ArcWidthFull  = 72
$ArcPadding    = 4
$LogoPadding   = 0

$ClaudeBrandColor = [System.Drawing.Color]::FromArgb(255, 207, 157, 107)
$FontFamily = "Segoe UI"
$FontStyle  = [System.Drawing.FontStyle]::Bold

$TimeLabels = @("5h","4h","3h","2h","1.5h","1.2h","60m","45m","30m","20m","15m","10m","5m")

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Lerp-Color([System.Drawing.Color]$A, [System.Drawing.Color]$B, [double]$T) {
    return [System.Drawing.Color]::FromArgb(255,
        [int]($A.R + ($B.R - $A.R) * $T),
        [int]($A.G + ($B.G - $A.G) * $T),
        [int]($A.B + ($B.B - $A.B) * $T))
}

function Get-ArcColor([int]$Pct) {
    $green  = [System.Drawing.Color]::FromArgb(255,   0, 200,  83)
    $yellow = [System.Drawing.Color]::FromArgb(255, 255, 214,   0)
    $red    = [System.Drawing.Color]::FromArgb(255, 213,   0,   0)
    if ($Pct -lt 33)     { return $green }
    elseif ($Pct -lt 66) { return Lerp-Color $green $yellow (($Pct - 33) / 33.0) }
    elseif ($Pct -lt 95) { return Lerp-Color $yellow $red   (($Pct - 66) / 29.0) }
    else                 { return $red }
}

function Save-AsIco([System.Drawing.Bitmap]$Bmp, [string]$Path) {
    $pngStream = New-Object System.IO.MemoryStream
    $Bmp.Save($pngStream, [System.Drawing.Imaging.ImageFormat]::Png)
    $pngData = $pngStream.ToArray()
    $pngStream.Dispose()
    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Create)
    $bw = New-Object System.IO.BinaryWriter($fs)
    $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]1)
    $bw.Write([byte]0);   $bw.Write([byte]0);   $bw.Write([byte]0);  $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)
    $bw.Write([uint32]$pngData.Length)
    $bw.Write([uint32]22)
    $bw.Write($pngData)
    $bw.Flush(); $bw.Dispose(); $fs.Dispose()
}

function New-Icon([int]$Pct, [string]$Label, [string]$OutPath) {
    $curArcW   = if ($Pct -eq 100) { $ArcWidthFull } else { $ArcWidth }
    $arcRadius = ($IconSize / 2) - $ArcPadding - ($curArcW / 2)
    $arcX      = ($IconSize / 2) - $arcRadius
    $arcRect   = New-Object System.Drawing.RectangleF($arcX, $arcX, ($arcRadius * 2), ($arcRadius * 2))

    $canvas = New-Object System.Drawing.Bitmap($IconSize, $IconSize, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($canvas)
    $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $g.Clear([System.Drawing.Color]::Transparent)

    # White background circle — ensures legibility over the Claude app icon
    $bgBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
    $g.FillEllipse($bgBrush, 0, 0, $IconSize, $IconSize)
    $bgBrush.Dispose()

    # Track ring
    $trackPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 220, 220, 220), $curArcW)
    $trackPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $trackPen.EndCap   = [System.Drawing.Drawing2D.LineCap]::Round
    $g.DrawArc($trackPen, $arcRect, -90, 360)
    $trackPen.Dispose()

    # Progress arc
    if ($Pct -gt 0) {
        $arcPen = New-Object System.Drawing.Pen((Get-ArcColor $Pct), $curArcW)
        $arcPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $arcPen.EndCap   = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawArc($arcPen, $arcRect, -90, ($Pct / 100.0) * 360.0)
        $arcPen.Dispose()
    }

    # Center label
    $innerDiameter = $IconSize - 2 * ($ArcPadding + $curArcW + $LogoPadding)
    $displayLabel  = $Label -replace 'h$', ''   # strip trailing "h": "5h"->"5", "1.5h"->"1.5"
    # Single-digit integers (2,3,4,5) get larger font; multi-char labels scale down
    $fontSize      = $innerDiameter * $(if ($displayLabel.Length -eq 1) { 1.1 } else { 0.90 })
    if ($displayLabel.Length -ge 4) { $fontSize *= 0.78 }
    if ($displayLabel.Length -ge 5) { $fontSize *= 0.88 }

    $labelMinutes = switch ($Label) {
        "5h" {300} "4h" {240} "3h" {180} "2h" {120} "1.5h" {90} "1.2h" {72}
        "60m" {60} "45m" {45} "30m" {30} "20m" {20} "15m" {15} "10m" {10} "5m" {5}
        default {999}
    }

    if ($labelMinutes -gt 60) {
        # Text label — black, centred
        $font      = New-Object System.Drawing.Font($FontFamily, $fontSize, $FontStyle, [System.Drawing.GraphicsUnit]::Pixel)
        $brush     = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::Black)
        $strFormat = New-Object System.Drawing.StringFormat
        $strFormat.Alignment     = [System.Drawing.StringAlignment]::Center
        $strFormat.LineAlignment = [System.Drawing.StringAlignment]::Center
        $g.DrawString($displayLabel, $font, $brush, (New-Object System.Drawing.RectangleF(0, 0, $IconSize, $IconSize)), $strFormat)
        $font.Dispose(); $brush.Dispose(); $strFormat.Dispose()
    } else {
        # Clock face — grey pie for the remaining fraction of the hour,
        # white for the rest (background already white).
        # Sweep starts at 12 o'clock (-90°) and goes clockwise.
        $innerRadius = [float]($arcRadius - ($curArcW / 2.0))
        $innerX      = [float](($IconSize / 2.0) - $innerRadius)
        $innerDiam   = [float]($innerRadius * 2.0)
        # Base grey: darken 10% per step for labels below 15m
        $baseGrey = 170
        if     ($labelMinutes -eq 10) { $baseGrey = [int]($baseGrey * 0.80) }
        elseif ($labelMinutes -eq  5) { $baseGrey = [int]($baseGrey * 0.80 * 0.80) }
        $clockBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, $baseGrey, $baseGrey, $baseGrey))
        if ($labelMinutes -ge 60) {
            # Grey arc: 30°-360° (0°-30° stays white)
            $g.FillPie($clockBrush, $innerX, $innerX, $innerDiam, $innerDiam, [float](-90 + 30), [float]330)
        } else {
            # Grey pie = remaining minutes (labelMinutes).
            # White zone (elapsed) runs from 12 o'clock clockwise for (60-labelMinutes)/60 of the circle.
            # Grey starts right after the white zone and sweeps labelMinutes/60 of the circle back to 12.
            $sweepAngle = [float](($labelMinutes / 60.0) * 360.0)
            $startAngle = [float](-90.0 + ((60 - $labelMinutes) / 60.0) * 360.0)
            $g.FillPie($clockBrush, $innerX, $innerX, $innerDiam, $innerDiam, $startAngle, $sweepAngle)
        }
        $clockBrush.Dispose()
    }
    $g.Dispose()

    Save-AsIco $canvas $OutPath
    $canvas.Dispose()
}

# ---------------------------------------------------------------------------
# Generate all icons
# ---------------------------------------------------------------------------
if (-not (Test-Path $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir | Out-Null
}

$total   = $TimeLabels.Count * 51   # 13 labels x 51 steps = 663
$current = 0
$sw      = [System.Diagnostics.Stopwatch]::StartNew()

Write-Host "Generating $total icons ($($TimeLabels.Count) labels x 51 arc steps, 2% each)..." -ForegroundColor Cyan
Write-Host "Output: $OutputDir" -ForegroundColor Gray
Write-Host ""

foreach ($label in $TimeLabels) {
    $labelDir = Join-Path $OutputDir $label
    if (-not (Test-Path $labelDir)) {
        New-Item -ItemType Directory -Path $labelDir | Out-Null
    }

    for ($pct = 0; $pct -le 100; $pct += 2) {
        $outPath = Join-Path $labelDir ("icon_{0:D3}.ico" -f $pct)
        New-Icon -Pct $pct -Label $label -OutPath $outPath
        $current++

        if ($pct % 50 -eq 0 -or $pct -eq 100) {
            $pctDone = [int](($current / $total) * 100)
            $elapsed = $sw.Elapsed.TotalSeconds
            $eta     = if ($current -gt 0) { [int](($elapsed / $current) * ($total - $current)) } else { 0 }
            Write-Host ("  [{0,4}/{1}] {2,3}% done  label={3,-6} arc={4,3}%  ETA ~{5}s" -f $current, $total, $pctDone, $label, $pct, $eta) -ForegroundColor Gray
        }
    }

    Write-Host "  done: $label" -ForegroundColor Green
}

$sw.Stop()

$totalMB = [Math]::Round((Get-ChildItem $OutputDir -Recurse -Filter *.ico | Measure-Object -Property Length -Sum).Sum / 1MB, 1)

Write-Host ""
Write-Host ("All $total icons generated in {0:F1}s  ({1} MB on disk)" -f $sw.Elapsed.TotalSeconds, $totalMB) -ForegroundColor Green
Write-Host "Next step: run Update-ClaudeIcon.ps1 to activate live updates." -ForegroundColor Yellow