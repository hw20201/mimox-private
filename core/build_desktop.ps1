# Builds build/core/mimox-core.exe (Windows desktop core, SPEC §6.2) and
# build/core/mimox-svc.exe (the TUN service, M5).
# The Windows CMake install step copies it next to mimox.exe.
$ErrorActionPreference = 'Stop'

$coreDir = $PSScriptRoot
$out = Join-Path $coreDir '../build/core/mimox-core.exe'
$tags = 'with_gvisor,no_tailscale,no_easytier,no_zerotier,no_fake_tcp'

Push-Location $coreDir
try {
    $mihomo = (go list -m -f '{{.Version}}' github.com/metacubex/mihomo)
    $pubspec = Join-Path $coreDir '../pubspec.yaml'
    $appVer = ((Select-String -Path $pubspec -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)').Matches[0].Groups[1].Value)
    $ld = "-s -w -buildid= -X github.com/metacubex/mihomo/constant.Version=$mihomo -X github.com/seweratian/mimox/core/svc.BuildVersion=$appVer"
    go build -tags $tags -trimpath -ldflags $ld -o $out ./cmd/mimox-core
    if ($LASTEXITCODE -ne 0) { throw 'go build failed' }
    Write-Host "built $out (mihomo $mihomo, app $appVer)"
    # The TUN service (M5): same engine, run by Windows as SYSTEM.
    $svc = Join-Path $coreDir '../build/core/mimox-svc.exe'
    go build -tags $tags -trimpath -ldflags $ld -o $svc ./cmd/mimox-svc
    if ($LASTEXITCODE -ne 0) { throw 'go build mimox-svc failed' }
    Write-Host "built $svc (build $appVer)"
}
finally {
    Pop-Location
}
