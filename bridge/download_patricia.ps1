#Requires -Version 5.1
<#
.SYNOPSIS
    Patricia 5.1 (super-agresif UCI motoru) exe'sini resmi GitHub release'inden indirir.

.DESCRIPTION
    Patricia: Adam-Kulju/Patricia - fedakarliklariyla unlu, dunyadaki en agresif
    ust duzey UCI satranc motoru. RoChess scriptinde "Aggressive" modu bu motoru kullanir.

    Varsayilan v3 (AVX2) %90 makinede calisir ve resmi release onerisidir.
    Eski CPU'da calismazsa v2 (SSE) dene:  -Variant v2

    Exe repoya KONMAZ (*.exe gitignore'da). Hedef: repo kokunde patricia\patricia.exe
    bridge\stockfish_bridge.py bu konumu otomatik bulur.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\bridge\download_patricia.ps1
    powershell -ExecutionPolicy Bypass -File .\bridge\download_patricia.ps1 -Variant v2 -Force
#>
param(
    [string]$DestDir = (Join-Path (Split-Path $PSScriptRoot -Parent) "patricia"),
    [ValidateSet("v3", "v2")][string]$Variant = "v3",
    [switch]$Force
)

$ErrorActionPreference = "Stop"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

$ExePath = Join-Path $DestDir "patricia.exe"
if ((Test-Path $ExePath) -and -not $Force) {
    Write-Host "Exe zaten mevcut: $ExePath"
    Write-Host "Yeniden indirmek icin -Force kullan."
    exit 0
}

Write-Host "En guncel Patricia release'i sorgulaniyor..."
$headers = @{ "User-Agent" = "rochess-patricia-downloader" }
$release = Invoke-RestMethod -Uri "https://api.github.com/repos/Adam-Kulju/Patricia/releases/latest" -Headers $headers
$assetName = "patricia_$Variant.exe"
$asset = $release.assets | Where-Object { $_.name -eq $assetName } | Select-Object -First 1
if (-not $asset) {
    throw "Release asset bulunamadi ($assetName, tag: $($release.tag_name)). Manuel indirme: https://github.com/Adam-Kulju/Patricia/releases/latest"
}

Write-Host "Bulundu: $($release.tag_name) / $($asset.name) ($([math]::Round($asset.size/1MB,1)) MB)"
New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $ExePath -Headers $headers -UseBasicParsing
Write-Host "Exe hazir: $ExePath ($([math]::Round((Get-Item $ExePath).Length/1MB,1)) MB)"

Write-Host "Dogrulama (uci):"
$resp = "uci`nisready`nquit" | & $ExePath 2>&1
$idLine = $resp | Where-Object { $_ -match "^id name " } | Select-Object -First 1
if ($idLine) {
    Write-Host $idLine
} else {
    Write-Host "UYARI: Motor yanit vermedi. v3 (AVX2) CPU'nuzda calismayabilir; -Variant v2 ile tekrar deneyin."
    throw "Patricia dogrulamasi basarisiz"
}
Write-Host "Bitti. Kopruyu baslatin (repo kokunden):  python bridge\stockfish_bridge.py"
Write-Host "Sonra loadstring altindaki degiskene bakin:  ROFISH_BOT_MODE = `"Aggressive`""
