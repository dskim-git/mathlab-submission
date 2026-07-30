$SchemaFile = ".\supabase\submission_schema_clean.sql"
$OutputFile = ".\supabase\demo-data-structure.txt"

if (-not (Test-Path $SchemaFile)) {
    throw "스키마 파일을 찾을 수 없습니다: $SchemaFile"
}

$schema = Get-Content $SchemaFile -Raw -Encoding UTF8
$result = New-Object System.Collections.Generic.List[string]

$result.Add("============================================================")
$result.Add("Mathlab 시연 계정 및 데이터 구조 상세 조사")
$result.Add("생성 시각: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$result.Add("============================================================")
$result.Add("")

$result.Add("[1. handle_new_auth_user 함수 본문]")
$result.Add("")

$functionMatch = [regex]::Match(
    $schema,
    '(?is)CREATE\s+FUNCTION\s+public\.handle_new_auth_user\(\)\s+RETURNS\s+trigger.*?(?=\r?\nALTER\s+FUNCTION|\r?\nCREATE\s+FUNCTION|\z)'
)

if ($functionMatch.Success) {
    $result.Add($functionMatch.Value.Trim())
} else {
    $result.Add("handle_new_auth_user 함수 본문을 찾지 못했습니다.")
}

$result.Add("")
$result.Add("============================================================")
$result.Add("[2. auth.users 연결 트리거]")
$result.Add("============================================================")
$result.Add("")

$authTriggerMatches = [regex]::Matches(
    $schema,
    '(?im)^.*(?:auth\.users|handle_new_auth_user).*$'
)

if ($authTriggerMatches.Count -gt 0) {
    foreach ($match in $authTriggerMatches) {
        $result.Add($match.Value.Trim())
    }
} else {
    $result.Add("auth.users 관련 트리거 구문을 찾지 못했습니다.")
}

$result.Add("")
$result.Add("============================================================")
$result.Add("[3. 핵심 테이블의 PRIMARY KEY 및 UNIQUE 제약조건]")
$result.Add("============================================================")
$result.Add("")

$tables = @(
    "profiles",
    "teachers",
    "students",
    "student_roster",
    "school_classes",
    "teacher_permissions",
    "teacher_subject_permissions",
    "class_subject_permissions",
    "activities",
    "sessions",
    "activity_responses",
    "reflection_priority",
    "teacher_student_notes",
    "sebteuk_drafts"
)

foreach ($table in $tables) {
    $result.Add("")
    $result.Add("### $table")

    $constraintPattern = "(?im)ADD\s+CONSTRAINT\s+\S+\s+(?:PRIMARY\s+KEY|UNIQUE)\s*\([^;]+\)"
    $constraintMatches = [regex]::Matches($schema, $constraintPattern) |
        Where-Object { $_.Value -match "(?i)\b$table\b|${table}_" }

    if ($constraintMatches.Count -gt 0) {
        foreach ($match in $constraintMatches) {
            $result.Add($match.Value.Trim())
        }
    } else {
        $result.Add("관련 PRIMARY KEY 또는 UNIQUE 제약조건을 찾지 못했습니다.")
    }
}

$result.Add("")
$result.Add("============================================================")
$result.Add("[4. 핵심 테이블 관련 UNIQUE INDEX]")
$result.Add("============================================================")
$result.Add("")

$indexPattern = '(?im)^CREATE\s+UNIQUE\s+INDEX.*(?:profiles|teachers|students|student_roster|school_classes|teacher_permissions|teacher_subject_permissions|class_subject_permissions|activities|sessions|activity_responses|reflection_priority|teacher_student_notes|sebteuk_drafts).*$'
$indexMatches = [regex]::Matches($schema, $indexPattern)

if ($indexMatches.Count -gt 0) {
    foreach ($match in $indexMatches) {
        $result.Add($match.Value.Trim())
    }
} else {
    $result.Add("관련 UNIQUE INDEX를 찾지 못했습니다.")
}

$result | Set-Content $OutputFile -Encoding UTF8

Write-Host ""
Write-Host "상세 조사 파일 생성 완료" -ForegroundColor Green
Get-Item $OutputFile |
    Select-Object FullName, Length, LastWriteTime |
    Format-List
