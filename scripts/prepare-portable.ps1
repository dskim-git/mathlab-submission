<#
  MathLab 휴대용 실행 패키지 준비 스크립트

  Next.js standalone 빌드 결과물과 실행에 필요한 자산을 모아
  프로젝트 루트의 portable\ 폴더에 자립형 패키지를 구성한다.
  심사용 PC에는 Node.js / VS Code / Python / Git 을 설치하지 않으므로,
  동봉한 runtime\node.exe 로만 구동할 수 있어야 한다.

  사전 조건:
    1) next.config.ts 에 output: "standalone" 설정
    2) npm run build 실행 완료 (.next\standalone\server.js 생성)
    3) 프로젝트 루트에 runtime\node.exe 배치 (Windows x64 Node.js 배포본)
    4) node scripts/make-icon.mjs          (app/icon.svg → scripts\MathLab.ico)
    5) scripts\build-launcher.ps1 실행     (아이콘 내장 진입점 exe 2개 생성)

  산출물 구조:
    portable\MathLab 실행.exe     ← 심사위원이 누르는 진입점 (아이콘 내장)
    portable\MathLab 종료.exe
    portable\scripts\*            ← 실제 실행 스크립트 + 예비 VBS 경로

  실행:
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\prepare-portable.ps1
#>

[CmdletBinding()]
param(
    # 산출물 폴더 이름 (프로젝트 루트 기준 상대 경로)
    [string] $OutputDir = "portable"
)

$ErrorActionPreference = "Stop"

# ─── 경로 계산 ─────────────────────────────────────────────────────────
$scriptDir   = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectRoot = Split-Path -Parent $scriptDir

$standaloneDir = Join-Path $projectRoot ".next\standalone"
$serverJs      = Join-Path $standaloneDir "server.js"
$staticDir     = Join-Path $projectRoot ".next\static"
$publicDir     = Join-Path $projectRoot "public"
$runtimeDir    = Join-Path $projectRoot "runtime"
$envLocal      = Join-Path $projectRoot ".env.local"
$portableDir   = Join-Path $projectRoot $OutputDir

# 최상위에 둘 진입점. 아이콘이 실행 파일 리소스에 박혀 있어
# USB 로 옮겨 드라이브 문자가 바뀌어도 아이콘이 항상 정상 표시된다.
# (.lnk 의 IconLocation 은 절대경로만 탐색기가 렌더링하므로 이동 시 깨진다.)
$entryFiles = @(
    "MathLab 실행.exe",
    "MathLab 종료.exe"
)

# 하위 폴더 구조를 그대로 유지해서 복사할 실행 스크립트들.
# 서로 같은 폴더에 있다고 가정하고 경로를 계산하므로 위치가 달라지면 실행이 깨진다.
# VBS 는 exe 가 백신 등에 막혔을 때 쓰는 예비 실행 경로로 함께 넣는다.
$nestedFiles = @(
    "scripts\MathLab 실행.vbs",
    "scripts\MathLab 종료.vbs",
    "scripts\MathLab-Launcher.ps1",
    "scripts\start-mathlab-portable.bat",
    "scripts\stop-mathlab-portable.bat",
    "scripts\MathLab.ico"
)

$warnings = New-Object System.Collections.Generic.List[string]

function Write-Step {
    param([string] $Message)
    Write-Host "  -> $Message"
}

function Copy-Tree {
    <#
      폴더 내용을 통째로 복사한다. 실패하면 어떤 경로에서 무엇이 실패했는지
      분명히 드러나는 메시지와 함께 중단한다.
    #>
    param(
        [string] $Source,
        [string] $Destination,
        [string] $Label
    )

    if (-not (Test-Path -LiteralPath $Source)) {
        throw "$Label 복사 실패 - 원본 경로가 없습니다: $Source"
    }

    try {
        if (-not (Test-Path -LiteralPath $Destination)) {
            New-Item -ItemType Directory -Path $Destination -Force | Out-Null
        }
        Copy-Item -LiteralPath $Source -Destination $Destination -Recurse -Force -Container
    }
    catch {
        throw "$Label 복사 실패 - $Source -> $Destination : $($_.Exception.Message)"
    }
}

function Copy-Contents {
    <#
      Source 폴더의 '내용물'을 Destination 폴더 아래로 복사한다.
      (Source 폴더 자체를 한 단계 더 만들지 않는다.)
    #>
    param(
        [string] $Source,
        [string] $Destination,
        [string] $Label
    )

    if (-not (Test-Path -LiteralPath $Source)) {
        throw "$Label 복사 실패 - 원본 경로가 없습니다: $Source"
    }

    try {
        if (-not (Test-Path -LiteralPath $Destination)) {
            New-Item -ItemType Directory -Path $Destination -Force | Out-Null
        }
        Get-ChildItem -LiteralPath $Source -Force | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination $Destination -Recurse -Force
        }
    }
    catch {
        throw "$Label 복사 실패 - $Source -> $Destination : $($_.Exception.Message)"
    }
}

# ─── 0. 사전 조건 확인 ─────────────────────────────────────────────────
Write-Host ""
Write-Host "MathLab 휴대용 패키지 준비"
Write-Host "프로젝트: $projectRoot"
Write-Host ""

if (-not (Test-Path -LiteralPath $serverJs)) {
    throw @"
standalone 빌드 결과가 없습니다: $serverJs

다음을 먼저 확인하세요.
  1) next.config.ts 에 output: "standalone" 이 설정되어 있는지
  2) npm run build 를 실행했는지
"@
}

# ─── 1. portable 폴더 초기화 ───────────────────────────────────────────
Write-Host "[1/8] portable 폴더 초기화"
if (Test-Path -LiteralPath $portableDir) {
    try {
        Remove-Item -LiteralPath $portableDir -Recurse -Force
        Write-Step "기존 폴더 삭제: $portableDir"
    }
    catch {
        throw "기존 portable 폴더를 삭제하지 못했습니다: $portableDir : $($_.Exception.Message)
실행 중인 MathLab 서버가 있다면 'MathLab 종료' 를 먼저 실행하세요."
    }
}
New-Item -ItemType Directory -Path $portableDir -Force | Out-Null
Write-Step "새 폴더 생성: $portableDir"

# ─── 2. standalone 본체 ────────────────────────────────────────────────
Write-Host "[2/8] standalone 서버 복사"
Copy-Contents -Source $standaloneDir -Destination $portableDir -Label "standalone"
Write-Step "server.js + node_modules + .next"

# ─── 3. public ─────────────────────────────────────────────────────────
Write-Host "[3/8] public 자산 복사"
if (Test-Path -LiteralPath $publicDir) {
    Copy-Tree -Source $publicDir -Destination $portableDir -Label "public"
    Write-Step "public\"
}
else {
    Write-Step "public 폴더가 없어 건너뜁니다."
}

# ─── 4. .next\static ───────────────────────────────────────────────────
# standalone 은 static 을 자동 복사하지 않는다. 없으면 CSS/JS 가 전부 404 난다.
Write-Host "[4/8] .next\static 복사"
$portableNextDir = Join-Path $portableDir ".next"
Copy-Tree -Source $staticDir -Destination $portableNextDir -Label ".next\static"
Write-Step ".next\static\"

# ─── 5. runtime (동봉 Node.js) ─────────────────────────────────────────
Write-Host "[5/8] runtime (동봉 Node.js) 복사"
if (Test-Path -LiteralPath $runtimeDir) {
    Copy-Tree -Source $runtimeDir -Destination $portableDir -Label "runtime"

    $portableNode = Join-Path $portableDir "runtime\node.exe"
    if (Test-Path -LiteralPath $portableNode) {
        Write-Step "runtime\node.exe 확인됨"
    }
    else {
        $warnings.Add("runtime 폴더는 복사됐지만 runtime\node.exe 가 없습니다. Node.js Windows x64 바이너리를 넣어야 실행됩니다.")
        Write-Step "[경고] runtime\node.exe 없음"
    }
}
else {
    $warnings.Add("runtime 폴더가 없습니다. 프로젝트 루트에 runtime\node.exe 를 배치한 뒤 이 스크립트를 다시 실행하세요.")
    Write-Step "[경고] runtime 폴더 없음 - 건너뜁니다."
}

# ─── 6. .env.local ─────────────────────────────────────────────────────
# 비밀값이므로 내용은 절대 출력하지 않는다. 존재 여부와 복사 결과만 보고한다.
Write-Host "[6/8] .env.local 복사"
if (Test-Path -LiteralPath $envLocal) {
    try {
        Copy-Item -LiteralPath $envLocal -Destination (Join-Path $portableDir ".env.local") -Force
        Write-Step ".env.local 복사 완료 (내용은 출력하지 않음)"
    }
    catch {
        throw ".env.local 복사 실패 - $envLocal : $($_.Exception.Message)"
    }
}
else {
    $warnings.Add(".env.local 이 없습니다. Supabase 연결과 AI 세특 기능이 동작하지 않습니다.")
    Write-Step "[경고] .env.local 없음"
}

# ─── 7. 실행 파일 ──────────────────────────────────────────────────────
Write-Host "[7/8] 실행 스크립트 복사"
foreach ($file in $nestedFiles) {
    $source = Join-Path $projectRoot $file
    if (-not (Test-Path -LiteralPath $source)) {
        throw "실행 파일 복사 실패 - 원본이 없습니다: $source"
    }

    $target    = Join-Path $portableDir $file
    $targetDir = Split-Path -Parent $target

    try {
        if (-not (Test-Path -LiteralPath $targetDir)) {
            New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
        }
        Copy-Item -LiteralPath $source -Destination $target -Force
        Write-Step $file
    }
    catch {
        throw "실행 파일 복사 실패 - $source -> $target : $($_.Exception.Message)"
    }
}

# ─── 8. 최상위 진입점 실행 파일 ────────────────────────────────────────
# 아이콘이 실행 파일 안에 들어 있어 경로·드라이브와 무관하게 항상 표시된다.
Write-Host "[8/8] 진입점 실행 파일 복사"

foreach ($file in $entryFiles) {
    $source = Join-Path $projectRoot "scripts\$file"

    if (-not (Test-Path -LiteralPath $source)) {
        throw @"
진입점 실행 파일이 없습니다: $source

먼저 아래를 순서대로 실행하세요.
  node scripts/make-icon.mjs
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-launcher.ps1
"@
    }

    try {
        Copy-Item -LiteralPath $source -Destination (Join-Path $portableDir $file) -Force
        Write-Step $file
    }
    catch {
        throw "진입점 복사 실패 - $source : $($_.Exception.Message)"
    }
}

# 아이콘 원본이 exe 보다 새로우면 빌드를 다시 해야 아이콘이 반영된다.
$icoSource = Join-Path $projectRoot "scripts\MathLab.ico"
$exeSource = Join-Path $projectRoot "scripts\MathLab 실행.exe"
if ((Test-Path -LiteralPath $icoSource) -and (Test-Path -LiteralPath $exeSource)) {
    if ((Get-Item -LiteralPath $icoSource).LastWriteTime -gt (Get-Item -LiteralPath $exeSource).LastWriteTime) {
        $warnings.Add("MathLab.ico 가 실행 파일보다 최신입니다. 'scripts\build-launcher.ps1' 을 다시 실행해 아이콘을 반영하세요.")
    }
}

# 탐색기는 아이콘을 경로 단위로 캐시한다. 같은 경로에 파일을 다시 만들면
# 낡은 아이콘이 그대로 보일 수 있어 캐시를 갱신해 준다.
# (심사용 PC 처럼 새 경로로 복사한 경우에는 애초에 캐시가 없어 문제되지 않는다.)
try {
    & ie4uinit.exe -show
    Write-Step "탐색기 아이콘 캐시 갱신"
}
catch {
    $warnings.Add("아이콘 캐시를 갱신하지 못했습니다. 아이콘이 그대로면 폴더를 닫고 다시 열어 주세요.")
}

# ─── 결과 요약 ─────────────────────────────────────────────────────────
$sizeBytes = (Get-ChildItem -LiteralPath $portableDir -Recurse -Force -File |
              Measure-Object -Property Length -Sum).Sum
$sizeMb = [math]::Round($sizeBytes / 1MB, 1)

Write-Host ""
Write-Host "완료: $portableDir ($sizeMb MB)"

if ($warnings.Count -gt 0) {
    Write-Host ""
    Write-Host "확인이 필요한 항목:"
    foreach ($w in $warnings) {
        Write-Host "  [!] $w"
    }
    Write-Host ""
    Write-Host "위 항목을 해결하기 전에는 'MathLab 실행.vbs' 가 정상 동작하지 않습니다."
}
else {
    Write-Host ""
    Write-Host "portable 폴더를 통째로 복사해 'MathLab 실행' 을 더블클릭하면 됩니다."
}

Write-Host ""
