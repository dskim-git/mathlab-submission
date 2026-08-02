@echo off
cd /d "%~dp0"

if not exist ".env.local" (
    powershell -NoProfile -Command ^
      "Add-Type -AssemblyName PresentationFramework; [System.Windows.MessageBox]::Show('.env.local 파일이 없습니다.','MathLab 실행 오류','OK','Error')"
    exit /b 1
)

if not exist "node_modules" (
    call npm install
    if errorlevel 1 (
        powershell -NoProfile -Command ^
          "Add-Type -AssemblyName PresentationFramework; [System.Windows.MessageBox]::Show('패키지 설치에 실패했습니다.','MathLab 실행 오류','OK','Error')"
        exit /b 1
    )
)

call npm run dev > "%TEMP%\mathlab-server.log" 2>&1