<#
  MathLab 진입점 실행 파일 빌드.

  Windows 에 기본 포함된 .NET Framework 컴파일러(csc.exe)로
  아이콘을 리소스에 박은 실행 파일 두 개를 만든다.
  별도 SDK 나 빌드 도구 설치가 필요 없다.

    scripts\MathLab 실행.exe   <- MathLabLauncher.cs
    scripts\MathLab 종료.exe   <- MathLabStopper.cs

  아이콘은 /win32icon 으로 파일 내부에 들어가므로,
  USB 로 옮겨 드라이브 문자가 바뀌어도 항상 정상 표시된다.
  (.lnk 의 IconLocation 은 절대경로만 렌더링되어 이동 시 깨진다.)

  실행:
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-launcher.ps1
#>

[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$iconPath  = Join-Path $scriptDir "MathLab.ico"

# ─── 컴파일러 찾기 ─────────────────────────────────────────────────────
$cscCandidates = @(
    "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe",
    "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe"
)
$csc = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

if (-not $csc) {
    throw @"
C# 컴파일러(csc.exe)를 찾을 수 없습니다.

.NET Framework 4.x 가 설치된 Windows 에서 실행해야 합니다.
확인한 경로:
$($cscCandidates -join "`n")
"@
}

if (-not (Test-Path -LiteralPath $iconPath)) {
    throw "아이콘이 없습니다: $iconPath`n먼저 'node scripts/make-icon.mjs' 를 실행하세요."
}

Write-Host ""
Write-Host "MathLab 진입점 빌드"
Write-Host "컴파일러: $csc"
Write-Host "아이콘  : $iconPath"
Write-Host ""

# ─── 빌드 대상 ─────────────────────────────────────────────────────────
$targets = @(
    @{ Source = "MathLabLauncher.cs"; Output = "MathLab 실행.exe" },
    @{ Source = "MathLabStopper.cs";  Output = "MathLab 종료.exe" }
)

foreach ($t in $targets) {
    $source = Join-Path $scriptDir $t.Source
    $output = Join-Path $scriptDir $t.Output

    if (-not (Test-Path -LiteralPath $source)) {
        throw "소스 파일이 없습니다: $source"
    }

    # /target:winexe 로 만들어야 콘솔 창이 뜨지 않는다.
    $args = @(
        "/nologo",
        "/target:winexe",
        "/optimize+",
        "/platform:anycpu",
        "/win32icon:$iconPath",
        "/reference:System.dll",
        "/reference:System.Windows.Forms.dll",
        "/out:$output",
        $source
    )

    $result = & $csc @args 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "빌드 실패 - $($t.Source)`n$($result -join "`n")"
    }

    if (-not (Test-Path -LiteralPath $output)) {
        throw "빌드 실패 - 결과 파일이 없습니다: $output"
    }

    $size = (Get-Item -LiteralPath $output).Length
    Write-Host ("  -> {0}  ({1:N0} bytes)" -f $t.Output, $size)
}

Write-Host ""
Write-Host "완료. 이어서 scripts\prepare-portable.ps1 을 실행하면 패키지에 반영됩니다."
Write-Host ""
