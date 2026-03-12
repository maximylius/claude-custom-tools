# search_mbox.ps1 — Direct mbox search, bypasses Thunderbird index
# Discovers Thunderbird profile and accounts automatically — no hardcoded paths.
# Usage: .\search_mbox.ps1 -Keyword "foo" -DateFrom 2026-03-01 -DateTo 2026-03-12
param(
    [string]$Keyword    = "",
    [string]$Sender     = "",
    [string]$Subject    = "",
    [string]$DateFrom   = "",          # YYYY-MM-DD inclusive
    [string]$DateTo     = "",          # YYYY-MM-DD inclusive
    [int]$MaxResults    = 30,
    [switch]$IncludeBody,
    [string[]]$Accounts = @("all"),    # "all" or email substrings e.g. "outlook","hu-berlin"
    [string[]]$Folders  = @("INBOX","Sent")
)

# ── Thunderbird profile discovery ─────────────────────────────────────────────
function Get-TbProfile {
    $base = Join-Path $env:APPDATA "Thunderbird"
    $ini  = Join-Path $base "profiles.ini"
    $sep  = [System.IO.Path]::DirectorySeparatorChar
    if (Test-Path $ini) {
        $text = Get-Content $ini -Raw
        if ($text -match '(?m)^\[Install[0-9A-Fa-f]+\]\r?\nDefault=([^\r\n]+)') {
            $rel = $matches[1].Trim() -replace '/', $sep -replace '^[/\\]', ''
            $p   = Join-Path $base $rel
            if (Test-Path $p) { return $p }
        }
    }
    $profDir = Join-Path $base "Profiles"
    if (Test-Path $profDir) {
        $dirs = Get-ChildItem $profDir -Directory | Sort-Object Name
        $pref = ($dirs | Where-Object Name -like "*default-release*" | Select-Object -First 1) `
             ?? ($dirs | Where-Object Name -like "*default*"         | Select-Object -First 1)
        if ($pref) { return $pref.FullName }
    }
    return $null
}

# ── Account map from prefs.js (mirrors server.js logic) ──────────────────────
function Get-TbAccountMap([string]$profileDir) {
    $prefsFile = Join-Path $profileDir "prefs.js"
    if (-not (Test-Path $prefsFile)) { return @{} }
    $c   = Get-Content $prefsFile -Raw -Encoding UTF8
    $sep = [System.IO.Path]::DirectorySeparatorChar

    $srv = @{}
    [regex]::Matches($c, 'user_pref\("mail\.server\.(server\d+)\.(\w[\w-]*)"\s*,\s*"([^"]+)"\)') |
        ForEach-Object {
            $id,$k,$v = $_.Groups[1].Value,$_.Groups[2].Value,$_.Groups[3].Value
            if (-not $srv[$id]) { $srv[$id] = @{} }
            $srv[$id][$k] = $v
        }

    $idEmail = @{}
    [regex]::Matches($c, 'user_pref\("mail\.identity\.(id\d+)\.useremail"\s*,\s*"([^"]+)"\)') |
        ForEach-Object { $idEmail[$_.Groups[1].Value] = $_.Groups[2].Value.ToLower() }

    $map = @{}
    [regex]::Matches($c, 'user_pref\("mail\.account\.(account\d+)\.server"\s*,\s*"([^"]+)"\)') |
        ForEach-Object {
            $accId,$srvId = $_.Groups[1].Value,$_.Groups[2].Value
            $s = $srv[$srvId]
            if (-not $s -or $s['type'] -notin @('imap','pop3')) { return }
            $email = $null
            if ($c -match "mail\.account\.$accId\.identities`",\s*`"([^`"]+)`"") {
                $email = $idEmail[($matches[1] -split ',')[0].Trim()]
            }
            if (-not $email -and $s['userName'] -match '@') { $email = $s['userName'].ToLower() }
            if (-not $email) { return }
            $dir = $null
            if ($s['directory-rel']) {
                $rel = $s['directory-rel'] -replace '^\[ProfD\]','' -replace '/',$sep -replace '^[/\\]',''
                $dir = Join-Path $profileDir $rel
            } elseif ($s['hostname']) {
                $sub = if ($s['type'] -eq 'imap') { 'ImapMail' } else { 'Mail' }
                $dir = Join-Path $profileDir $sub $s['hostname']
            }
            if ($dir) { $map[$email] = @{ path = $dir } }
        }
    return $map
}


# ── Helpers ───────────────────────────────────────────────────────────────────
function ConvertFrom-Rfc2822Date([string]$raw) {
    $s = $raw.Trim() -replace '^[A-Za-z]+,\s*', ''
    $fmts = @('d MMM yyyy HH:mm:ss zzz','dd MMM yyyy HH:mm:ss zzz','d MMM yyyy HH:mm:ss','dd MMM yyyy HH:mm:ss')
    foreach ($f in $fmts) {
        try { return [datetime]::ParseExact($s,$f,[System.Globalization.CultureInfo]::InvariantCulture,
                     [System.Globalization.DateTimeStyles]::AllowInnerWhite) } catch {}
    }
    return $null
}

$dtFrom  = if ($DateFrom) { [datetime]::Parse($DateFrom) }           else { $null }
$dtTo    = if ($DateTo)   { [datetime]::Parse($DateTo).AddDays(1) }  else { $null }
$results = [System.Collections.Generic.List[object]]::new()

function Emit-Email($h, $bodyBuf, $account, $folder) {
    $dt = $null
    if ($h['Date']) { $dt = ConvertFrom-Rfc2822Date $h['Date'] }
    if ($dtFrom -and $dt -and $dt -lt $dtFrom) { return }
    if ($dtTo   -and $dt -and $dt -ge $dtTo)   { return }
    if ($Sender  -and ($h['From']    -notlike "*$Sender*"))   { return }
    if ($Subject -and ($h['Subject'] -notlike "*$Subject*"))  { return }
    if ($Keyword) {
        $hay = ($h['Subject'], $h['From'], $h['To'], $h['Cc'] -join ' ')
        if ($IncludeBody) { $hay += ' ' + $bodyBuf.ToString() }
        if ($hay -notlike "*$Keyword*") { return }
    }
    $results.Add([PSCustomObject]@{
        account   = $account
        folder    = $folder
        date      = if ($dt) { $dt.ToString('yyyy-MM-ddTHH:mm:ss') } else { $h['Date'] }
        from      = $h['From'];  to = $h['To'];  subject = $h['Subject']
        messageId = $h['Message-ID']
        body      = if ($IncludeBody) { $bodyBuf.ToString() } else { '' }
    })
}

function Search-Mbox([string]$path, [string]$account, [string]$folder) {
    if (-not (Test-Path $path)) { return }
    $sr = [System.IO.StreamReader]::new($path, [System.Text.Encoding]::Latin1, $false)
    $h = @{}; $bodyBuf = [System.Text.StringBuilder]::new()
    $lastKey = ''; $inHeader = $false; $bodyMode = $false; $inMsg = $false
    try {
        while ($null -ne ($line = $sr.ReadLine())) {
            if ($line.Length -gt 5 -and $line.StartsWith('From ') -and $line -match '^From \S') {
                if ($inMsg) { Emit-Email $h $bodyBuf $account $folder }
                if ($results.Count -ge $MaxResults) { return }
                $h = @{}; $bodyBuf = [System.Text.StringBuilder]::new()
                $lastKey = ''; $inHeader = $true; $bodyMode = $false; $inMsg = $true; continue
            }
            if (-not $inMsg) { continue }
            if ($inHeader) {
                if ($line.Length -eq 0) { $inHeader = $false; $bodyMode = $IncludeBody; continue }
                if ($line[0] -eq ' ' -or $line[0] -eq "`t") { if ($lastKey) { $h[$lastKey] += ' ' + $line.Trim() } }
                elseif ($line -match '^([A-Za-z0-9\-]+):\s*(.*)$') { $lastKey = $matches[1]; $h[$lastKey] = $matches[2] }
            } elseif ($bodyMode) { [void]$bodyBuf.AppendLine($line) }
        }
        if ($inMsg) { Emit-Email $h $bodyBuf $account $folder }
    } finally { $sr.Close() }
}

# ── Main ──────────────────────────────────────────────────────────────────────
$profile = Get-TbProfile
if (-not $profile) { Write-Error "Thunderbird profile not found"; exit 1 }
$AccountMap = Get-TbAccountMap $profile

$targets = if ($Accounts -contains 'all') {
    $AccountMap.Keys
} else {
    $AccountMap.Keys | Where-Object { $addr = $_; $Accounts | Where-Object { $addr -like "*$_*" } }
}

foreach ($addr in $targets) {
    foreach ($f in $Folders) {
        Search-Mbox (Join-Path $AccountMap[$addr].path $f) $addr $f
        if ($results.Count -ge $MaxResults) { break }
    }
    if ($results.Count -ge $MaxResults) { break }
}

[PSCustomObject]@{ count = $results.Count; results = $results } | ConvertTo-Json -Depth 4
