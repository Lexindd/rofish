#Requires -Version 5.1
<#
.SYNOPSIS
    Stockfish 19 (windows-x86-64-universal) exe'sini resmi GitHub release'inden indirir.

.DESCRIPTION
    Exe ~103 MB oldugu icin repoya KONMAZ (.gitignore'da *.exe var).
    Bu script en guncel resmi release'i bulur (tag ornegin sf_19),
    universal zip'i indirir ve exe'yi repo kokundeki .\stockfish\ klasorune koyar
    (bu dosya bridge\ altindadir; varsayilan hedef bir ust klasordur).
    bridge\stockfish_bridge.py bu konumu otomatik bulur.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\bridge\download_stockfish.ps1
    powershell -ExecutionPolicy Bypass -File .\bridge\download_stockfish.ps1 -Force
#>
param(
    [string]$DestDir = (Join-Path (Split-Path $PSScriptRoot -Parent) "stockfish"),
    [switch]$Force
)

$ErrorActionPreference = "Stop"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

$ExePath = Join-Path $DestDir "stockfish-windows-x86-64-universal.exe"
if ((Test-Path $ExePath) -and -not $Force) {
    Write-Host "Exe zaten mevcut: $ExePath"
    Write-Host "Yeniden indirmek icin -Force kullan."
    exit 0
}

Write-Host "En guncel Stockfish release'i sorgulaniyor..."
$headers = @{ "User-Agent" = "rochess-stockfish-downloader" }
$release = Invoke-RestMethod -Uri "https://api.github.com/repos/official-stockfish/Stockfish/releases/latest" -Headers $headers
$asset = $release.assets | Where-Object { $_.name -like "stockfish-windows-x86-64*.zip" } | Select-Object -First 1
if (-not $asset) {
    throw "Release asset bulunamadi (tag: $($release.tag_name)). Manuel indirme: https://github.com/official-stockfish/Stockfish/releases/latest"
}

Write-Host "Bulundu: $($release.tag_name) / $($asset.name) ($([math]::Round($asset.size/1MB,1)) MB)"
$zipPath = Join-Path $env:TEMP $asset.name
Write-Host "Indiriliyor: $($asset.browser_download_url)"
Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath -Headers $headers -UseBasicParsing

$extractDir = Join-Path $env:TEMP ("stockfish-" + $release.tag_name)
if (Test-Path $extractDir) { Remove-Item $extractDir -Recurse -Force }
Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force

$found = Get-ChildItem -Path $extractDir -Recurse -Filter "*.exe" | Select-Object -First 1
if (-not $found) { throw "Zip icinde exe bulunamadi: $extractDir" }

New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
Copy-Item $found.FullName -Destination $ExePath -Force
Write-Host "Exe hazir: $ExePath ($([math]::Round((Get-Item $ExePath).Length/1MB,1)) MB)"

Write-Host "Dogrulama (uci):"
"uci`nquit" | & $ExePath 2>&1 | Select-Object -First 3
Write-Host "Bitti. Simdi kopruyu baslatin (repo kokunden):  python bridge\stockfish_bridge.py"
