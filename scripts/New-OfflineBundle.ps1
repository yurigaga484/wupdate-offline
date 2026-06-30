[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ManifestPath,

    [Parameter(Mandatory)]
    [string]$BundlePath
)

Set-StrictMode -Version Latest
$manifest = Get-Content -Path $ManifestPath -Raw | ConvertFrom-Json
New-Item -ItemType Directory -Path $BundlePath -Force | Out-Null
Copy-Item -Path $ManifestPath -Destination (Join-Path -Path $BundlePath -ChildPath 'download-manifest.json') -Force

$installer = @'
[CmdletBinding()]
param([int]$DeferHours = 0)

Set-StrictMode -Version Latest
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$manifest = Get-Content -Path (Join-Path $root 'download-manifest.json') -Raw | ConvertFrom-Json
$computerName = $env:COMPUTERNAME
$computerShortName = ($computerName -split '\.')[0]
$plan = $manifest.perComputer | Where-Object {
    $_.computerName -eq $computerName -or
    $_.computerName -eq $computerShortName -or
    (($_.computerName -split '\.')[0]) -eq $computerShortName
}

if (-not $plan) {
    Write-EventLog -LogName Application -Source 'Windows PowerShell' -EntryType Information -EventId 3001 -Message "WUpdateOffline: No plan found for $computerName."
    exit 0
}

if ($DeferHours -gt 0) {
    Start-Sleep -Seconds ([Math]::Min($DeferHours * 3600, 86400))
}

foreach ($update in $plan.missingUpdates) {
    if (-not $update.fileName) {
        Write-EventLog -LogName Application -Source 'Windows PowerShell' -EntryType Warning -EventId 3002 -Message "WUpdateOffline: No downloadable file was found for $($update.kb) on $computerName."
        continue
    }

    $file = Join-Path $root $update.fileName
    if ($file -like '*.msu') {
        Start-Process -FilePath 'wusa.exe' -ArgumentList "`"$file`" /quiet /norestart" -Wait
    }
    elseif ($file -like '*.cab') {
        Start-Process -FilePath 'dism.exe' -ArgumentList "/Online /Add-Package /PackagePath:`"$file`" /Quiet /NoRestart" -Wait
    }
}
'@

Set-Content -Path (Join-Path -Path $BundlePath -ChildPath 'Install-Updates.ps1') -Value $installer -Encoding UTF8

foreach ($download in @($manifest.downloads)) {
    $target = Join-Path -Path $BundlePath -ChildPath $download.fileName
    Invoke-WebRequest -Uri $download.url -OutFile $target

    if ($download.sha256 -and $download.sha256 -notmatch '^REPLACE_') {
        $actual = (Get-FileHash -Path $target -Algorithm SHA256).Hash
        if ($actual -ne $download.sha256) {
            throw "Hash mismatch for $($download.fileName). Expected $($download.sha256), got $actual."
        }
    }
}
