$Root = "C:\git-math\mathlab-submission-clean"
$OutputFile = Join-Path $Root "supabase\probability-response-code.txt"

$TargetFiles = @(
    "components\activities\ProbabilitySimulator.tsx",
    "lib\activities\submitReflection.ts",
    "components\student\ActivityResponsesPanel.tsx",
    "app\student\reflections\page.tsx",
    "app\teacher\records\page.tsx",
    "app\teacher\sessions\[sessionId]\page.tsx",
    "components\teacher\sebteuk\SebteukWorkflow.tsx"
)

$Keywords = @(
    "response_data",
    "reflection_data",
    "activity_responses",
    "reflection",
    "submitReflection",
    "upsert",
    "insert",
    "activity_slug",
    "session_id"
)

$result = New-Object System.Collections.Generic.List[string]

$result.Add("============================================================")
$result.Add("확률 시뮬레이터 응답·성찰 데이터 구조 조사")
$result.Add("생성 시각: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$result.Add("============================================================")
$result.Add("")

foreach ($relativePath in $TargetFiles) {
    $fullPath = Join-Path $Root $relativePath

    $result.Add("")
    $result.Add("############################################################")
    $result.Add("파일: $relativePath")
    $result.Add("############################################################")
    $result.Add("")

    if (-not (Test-Path -LiteralPath $fullPath)) {
        $result.Add("파일을 찾지 못했습니다.")
        continue
    }

    $lines = Get-Content -LiteralPath $fullPath -Encoding UTF8
    $matchedLineNumbers = New-Object System.Collections.Generic.HashSet[int]

    for ($i = 0; $i -lt $lines.Count; $i++) {
        foreach ($keyword in $Keywords) {
            if ($lines[$i] -match [regex]::Escape($keyword)) {
                $start = [Math]::Max(0, $i - 12)
                $end = [Math]::Min($lines.Count - 1, $i + 25)

                for ($j = $start; $j -le $end; $j++) {
                    [void]$matchedLineNumbers.Add($j)
                }

                break
            }
        }
    }

    if ($matchedLineNumbers.Count -eq 0) {
        $result.Add("관련 키워드를 찾지 못했습니다.")
        continue
    }

    $sortedNumbers = $matchedLineNumbers | Sort-Object
    $previous = -2

    foreach ($lineNumber in $sortedNumbers) {
        if ($lineNumber -gt ($previous + 1)) {
            $result.Add("")
            $result.Add("------------------------------------------------------------")
        }

        $displayNumber = $lineNumber + 1
        $result.Add(("{0,5}: {1}" -f $displayNumber, $lines[$lineNumber]))
        $previous = $lineNumber
    }
}

$result | Set-Content -LiteralPath $OutputFile -Encoding UTF8

Write-Host ""
Write-Host "응답·성찰 코드 조사 파일 생성 완료" -ForegroundColor Green
Get-Item -LiteralPath $OutputFile |
    Select-Object FullName, Length, LastWriteTime |
    Format-List
