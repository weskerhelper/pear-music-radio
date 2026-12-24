$ErrorActionPreference = 'Stop'
$radio = (Resolve-Path (Join-Path $PSScriptRoot 'radio')).Path
$previousFlags = [Environment]::GetEnvironmentVariable('CARGO_ENCODED_RUSTFLAGS', 'Process')
$previousRustFlags = [Environment]::GetEnvironmentVariable('RUSTFLAGS', 'Process')
$profilePath = [Environment]::GetFolderPath('UserProfile')
$flags = @(
    "--remap-path-prefix=$radio=radio",
    "--remap-path-prefix=$profilePath=<user>"
)

try {
    # Compiler diagnostics may embed source paths, including dependency paths.
    # Apply this to every crate so a distributable DLL has no builder username.
    $env:CARGO_ENCODED_RUSTFLAGS = [string]::Join([char]31, $flags)
    Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue
    Push-Location $radio
    try {
        $compiler = & rustc +stable --version
        if ($compiler -notmatch '^rustc 1\.100\.1\b') {
            throw "The build requires rustc 1.100.1; installed stable is: $compiler"
        }
        cargo +stable build --release --locked
        if ($LASTEXITCODE -ne 0) { throw "Cargo build failed ($LASTEXITCODE)" }
    } finally {
        Pop-Location
    }
} finally {
    if ($null -eq $previousFlags) { Remove-Item Env:CARGO_ENCODED_RUSTFLAGS -ErrorAction SilentlyContinue }
    else { $env:CARGO_ENCODED_RUSTFLAGS = $previousFlags }
    if ($null -eq $previousRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue }
    else { $env:RUSTFLAGS = $previousRustFlags }
}
