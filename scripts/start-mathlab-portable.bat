@echo off
chcp 65001 > nul
setlocal

rem ============================================================
rem  MathLab 휴대용 서버 실행
rem
rem  이 파일은 portable\scripts\ 안에 있고, 서버 자산은 한 단계 위에 있다.
rem  시스템에 설치된 Node.js / npm 을 일절 사용하지 않고,
rem  portable\runtime\node.exe 로만 server.js 를 구동한다.
rem
rem  보통은 'MathLab 실행.lnk' → MathLab 실행.vbs → MathLab-Launcher.ps1
rem  경로로 이 파일이 창 없이 호출된다.
rem  직접 실행하면 오류 메시지를 창에서 바로 확인할 수 있다.
rem ============================================================

rem 자신의 위치를 기준으로 한 단계 위(portable 루트)로 이동한다.
rem 바로가기로 실행하거나 드라이브 문자가 달라져도 안전하다.
cd /d "%~dp0.."
set "BASE=%CD%"

set "LOG=%BASE%\mathlab-server.log"
set "NODE_EXE=%BASE%\runtime\node.exe"
set "SERVER_JS=%BASE%\server.js"
set "ENV_FILE=%BASE%\.env.local"

rem ─── 사전 점검 ───────────────────────────────────────────────
if not exist "%NODE_EXE%" (
    call :fail "runtime\node.exe 가 없습니다." "Node.js Windows x64 바이너리를 portable\runtime\node.exe 로 넣어 주세요."
    exit /b 1
)

if not exist "%SERVER_JS%" (
    call :fail "server.js 가 없습니다." "개발 PC에서 npm run build 후 scripts\prepare-portable.ps1 을 실행해 패키지를 다시 만들어 주세요."
    exit /b 1
)

if not exist "%ENV_FILE%" (
    call :fail ".env.local 이 없습니다." "Supabase 및 AI 기능에 필요한 환경변수 파일이 빠졌습니다."
    exit /b 1
)

rem ─── 실행 환경 ───────────────────────────────────────────────
rem 외부에서 접근할 수 없도록 루프백 주소에만 바인딩한다.
set "HOSTNAME=127.0.0.1"
set "PORT=3000"
set "NODE_ENV=production"

rem 이전 로그를 남겨두면 원인 파악이 어려우므로 실행마다 새로 쓴다.
> "%LOG%" echo [MathLab] 서버 시작 %DATE% %TIME%
>> "%LOG%" echo [MathLab] http://127.0.0.1:3000
>> "%LOG%" echo ----------------------------------------

rem 동봉 Node.js 로 standalone 서버 실행 (npm 을 거치지 않는다)
"%NODE_EXE%" "%SERVER_JS%" >> "%LOG%" 2>&1
set "EXIT_CODE=%ERRORLEVEL%"

>> "%LOG%" echo ----------------------------------------
>> "%LOG%" echo [MathLab] 서버 종료 (코드 %EXIT_CODE%) %DATE% %TIME%

endlocal & exit /b %EXIT_CODE%

rem ─── 오류 처리 ───────────────────────────────────────────────
rem 창 없이 실행되는 경우가 많으므로 로그에 기록하고,
rem 직접 실행한 경우에는 화면에도 같은 내용을 보여 준다.
:fail
> "%LOG%" echo [MathLab 실행 오류] %~1
>> "%LOG%" echo %~2
>> "%LOG%" echo.
>> "%LOG%" echo 실행 폴더: %BASE%
echo.
echo [MathLab 실행 오류] %~1
echo %~2
echo.
echo 로그 파일: %LOG%
echo.
goto :eof
