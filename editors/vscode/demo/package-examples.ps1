$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$out = Join-Path $root 'out/demo-examples'
$src = Get-Content -LiteralPath (Join-Path $out 'generation.txt') -TotalCount 1
$zip = Join-Path $out 'slopifc-examples.zip'
$inputs = @(
    foreach ($name in 'original','high','windows','wide','fix','grid','long') { Join-Path $src $name }
    foreach ($file in 'slopifc-demo.mp4','slopifc-replay.html') { Join-Path $out $file }
    Join-Path $PSScriptRoot 'coordinates.html'
    Join-Path $PSScriptRoot 'EXAMPLES.txt'
    Join-Path $root 'LICENSE'
    Join-Path $root 'editors/vscode/dist/ThirdPartyNotices.txt'
)
Compress-Archive -LiteralPath $inputs -DestinationPath $zip -Force
$verify = Join-Path $out ('verify-' + [guid]::NewGuid().ToString('N'))
Expand-Archive -LiteralPath $zip -DestinationPath $verify
$cli = Join-Path $root 'editors/vscode/dist/slopifc-authoring.exe'
foreach ($name in 'original','high','windows','wide','fix','grid','long') {
    $dir = Join-Path $verify $name
    $entry = Get-ChildItem -LiteralPath $dir -Filter '*.slopifc' | Where-Object Name -ne 'catalog.slopifc'
    $dest = Join-Path $verify "built-$name"
    '[]' | & $cli build-buffers $entry.FullName -o $dest
    if ($LASTEXITCODE -ne 0) { throw "Build failed for $name" }
    if ((Get-FileHash "$dest/model.ifc").Hash -ne (Get-FileHash "$dir/model.ifc").Hash) { throw "IFC mismatch for $name" }
}
& ffmpeg -v error -xerror -i (Join-Path $verify 'slopifc-demo.mp4') -f null -
if ($LASTEXITCODE -ne 0) { throw 'Video decode failed' }
Get-Item -LiteralPath $zip | Select-Object FullName,Length
