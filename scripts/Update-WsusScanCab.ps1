[CmdletBinding()]
param(
    [string]$Url = 'https://go.microsoft.com/fwlink/?LinkID=74689',

    [string]$OutputPath = '.\data\wsusscn2.cab',

    [switch]$SkipSignatureCheck
)

Set-StrictMode -Version Latest
$parent = Split-Path -Path $OutputPath -Parent
if ($parent -and -not (Test-Path -Path $parent)) {
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
}

Write-Host "Downloading wsusscn2.cab from $Url"
Invoke-WebRequest -Uri $Url -OutFile $OutputPath
$hash = Get-FileHash -Path $OutputPath -Algorithm SHA256

if (-not $SkipSignatureCheck) {
    $signature = Get-AuthenticodeSignature -FilePath $OutputPath
    if ($signature.Status -ne 'Valid') {
        throw "wsusscn2.cab signature validation failed: $($signature.Status)"
    }
}

[pscustomobject]@{
    path = (Resolve-Path -Path $OutputPath).Path
    sha256 = $hash.Hash
    downloadedAt = (Get-Date).ToUniversalTime().ToString('o')
}
