# Builds the Xray plugin (SPEC §6.4) from the version pinned in go.mod.
#   Android: android/app/src/main/jniLibs/<abi>/libxray.so (an executable;
#            started from nativeLibraryDir by the core)
#   Windows: build/core/xray.exe (installed next to mimox-core.exe)
# Usage: pwsh plugins/xray/build.ps1 [-Android] [-Windows] [-Abis arm64-v8a,x86_64] [-NdkDir <path>]
param(
    [switch]$Android,
    [switch]$Windows,
    [string[]]$Abis = @('arm64-v8a', 'armeabi-v7a', 'x86_64'),
    [string]$NdkDir = '',
    [int]$MinSdk = 26
)
$ErrorActionPreference = 'Stop'
if (-not $Android -and -not $Windows) { $Android = $true; $Windows = $true }

$dir = $PSScriptRoot
$root = Join-Path $dir '../..'
$pkg = 'github.com/xtls/xray-core/main'
$ld = '-s -w -buildid='

Push-Location $dir
try {
    $ver = (go list -m -f '{{.Version}}' github.com/xtls/xray-core)
    if ($Windows) {
        $out = Join-Path $root 'build/core/xray.exe'
        $env:CGO_ENABLED = '0'
        go build -trimpath -ldflags $ld -o $out $pkg
        if ($LASTEXITCODE -ne 0) { throw 'go build failed (windows)' }
        Write-Host "built $out (xray-core $ver)"
    }
    if ($Android) {
        if (-not $NdkDir) {
            $sdk = $env:ANDROID_HOME
            if (-not $sdk) { $sdk = $env:ANDROID_SDK_ROOT }
            if (-not $sdk) { throw 'Set ANDROID_HOME or pass -NdkDir' }
            $NdkDir = Get-ChildItem (Join-Path $sdk 'ndk') -Directory | Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
        }
        $bin = Join-Path $NdkDir 'toolchains/llvm/prebuilt/windows-x86_64/bin'
        if (-not (Test-Path $bin)) { throw "NDK toolchain not found: $bin" }
        # cgo + GOOS=android so name resolution goes through bionic (netd),
        # the same as the core library.
        $targets = @{
            'arm64-v8a'   = @{ GOARCH = 'arm64'; CC = "aarch64-linux-android$MinSdk-clang.cmd" }
            'armeabi-v7a' = @{ GOARCH = 'arm';   CC = "armv7a-linux-androideabi$MinSdk-clang.cmd"; GOARM = '7' }
            'x86_64'      = @{ GOARCH = 'amd64'; CC = "x86_64-linux-android$MinSdk-clang.cmd" }
        }
        foreach ($abi in $Abis) {
            $t = $targets[$abi]
            if (-not $t) { throw "Unknown ABI $abi" }
            $outDir = Join-Path $root "android/app/src/main/jniLibs/$abi"
            New-Item -ItemType Directory -Force $outDir | Out-Null
            $env:CGO_ENABLED = '1'
            $env:GOOS = 'android'
            $env:GOARCH = $t.GOARCH
            $env:GOARM = $t.GOARM
            $env:CC = Join-Path $bin $t.CC
            Write-Host "==> $abi"
            go build -trimpath -ldflags $ld -o (Join-Path $outDir 'libxray.so') $pkg
            if ($LASTEXITCODE -ne 0) { throw "go build failed for $abi" }
        }
        Write-Host "built libxray.so for $($Abis -join ', ') (xray-core $ver)"
    }
}
finally {
    Remove-Item Env:CGO_ENABLED, Env:GOOS, Env:GOARCH, Env:GOARM, Env:CC -ErrorAction SilentlyContinue
    Pop-Location
}
