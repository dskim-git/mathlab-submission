$Root = "C:\git-math\mathlab-submission-clean"
$OutputFile = Join-Path $Root "supabase\mini-activities-inventory.txt"

$SearchRoots = @(
    (Join-Path $Root "app"),
    (Join-Path $Root "components"),
    (Join-Path $Root "lib")
)

$Extensions = @(
    "*.ts",
    "*.tsx",
    "*.js",
    "*.jsx",
    "*.json"
)

$Keywords = @(
    "activitySlug",
    "activity_slug",
    "submitActivityReflection",
    "ReflectionForm",
    "reflectionQuestions",
    "questions:",
    "subject:",
    "title:",
    "unit:",
    "slug:"
)

$result = New-Object System.Collections.Generic.List[string]

$result.Add("============================================================")
$result.Add("코드 기반 미니활동 전체 조사")
$result.Add("생성 시각: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$result.Add("============================================================")
$result.Add("")

$files = foreach ($rootPath in $SearchRoots) {
    if (-not (Test-Path -LiteralPath $rootPath)) {
        continue
    }

    foreach ($extension in $Extensions) {
        Get-ChildItem `
            -LiteralPath $rootPath `
            -Recurse `
            -File `
            -Filter $extension `
            -ErrorAction SilentlyContinue
    }
}

$files = $files |
    Where-Object {
        $_.FullName -notmatch "\\node_modules\\" -and
        $_.FullName -notmatch "\\.next\\" -and
        $_.FullName -notmatch "\\dist\\" -and
        $_.FullName -notmatch "\\build\\"
    } |
    Sort-Object FullName -Unique

foreach ($file in $files) {
    $lines = Get-Content -LiteralPath $file.FullName -Encoding UTF8
    $matchedLineNumbers = New-Object System.Collections.Generic.HashSet[int]

    for ($i = 0; $i -lt $lines.Count; $i++) {
        foreach ($keyword in $Keywords) {
            if ($lines[$i] -match [regex]::Escape($keyword)) {
                $start = [Math]::Max(0, $i - 10)
                $end = [Math]::Min($lines.Count - 1, $i + 30)

                for ($j = $start; $j -le $end; $j++) {
                    [void]$matchedLineNumbers.Add($j)
                }

                break
            }
        }
    }

    if ($matchedLineNumbers.Count -eq 0) {
        continue
    }

    $relativePath = $file.FullName.Substring($Root.Length + 1)

    $result.Add("")
    $result.Add("############################################################")
    $result.Add("파일: $relativePath")
    $result.Add("############################################################")
    $result.Add("")

    $previous = -2

    foreach ($lineNumber in ($matchedLineNumbers | Sort-Object)) {
        if ($lineNumber -gt ($previous + 1)) {
            $result.Add("")
            $result.Add("------------------------------------------------------------")
        }

        $result.Add(
            ("{0,5}: {1}" -f ($lineNumber + 1), $lines[$lineNumber])
        )

        $previous = $lineNumber
    }
}

$result | Set-Content -LiteralPath $OutputFile -Encoding UTF8

Write-Host ""
Write-Host "미니활동 조사 파일 생성 완료" -ForegroundColor Green

Get-Item -LiteralPath $OutputFile |
    Select-Object FullName, Length, LastWriteTime |
    Format-List

notepad $OutputFile
