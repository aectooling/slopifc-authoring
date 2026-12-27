# Run after zig build and npm run package in editors/vscode.
[CmdletBinding()]
param([string]$Destination)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location -LiteralPath $root
try {
    $version = (Get-Content -LiteralPath 'editors/vscode/package.json' -Raw | ConvertFrom-Json).version
    if (-not $Destination) { $Destination = Join-Path $root 'out' }
    $zip = Join-Path $Destination "slopifc-authoring-$version-win64.zip"
    if (Test-Path -LiteralPath $zip) { throw "Choose a fresh destination. $zip already exists." }
    $stage = Join-Path $Destination ("authoring-" + $version + "-" + [guid]::NewGuid().ToString('N'))
    $directories = @('bin','docs','tests','examples/scratch','examples/dsl','editors/vscode/dist')
    foreach ($folder in $directories) {
        New-Item -ItemType Directory -Path (Join-Path $stage $folder) | Out-Null
    }
    Copy-Item -LiteralPath 'LICENSE','build.zig','zig','lib' -Destination $stage -Recurse
    Copy-Item -LiteralPath 'docs/api-reference.md','docs/language-reference.md','docs/editor-tooling.md' -Destination "$stage/docs"
    Copy-Item -LiteralPath 'tests/lsp.mjs' -Destination "$stage/tests"
    Copy-Item -LiteralPath 'examples/components' -Destination "$stage/examples" -Recurse
    Copy-Item -LiteralPath 'examples/dsl/house.slopifc' -Destination "$stage/examples/dsl"
    Copy-Item -LiteralPath 'examples/scratch/alder' -Destination "$stage/examples/scratch" -Recurse
    $extension = 'editors/vscode'
    foreach ($name in @('src','scripts','syntaxes','test','integration','README.md','LICENSE','package.json','package-lock.json','tsconfig.json','language-configuration.json')) {
        Copy-Item -LiteralPath "$extension/$name" -Destination "$stage/$extension" -Recurse
    }
    $vsix = "$extension/dist/slopifc-$version-win32-x64.vsix"
    Copy-Item -LiteralPath $vsix -Destination "$stage/$vsix"
    Copy-Item -LiteralPath 'out/zig-sdk/slopifc_native.h','out/zig-sdk/slopifc_geometry.h',"$extension/scripts/slopifc-LICENSE","$extension/scripts/slopifc-THIRD_PARTY_NOTICES.md" -Destination "$stage/bin"
    $archive = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $vsix).Path)
    try {
        foreach ($file in @('slopifc.exe','slopifc-lsp.exe','slopifc-authoring.exe','slopifc_native.dll')) {
            Copy-Item -LiteralPath "zig-out/bin/$file" -Destination "$stage/bin"
            if ($file -eq 'slopifc.exe') { continue }
            $stream = $archive.GetEntry("extension/dist/$file").Open()
            try {
                if ((Get-FileHash -InputStream $stream).Hash -ne (Get-FileHash -LiteralPath "$stage/bin/$file").Hash) {
                    throw "Stale VSIX binary $file"
                }
            } finally { $stream.Dispose() }
        }
    } finally { $archive.Dispose() }
    Copy-Item -LiteralPath 'docs/windows-bundle.md' -Destination "$stage/README.md"
    Push-Location -LiteralPath $stage
    try {
        function Write-ExampleModel([string]$Source,[string]$Model,[string[]]$Options) {
            & '.\bin\slopifc-authoring.exe' build "examples/$Source.slopifc" @Options -o "models/$Model"
            if ($LASTEXITCODE -ne 0) { throw "Build failed for $Source" }
        }
        Write-ExampleModel 'scratch/alder/house' 'alder' @('--project','Alder Lane, plot 1')
        Write-ExampleModel 'components/materials/steel' 'steel'
        Write-ExampleModel 'components/envelope/building' 'studio-release' @('--identity','studio')
        Write-ExampleModel 'components/custom/frame' 'custom-verified'
        Write-ExampleModel 'components/materials/frame' 'materials-verified'
        Write-ExampleModel 'components/slanted' 'slanted'
        Write-ExampleModel 'components/bend' 'bend'
        Write-ExampleModel 'components/survey-frame' 'survey-frame'
    } finally { Pop-Location }
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stage,$zip)
    Get-FileHash -LiteralPath $zip
} finally { Pop-Location }
