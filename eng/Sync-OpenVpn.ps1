[CmdletBinding()]
param(
    [string]$CacheDir = (Join-Path $env:LOCALAPPDATA 'ShumeiVPN\build-cache\openvpn-2.7.5'),
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$manifestPath = Join-Path $PSScriptRoot 'openvpn-dependencies.json'
$manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json
$runtimeRoot = Join-Path $repoRoot ("runtime\openvpn\{0}" -f $manifest.openvpn.version)
$sourceRoot = Join-Path $repoRoot 'source'
$driverRoot = Join-Path $repoRoot 'drivers\amd64'
$licenseRoot = Join-Path $repoRoot 'licenses'

function Assert-ChildPath {
    param([string]$Parent, [string]$Child)
    $parentFull = [IO.Path]::GetFullPath($Parent).TrimEnd('\') + '\'
    $childFull = [IO.Path]::GetFullPath($Child).TrimEnd('\') + '\'
    if (-not $childFull.StartsWith($parentFull, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to modify a path outside the expected root: $Child"
    }
}

function Reset-Directory {
    param([string]$Parent, [string]$Path)
    Assert-ChildPath -Parent $Parent -Child $Path
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Recurse -Force
    }
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
}

function Test-Hash {
    param([string]$Path, [string]$Expected)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash
    return $actual.Equals($Expected, [StringComparison]::OrdinalIgnoreCase)
}

function Get-Artifact {
    param($Artifact)
    $path = Join-Path $CacheDir $Artifact.file
    if ($Force -or -not (Test-Hash -Path $path -Expected $Artifact.sha256)) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        Write-Host ("Downloading {0}" -f $Artifact.url) -ForegroundColor Cyan
        Invoke-WebRequest -UseBasicParsing -Uri $Artifact.url -OutFile $path
    }
    if (-not (Test-Hash -Path $path -Expected $Artifact.sha256)) {
        throw "SHA-256 verification failed: $($Artifact.file)"
    }
    return $path
}

function Expand-SourceArchive {
    param([string]$Archive, [string]$Destination)
    $scratch = Join-Path $CacheDir ("extract-" + [Guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Path $scratch -Force | Out-Null
        & tar.exe -xf $Archive -C $scratch
        if ($LASTEXITCODE -ne 0) { throw "Failed to extract $Archive" }
        $roots = @(Get-ChildItem -Force -LiteralPath $scratch)
        $copyRoot = if ($roots.Count -eq 1 -and $roots[0].PSIsContainer) { $roots[0].FullName } else { $scratch }
        Reset-Directory -Parent $sourceRoot -Path $Destination
        Get-ChildItem -Force -LiteralPath $copyRoot | Copy-Item -Destination $Destination -Recurse -Force
    }
    finally {
        if (Test-Path -LiteralPath $scratch) {
            Assert-ChildPath -Parent $CacheDir -Child $scratch
            Remove-Item -LiteralPath $scratch -Recurse -Force
        }
    }
}

function Checkout-GitSource {
    param([string]$Repository, [string]$Commit, [string]$Destination)
    Reset-Directory -Parent $sourceRoot -Path $Destination
    & git.exe -C $Destination init --quiet
    if ($LASTEXITCODE -ne 0) { throw "Failed to initialize source checkout: $Destination" }
    & git.exe -C $Destination remote add origin $Repository
    if ($LASTEXITCODE -ne 0) { throw "Failed to configure source repository: $Repository" }
    & git.exe -C $Destination fetch --quiet --depth 1 origin $Commit
    if ($LASTEXITCODE -ne 0) { throw "Failed to fetch source commit: $Commit" }
    & git.exe -C $Destination -c core.symlinks=false checkout --quiet --detach FETCH_HEAD
    if ($LASTEXITCODE -ne 0) { throw "Failed to check out source commit: $Commit" }
    $actualCommit = (& git.exe -C $Destination rev-parse HEAD).Trim()
    if (-not $actualCommit.Equals($Commit, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Unexpected source commit: $actualCommit"
    }
    $gitDir = Join-Path $Destination '.git'
    Assert-ChildPath -Parent $Destination -Child $gitDir
    Remove-Item -LiteralPath $gitDir -Recurse -Force
    Set-Content -LiteralPath (Join-Path $Destination 'SOURCE-COMMIT.txt') -Value $Commit -Encoding ASCII
}

New-Item -ItemType Directory -Path $CacheDir, $sourceRoot, $driverRoot, $licenseRoot -Force | Out-Null

$artifacts = @{}
foreach ($artifact in $manifest.artifacts) {
    $artifacts[$artifact.id] = Get-Artifact -Artifact $artifact
}

$msiSignature = Get-AuthenticodeSignature -FilePath $artifacts['openvpn-msi']
if ($msiSignature.Status -ne 'Valid' -or $msiSignature.SignerCertificate.Subject -notmatch 'OpenVPN Inc') {
    throw 'The official OpenVPN MSI does not have the expected valid OpenVPN Inc. signature.'
}

$msiExtractRoot = Join-Path $CacheDir 'msi-extracted'
$openVpnExtractRoot = Join-Path $msiExtractRoot 'OpenVPN'
if ($Force -or -not (Test-Path -LiteralPath (Join-Path $openVpnExtractRoot 'bin\openvpn.exe'))) {
    Reset-Directory -Parent $CacheDir -Path $msiExtractRoot
    $args = @('/a', ('"' + $artifacts['openvpn-msi'] + '"'), '/qn', ('TARGETDIR="' + $msiExtractRoot + '"'))
    $process = Start-Process msiexec.exe -ArgumentList $args -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "MSI administrative extraction failed: $($process.ExitCode)" }
}

Reset-Directory -Parent (Join-Path $repoRoot 'runtime\openvpn') -Path $runtimeRoot
foreach ($file in $manifest.runtime_files) {
    $source = Join-Path $openVpnExtractRoot $file.path
    if (-not (Test-Hash -Path $source -Expected $file.sha256)) {
        throw "Unexpected runtime file from official MSI: $($file.path)"
    }
    $target = Join-Path $runtimeRoot $file.path
    New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
    Copy-Item -LiteralPath $source -Destination $target -Force
}

Expand-SourceArchive -Archive $artifacts['openvpn-source'] -Destination (Join-Path $sourceRoot 'openvpn\openvpn-2.7.5')
$openVpnBuildArtifact = $manifest.artifacts | Where-Object { $_.id -eq 'openvpn-build-source' } | Select-Object -First 1
Checkout-GitSource -Repository $openVpnBuildArtifact.repository -Commit $openVpnBuildArtifact.commit -Destination (Join-Path $sourceRoot 'openvpn\openvpn-build-I001')
Expand-SourceArchive -Archive $artifacts['ovpn-dco-source'] -Destination (Join-Path $sourceRoot 'drivers\ovpn-dco-win-2.8.3')
Expand-SourceArchive -Archive $artifacts['tap-windows6-source'] -Destination (Join-Path $sourceRoot 'drivers\tap-windows6-9.27.0')
Expand-SourceArchive -Archive $artifacts['openssl-source'] -Destination (Join-Path $sourceRoot 'dependencies\openssl-3.6.3')
Expand-SourceArchive -Archive $artifacts['lzo-source'] -Destination (Join-Path $sourceRoot 'dependencies\lzo-2.10')
Expand-SourceArchive -Archive $artifacts['lz4-source'] -Destination (Join-Path $sourceRoot 'dependencies\lz4-1.10.0')
Expand-SourceArchive -Archive $artifacts['pkcs11-helper-source'] -Destination (Join-Path $sourceRoot 'dependencies\pkcs11-helper-1.31.0')

$archiveRoot = Join-Path $sourceRoot 'archives'
New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
foreach ($artifact in $manifest.artifacts | Where-Object { $_.kind -match 'source' }) {
    Copy-Item -LiteralPath $artifacts[$artifact.id] -Destination (Join-Path $archiveRoot $artifact.file) -Force
}

Copy-Item -LiteralPath $artifacts['ovpn-dco-driver'] -Destination (Join-Path $driverRoot 'ovpn-dco-amd64-2.8.3.msm') -Force
Copy-Item -LiteralPath $artifacts['tap-windows6-driver'] -Destination (Join-Path $driverRoot 'tap-windows-9.27.0-I0-amd64.msm') -Force
Copy-Item -LiteralPath (Join-Path $runtimeRoot 'license.txt') -Destination (Join-Path $licenseRoot 'OpenVPN-2.7.5-license.txt') -Force

$bundledLicenses = Join-Path $sourceRoot 'openvpn\openvpn-build-I001\windows-msi\doc\bundled-licenses.txt'
if (Test-Path -LiteralPath $bundledLicenses) {
    Copy-Item -LiteralPath $bundledLicenses -Destination (Join-Path $licenseRoot 'OpenVPN-2.7.5-third-party-notices.txt') -Force
}
Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $licenseRoot 'OpenVPN-2.7.5-source-metadata.json') -Force

$versionOutput = & (Join-Path $runtimeRoot 'bin\openvpn.exe') --version 2>&1 | Select-Object -First 1
if ($versionOutput -notmatch '^OpenVPN 2\.7\.5\b') { throw "Unexpected private runtime version: $versionOutput" }

Write-Host ''
Write-Host 'OpenVPN private runtime and corresponding source are ready.' -ForegroundColor Green
Write-Host "Runtime : $runtimeRoot"
Write-Host "Source  : $sourceRoot"
Write-Host "Drivers : $driverRoot"
Write-Host "License : $licenseRoot"
