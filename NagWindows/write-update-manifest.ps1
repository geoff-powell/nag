# Writes windows-update.json, which installed copies of Nag read to find the latest Windows build.
#   ./NagWindows/write-update-manifest.ps1 -Archive build/Nag-win-x64.zip -Version 1.0.1 -Build 4000200 `
#       -Url https://github.com/<owner>/<repo>/releases/download/<tag>/<zip name> -Output build/windows-update.json
param(
    [Parameter(Mandatory)][string]$Archive,
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][long]$Build,
    [Parameter(Mandatory)][string]$Url,
    [Parameter(Mandatory)][string]$Output,
    [string]$NotesUrl = ''
)
$ErrorActionPreference = 'Stop'
$file = Get-Item -LiteralPath $Archive
$manifest = [ordered]@{
    version = $Version
    build   = $Build
    url     = $Url
    sha256  = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    size    = $file.Length
}
if ($NotesUrl) { $manifest.notesUrl = $NotesUrl }
$manifest | ConvertTo-Json | Set-Content -LiteralPath $Output -Encoding utf8NoBOM
Write-Output "Wrote $Output"
