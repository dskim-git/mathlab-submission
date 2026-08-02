<#
  MathLab 실행 런처 (로딩 창)

  'MathLab 실행.vbs' 가 이 스크립트를 콘솔 창 없이 호출한다.
  Windows Forms 로 작은 로딩 창을 띄우고, 진행 상태를 보여주면서
  start-mathlab-portable.bat 이 올린 서버가 응답할 때까지 기다린 뒤
  기본 브라우저를 연다.

  실행 구조는 기존과 동일하다.
    - 서버는 start-mathlab-portable.bat 이 portable\runtime\node.exe 로 구동
    - 시스템 Node.js / npm 은 사용하지 않는다
    - 이 스크립트는 UI 와 대기만 담당한다

  종료 코드:
    0 = 정상 (브라우저 열기 완료)
    1 = 실패 (사용자에게 이미 오류 창을 보여준 상태)
#>

[CmdletBinding()]
param(
    # 서버 준비를 기다리는 최대 시간(초)
    [int] $MaxWaitSeconds = 60
)

Set-StrictMode -Off
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ─── 경로 ──────────────────────────────────────────────────────────────
# 이 스크립트는 portable\scripts\ 안에 있으므로 기준 폴더는 그 부모다.
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$baseDir   = Split-Path -Parent $scriptDir

$batPath    = Join-Path $scriptDir "start-mathlab-portable.bat"
$logPath    = Join-Path $baseDir "mathlab-server.log"
$nodePath   = Join-Path $baseDir "runtime\node.exe"
$serverPath = Join-Path $baseDir "server.js"
$envPath    = Join-Path $baseDir ".env.local"

$probeHost  = "127.0.0.1"
$probePort  = 3000
$probeUrl   = "http://127.0.0.1:3000/"
$browserUrl = "http://localhost:3000/"

# ─── 로딩 창 구성 ──────────────────────────────────────────────────────
$form = New-Object System.Windows.Forms.Form
$form.Text            = "MathLab 실행"
$form.ClientSize      = New-Object System.Drawing.Size(420, 150)
$form.StartPosition   = "CenterScreen"
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox     = $false
$form.MinimizeBox     = $false
# 닫기 버튼 자체를 없앤다. 서버는 별도 프로세스이므로 창을 닫아도
# 서버 실행에는 영향이 없지만, 대기 중 혼동을 막기 위해 비활성화한다.
$form.ControlBox      = $false
$form.TopMost         = $true
$form.ShowInTaskbar   = $true
$form.BackColor       = [System.Drawing.Color]::White

$titleFont  = New-Object System.Drawing.Font("맑은 고딕", 11, [System.Drawing.FontStyle]::Bold)
$bodyFont   = New-Object System.Drawing.Font("맑은 고딕", 9.5)
$statusFont = New-Object System.Drawing.Font("맑은 고딕", 8.5)

$titleLabel = New-Object System.Windows.Forms.Label
$titleLabel.Text     = "MathLab을 시작하고 있습니다."
$titleLabel.Font     = $titleFont
$titleLabel.Location = New-Object System.Drawing.Point(22, 18)
$titleLabel.Size     = New-Object System.Drawing.Size(376, 24)
$form.Controls.Add($titleLabel)

$subLabel = New-Object System.Windows.Forms.Label
$subLabel.Text     = "잠시만 기다려 주세요."
$subLabel.Font     = $bodyFont
$subLabel.ForeColor = [System.Drawing.Color]::FromArgb(70, 70, 70)
$subLabel.Location = New-Object System.Drawing.Point(22, 44)
$subLabel.Size    = New-Object System.Drawing.Size(376, 22)
$form.Controls.Add($subLabel)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Style                 = [System.Windows.Forms.ProgressBarStyle]::Marquee
$bar.MarqueeAnimationSpeed = 30
$bar.Location              = New-Object System.Drawing.Point(22, 76)
$bar.Size                  = New-Object System.Drawing.Size(376, 18)
$form.Controls.Add($bar)

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Text      = ""
$statusLabel.Font      = $statusFont
$statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(110, 110, 110)
$statusLabel.Location  = New-Object System.Drawing.Point(22, 102)
$statusLabel.Size      = New-Object System.Drawing.Size(376, 20)
$form.Controls.Add($statusLabel)

# ─── 보조 함수 ─────────────────────────────────────────────────────────

function Update-Status {
    <# 상태 문구를 바꾸고 화면을 즉시 다시 그린다. #>
    param([string] $Text)

    $statusLabel.Text = $Text
    $statusLabel.Refresh()
    [System.Windows.Forms.Application]::DoEvents()
}

function Wait-Responsive {
    <#
      지정한 시간만큼 기다리되 메시지 펌프를 계속 돌린다.
      이렇게 하지 않으면 진행바 애니메이션이 멈춰 창이 응답 없는 것처럼 보인다.
    #>
    param([int] $Milliseconds)

    $slices = [math]::Max(1, [int]($Milliseconds / 100))
    for ($i = 0; $i -lt $slices; $i++) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 100
    }
}

function Test-PortOpen {
    <#
      포트가 열렸는지 빠르게 확인한다. 서버가 아직 안 떴을 때
      HTTP 요청 타임아웃(1.5초)만큼 UI 가 멈추는 것을 피하기 위한 선검사.
    #>
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($probeHost, $probePort, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne(300, $false)) {
            return $false
        }
        $client.EndConnect($async)
        return $true
    }
    catch {
        return $false
    }
    finally {
        $client.Close()
    }
}

function Test-ServerReady {
    <#
      서버가 실제로 HTTP 응답을 주는지 확인한다.
      404 나 500 이라도 응답이 왔다면 서버는 뜬 것으로 본다.
    #>
    if (-not (Test-PortOpen)) {
        return $false
    }

    try {
        $request = [System.Net.HttpWebRequest]::Create($probeUrl)
        $request.Method            = "GET"
        $request.Timeout           = 1500
        $request.ReadWriteTimeout  = 1500
        $request.AllowAutoRedirect = $false
        $response = $request.GetResponse()
        $response.Close()
        return $true
    }
    catch [System.Net.WebException] {
        # 응답 객체가 있으면 서버가 답을 한 것이다.
        if ($null -ne $_.Exception.Response) {
            return $true
        }
        return $false
    }
    catch {
        return $false
    }
}

function Close-Window {
    <# 로딩 창을 확실히 닫고 화면에서 지운다. #>
    if ($null -ne $form -and -not $form.IsDisposed) {
        $bar.MarqueeAnimationSpeed = 0
        $form.Close()
        $form.Dispose()
    }
    [System.Windows.Forms.Application]::DoEvents()
}

function Exit-WithError {
    <# 로딩 창을 닫고 오류를 안내한 뒤 종료한다. 로그 위치를 반드시 알려 준다. #>
    param(
        [string] $Message,
        [string] $Detail = ""
    )

    Close-Window

    $text = $Message
    if ($Detail -ne "") {
        $text = $text + [Environment]::NewLine + [Environment]::NewLine + $Detail
    }
    $text = $text + [Environment]::NewLine + [Environment]::NewLine +
            "mathlab-server.log 파일을 확인해 주세요." + [Environment]::NewLine +
            [Environment]::NewLine + $logPath

    if (-not (Test-Path -LiteralPath $logPath)) {
        $text = $text + [Environment]::NewLine + "(아직 로그 파일이 생성되지 않았습니다.)"
    }

    [System.Windows.Forms.MessageBox]::Show(
        $text,
        "MathLab 실행 오류",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null

    exit 1
}

function Open-Browser {
    <# 기본 브라우저로 접속한다. #>
    $shell = New-Object -ComObject WScript.Shell
    $shell.Run($browserUrl, 1, $false) | Out-Null
}

# ─── 실행 흐름 ─────────────────────────────────────────────────────────
$form.Show()
$form.Activate()
[System.Windows.Forms.Application]::DoEvents()

# 1) 이미 실행 중이면 중복 실행하지 않고 브라우저만 연다.
Update-Status "실행 중인 서버를 확인하는 중..."

if (Test-ServerReady) {
    Update-Status "이미 실행 중입니다. 브라우저를 여는 중..."
    Wait-Responsive 900
    Open-Browser
    Close-Window
    exit 0
}

# 2) 실행에 필요한 파일 확인
Update-Status "실행 파일을 확인하는 중..."
Wait-Responsive 300

if (-not (Test-Path -LiteralPath $batPath)) {
    Exit-WithError "scripts\start-mathlab-portable.bat 을 찾을 수 없습니다." `
                   "portable 폴더 전체를 복사했는지 확인해 주세요."
}

if (-not (Test-Path -LiteralPath $nodePath)) {
    Exit-WithError "동봉된 Node.js(runtime\node.exe)를 찾을 수 없습니다." `
                   ("다음 위치에 파일이 있어야 합니다." + [Environment]::NewLine + $nodePath)
}

if (-not (Test-Path -LiteralPath $serverPath)) {
    Exit-WithError "server.js 를 찾을 수 없습니다." `
                   "개발 PC에서 빌드와 패키지 준비를 다시 실행해 주세요."
}

if (-not (Test-Path -LiteralPath $envPath)) {
    Exit-WithError ".env.local 파일이 없습니다." `
                   "Supabase 연결과 AI 기능에 필요한 환경변수 파일이 빠졌습니다."
}

# 3) 서버를 창 없이 실행
#    WScript.Shell 로 띄우면 검은 콘솔 창이 전혀 나타나지 않는다.
Update-Status "MathLab 서버를 시작하는 중..."

try {
    $shell = New-Object -ComObject WScript.Shell
    $shell.CurrentDirectory = $baseDir
    $shell.Run(('"' + $batPath + '"'), 0, $false) | Out-Null
}
catch {
    Exit-WithError "MathLab 서버를 실행하지 못했습니다." $_.Exception.Message
}

# 4) 서버가 응답할 때까지 대기
$deadline = (Get-Date).AddSeconds($MaxWaitSeconds)
$ready = $false

while ((Get-Date) -lt $deadline) {
    $remaining = [int]([math]::Ceiling(($deadline - (Get-Date)).TotalSeconds))
    Update-Status ("서버 응답을 기다리는 중... (최대 " + $remaining + "초)")

    if (Test-ServerReady) {
        $ready = $true
        break
    }

    Wait-Responsive 500
}

# 5) 결과 처리
if (-not $ready) {
    Exit-WithError ("MathLab 서버를 " + $MaxWaitSeconds + "초 안에 시작하지 못했습니다.")
}

Update-Status "브라우저를 여는 중..."
Wait-Responsive 400

Open-Browser
Close-Window

exit 0
