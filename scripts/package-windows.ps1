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
    $directories = @('bin','docs','tests','editors/vscode/dist')
    foreach ($folder in $directories) {
        New-Item -ItemType Directory -Path (Join-Path $stage $folder) | Out-Null
    }
    Copy-Item -LiteralPath 'LICENSE','build.zig','zig','lib' -Destination $stage -Recurse
    Copy-Item -LiteralPath 'docs/api-reference.md','docs/language-reference.md','docs/editor-tooling.md','docs/schedules.md','docs/options.md' -Destination "$stage/docs"
    Copy-Item -LiteralPath 'tests/lsp.mjs','tests/alder.mjs','tests/identity.mjs','tests/compare.mjs','tests/options.mjs','tests/schedules.py','tests/models.mjs','tests/information.py' -Destination "$stage/tests"
    # The native tests and the report examples read these sources from disk.
    Copy-Item -LiteralPath 'tests/solids','tests/models' -Destination "$stage/tests" -Recurse
    Copy-Item -LiteralPath 'examples' -Destination $stage -Recurse
    $extension = 'editors/vscode'
    foreach ($name in @('src','scripts','syntaxes','test','integration','README.md','LICENSE','package.json','package-lock.json','tsconfig.json','language-configuration.json')) {
        Copy-Item -LiteralPath "$extension/$name" -Destination "$stage/$extension" -Recurse
    }
    $vsix = "$extension/dist/slopifc-$version-win32-x64.vsix"
    Copy-Item -LiteralPath $vsix -Destination "$stage/$vsix"
    Copy-Item -LiteralPath 'out/zig-sdk/slopifc_native.h','out/zig-sdk/slopifc_geometry.h',"$extension/scripts/slopifc-LICENSE","$extension/scripts/slopifc-THIRD_PARTY_NOTICES.md" -Destination "$stage/bin"
    $archive = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $vsix).Path)
    try {
        foreach ($file in @('slopifc-tools.exe','slopifc-lsp.exe','slopifc-authoring.exe','slopifc_native.dll')) {
            Copy-Item -LiteralPath "zig-out/bin/$file" -Destination "$stage/bin"
            if ($file -eq 'slopifc-tools.exe') { continue }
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
        Write-ExampleModel 'alder/house' 'alder' @('--project','Alder Lane, plot 1')
        Write-ExampleModel 'stairs' 'stairs'
        Write-ExampleModel 'roofs' 'roofs'
        Write-ExampleModel 'components/studio' 'studio' @('--identity','studio')
        foreach ($example in @('brace','bend','survey','windows','bolts','orders','quantities','stock')) {
            Write-ExampleModel "components/$example" $example
        }
    } finally { Pop-Location }
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stage,$zip)
    Get-FileHash -LiteralPath $zip
} finally { Pop-Location }
