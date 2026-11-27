# Builds libmimox_core.so for every Android ABI into android/app/src/main/jniLibs.
# Usage: pwsh core/build_android.ps1 [-Abis arm64-v8a,x86_64] [-NdkDir <path>]
param(
    [string[]]$Abis = @('arm64-v8a', 'armeabi-v7a', 'x86_64'),
    [string]$NdkDir = '',
    [int]$MinSdk = 26
)
$ErrorActionPreference = 'Stop'

if (-not $NdkDir) {
    $sdk = $env:ANDROID_HOME
    if (-not $sdk) { $sdk = $env:ANDROID_SDK_ROOT }
    if (-not $sdk) { throw 'Set ANDROID_HOME or pass -NdkDir' }
    $NdkDir = Get-ChildItem (Join-Path $sdk 'ndk') -Directory | Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
}
$bin = Join-Path $NdkDir 'toolchains/llvm/prebuilt/windows-x86_64/bin'
if (-not (Test-Path $bin)) { throw "NDK toolchain not found: $bin" }

$targets = @{
    'arm64-v8a'   = @{ GOARCH = 'arm64'; CC = "aarch64-linux-android$MinSdk-clang.cmd" }
    'armeabi-v7a' = @{ GOARCH = 'arm';   CC = "armv7a-linux-androideabi$MinSdk-clang.cmd"; GOARM = '7' }
    'x86_64'      = @{ GOARCH = 'amd64'; CC = "x86_64-linux-android$MinSdk-clang.cmd" }
}

$coreDir = $PSScriptRoot
$outRoot = Join-Path $coreDir '../android/app/src/main/jniLibs'
# cmfa: mihomo's mode for embedding in an Android app (no packages.xml reads,
# no /proc process lookup). Same tag Clash Meta for Android uses.
$tags = 'cmfa,with_gvisor,no_tailscale,no_easytier,no_zerotier,no_fake_tcp'

Push-Location $coreDir
try {
    $mihomo = (go list -m -f '{{.Version}}' github.com/metacubex/mihomo)
    $ld = "-s -w -buildid= -X github.com/metacubex/mihomo/constant.Version=$mihomo"
    foreach ($abi in $Abis) {
        $t = $targets[$abi]
        if (-not $t) { throw "Unknown ABI $abi" }
        $outDir = Join-Path $outRoot $abi
        New-Item -ItemType Directory -Force $outDir | Out-Null
        $env:CGO_ENABLED = '1'
        $env:GOOS = 'android'
        $env:GOARCH = $t.GOARCH
        $env:GOARM = $t.GOARM
        $env:CC = Join-Path $bin $t.CC
        Write-Host "==> $abi"
        go build -tags $tags -trimpath -buildmode=c-shared `
            -ldflags $ld `
            -o (Join-Path $outDir 'libmimox_core.so') ./android
        if ($LASTEXITCODE -ne 0) { throw "go build failed for $abi" }
        Remove-Item (Join-Path $outDir 'libmimox_core.h') -ErrorAction SilentlyContinue
    }
}
finally {
    Remove-Item Env:CGO_ENABLED, Env:GOOS, Env:GOARCH, Env:GOARM, Env:CC -ErrorAction SilentlyContinue
    Pop-Location
}
