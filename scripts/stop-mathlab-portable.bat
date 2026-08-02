@echo off
chcp 65001 > nul
setlocal

rem ============================================================
rem  MathLab 휴대용 서버 종료
rem
rem  포트 3000 을 점유한 프로세스 중, 명령행에 server.js 가 포함된
rem  것만 종료한다. 같은 포트를 쓰는 다른 프로그램이나 사용자의
rem  별도 Node.js 작업을 잘못 종료하지 않도록 하기 위한 안전장치다.
rem
rem  보통은 'MathLab 종료.lnk' → MathLab 종료.vbs 가 이 파일을 창 없이 호출한다.
rem ============================================================

rem portable 루트를 기준으로 동작한다 (이 파일은 portable\scripts\ 에 있다).
cd /d "%~dp0.."

powershell -NoProfile -ExecutionPolicy Bypass -Command "$found = $false; $owners = @(Get-NetTCPConnection -LocalPort 3000 -State Listen -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess -Unique); if ($owners.Count -eq 0) { Write-Output '포트 3000에서 실행 중인 서버가 없습니다.' } else { foreach ($procId in $owners) { $p = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $procId) -ErrorAction SilentlyContinue; if ($p -and $p.CommandLine -and $p.CommandLine -like '*server.js*') { try { Stop-Process -Id $procId -Force -ErrorAction Stop; Write-Output ('MathLab 서버를 종료했습니다. (PID ' + $procId + ')'); $found = $true } catch { Write-Output ('종료 실패 (PID ' + $procId + '): ' + $_.Exception.Message) } } else { Write-Output ('MathLab 프로세스가 아니므로 건너뜁니다. (PID ' + $procId + ')') } }; if (-not $found) { Write-Output '종료 대상 MathLab 서버를 찾지 못했습니다.' } }"

endlocal & exit /b 0
