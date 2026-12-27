$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$out = Join-Path $root 'out/demo-050'
$generation = Split-Path -Parent (Get-Content -LiteralPath (Join-Path $out 'generation.txt') -TotalCount 1)
$zip = Join-Path $out 'slopifc-demo-0.5.0.zip'
$inputs = @(
    foreach ($file in 'slopifc-demo.mp4','slopifc-live.mp4','live-run.json','slopifc-replay.html') { Join-Path $out $file }
    foreach ($dir in 'alder','slanted','bend','source') { Join-Path $generation $dir }
    Join-Path $PSScriptRoot 'START-HERE.txt'
    Join-Path $root 'LICENSE'
    Join-Path $root 'editors/vscode/dist/ThirdPartyNotices.txt'
)
Compress-Archive -LiteralPath $inputs -DestinationPath $zip -Force
$verify = Join-Path $out ('check-' + [guid]::NewGuid().ToString('N'))
Expand-Archive -LiteralPath $zip -DestinationPath $verify
$cli = Join-Path $root 'editors/vscode/dist/slopifc-authoring.exe'
foreach ($model in 'alder','slanted','bend') {
    $entry = if ($model -eq 'alder') {'alder/house'} else {$model}
    $dest = Join-Path $verify "built-$model"
    '[]' | & $cli build-buffers (Join-Path $verify "source/$entry.slopifc") -o $dest
    if ($LASTEXITCODE -ne 0) { throw "Build failed for $model" }
    $actual = (Get-FileHash -LiteralPath (Join-Path $dest 'model.ifc')).Hash
    $expected = (Get-FileHash -LiteralPath (Join-Path $verify "$model/model.ifc")).Hash
    $manifest = Get-Content -LiteralPath (Join-Path $verify "$model/manifest.json") -Raw | ConvertFrom-Json
    if ($actual -ne $expected -or $expected -ne $manifest.ifc_sha256) { throw "IFC mismatch for $model" }
    Write-Output "$model verified $actual"
}
foreach ($item in 'slopifc-demo.mp4','slopifc-live.mp4') {
    & ffmpeg -v error -xerror -i (Join-Path $verify $item) -f null -
    if ($LASTEXITCODE -ne 0) { throw "Decode failed for $item" }
}
Get-Item -LiteralPath $zip | Select-Object FullName,Length
