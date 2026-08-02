@echo off
chcp 65001 > nul
title MathLab 실행

cd /d "%~dp0"

echo ========================================
echo MathLab 로컬 실행을 시작합니다.
echo ========================================
echo.

if not exist ".env.local" (
    echo [오류] .env.local 파일이 없습니다.
    echo 보안상 환경변수 파일이 포함되지 않은 경우,
    echo 배포 주소에서 기능을 확인해 주세요.
    echo.
    pause
    exit /b 1
)

if not exist "node_modules" (
    echo 필요한 패키지를 처음 설치합니다.
    echo 인터넷 연결 상태에 따라 시간이 걸릴 수 있습니다.
    echo.
    call npm install
    if errorlevel 1 (
        echo.
        echo [오류] 패키지 설치에 실패했습니다.
        pause
        exit /b 1
    )
)

echo 개발 서버를 실행합니다.
echo 브라우저에서 http://localhost:3000 으로 접속하세요.
echo 종료하려면 이 창에서 Ctrl+C를 누르세요.
echo.

call npm run dev

pause