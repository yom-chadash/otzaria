@echo off
rem קובץ הדגמה בלבד: הדיווחים בדויים, ושום דבר לא נשלח לאינטרנט.
chcp 65001>nul
if not defined OTZARIA_REPORTS_MODE copy /y "%~f0" "%TEMP%\otzaria_reports_demo_47831.bat" >nul 2>nul
set "OTZARIA_REPORTS_FILE=%TEMP%\otzaria_reports_demo_47831.bat"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$r=New-Object IO.StreamReader($env:OTZARIA_REPORTS_FILE,[Text.Encoding]::UTF8); $s=[char]35+'OTZARIA_REPORTS_PS_BODY'; $e=[char]35+'OTZARIA_REPORTS_DATA'; while(($l=$r.ReadLine()) -ne $null -and $l -cne $s){}; $b=New-Object Text.StringBuilder; while(($l=$r.ReadLine()) -ne $null -and $l -cne $e){[void]$b.AppendLine($l)}; $r.Close(); iex $b.ToString()"
exit /b %ERRORLEVEL%
#OTZARIA_REPORTS_PS_BODY
$isLauncher = $false
if (-not $isLauncher) {
  $mock = [PowerShell]::Create()
  [void]$mock.AddScript({
    $listener = New-Object Net.HttpListener
    $listener.Prefixes.Add('http://localhost:47831/')
    $listener.Start()
    $seen = @{}
    while ($true) {
      $context = $listener.GetContext()
      $reader = New-Object IO.StreamReader($context.Request.InputStream, [Text.Encoding]::UTF8)
      $text = $reader.ReadToEnd()
      Start-Sleep -Milliseconds (Get-Random -Minimum 500 -Maximum 1400)
      foreach ($id in '8c1e-000000000005', '8c1e-000000000016') {
        if ($text.Contains($id) -and -not $seen[$id]) { $seen[$id] = 1; $context.Response.StatusCode = 503 }
      }
      $bytes = [Text.Encoding]::UTF8.GetBytes('{"success":true,"images":2,"link_target_supported":true}')
      $context.Response.ContentType = 'application/json'
      $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
      $context.Response.Close()
    }
  })
  [void]$mock.BeginInvoke()
}
Add-Type -AssemblyName System.Windows.Forms | Out-Null
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Get-RootValue($content, $name) {
  try {
    $decoded = $content | ConvertFrom-Json
    if ($content.TrimStart().StartsWith('{') -and $decoded -is [PSCustomObject]) {
      $property = @($decoded.PSObject.Properties | Where-Object { $_.Name -ceq $name })
      if ($property.Count -eq 1) { return ,($property[0].Value) }
    }
  } catch {}
  return $null
}

$batches = @()
$batches += ,@('http://localhost:47831/reportingerrors', 'report_id')
$batches += ,@('http://localhost:47831/app-reports', 'reportId')
$batches += ,@('http://localhost:47831/plugin-reports', 'reportId')
$total = 18
$sent = 0
$failed = 0
$index = 0
$lines = @()
$attemptsByEndpoint = @{}
$batchIndex = -1
$inPayloads = $false
$nextImages = 0
$nextId = '?'
$scriptFile = $env:OTZARIA_REPORTS_FILE
if (-not $scriptFile) { $scriptFile = $PSCommandPath }
$reader = New-Object System.IO.StreamReader($scriptFile, [System.Text.Encoding]::UTF8)
while ($null -ne ($body = $reader.ReadLine())) {
  if (-not $inPayloads) {
    if ($body -ceq "`$payloadLines = @'") {
      $inPayloads = $true
      $batchIndex++
    }
    continue
  }
  if ($body -ceq "'@") {
    $inPayloads = $false
    continue
  }
  if ($body -cmatch '^#images=(\d+) id=(.*)$') {
    $nextImages = [int]$Matches[1]
    $nextId = $Matches[2]
    continue
  }
  $expectedImages = $nextImages
  $reportId = $nextId
  $nextImages = 0
  $nextId = '?'
  $endpoint = $batches[$batchIndex][0]
  $idField = $batches[$batchIndex][1]
  $index++
  Write-Host ('שולח דיווח ' + $index + ' מתוך ' + $total + '...')
  $requiresLinkTarget = $false
  if ($expectedImages -eq 0) {
    try {
      $payload = $body | ConvertFrom-Json
      $reportId = $payload.$idField
      $requiresLinkTarget = $payload.report_kind -eq 'link_target'
    } catch {}
  }
  try {
    $attempts = [int]$attemptsByEndpoint[$endpoint]
    if ($attempts -gt 0 -and ($attempts % 8) -eq 0) {
      Write-Host 'שרת הדיווחים מקבל עד 8 דיווחים בדקה לכל סוג, לכן ממתינים 15 שניות לפני המשך השליחה. נא לא לסגור את החלון - השליחה תמשיך אוטומטית.'
      Start-Sleep -Seconds 15
    }
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($body)
    $attemptsByEndpoint[$endpoint] = $attempts + 1
    $response = Invoke-WebRequest -Uri $endpoint -Method Post -ContentType 'application/json; charset=utf-8' -Body $bodyBytes -UseBasicParsing
    $supported = $true
    if ($requiresLinkTarget) {
      $ack = Get-RootValue $response.Content 'link_target_supported'
      $supported = ($ack -is [bool]) -and $ack
    } elseif ($expectedImages -gt 0) {
      $success = Get-RootValue $response.Content 'success'
      $images = Get-RootValue $response.Content 'images'
      $supported = ($success -is [bool]) -and $success -and (($images -is [int]) -or ($images -is [long])) -and ($images -ge $expectedImages)
    }
    if ($response.StatusCode -eq 200 -and $supported) {
      $sent++
      $line = 'נשלח: ' + $reportId
    } else {
      $failed++
      $line = 'נכשל: ' + $reportId + ' (סטטוס ' + $response.StatusCode + ')'
      if ($requiresLinkTarget -and -not $supported) {
        $line = 'נכשל: ' + $reportId + ' (השרת לא אישר תמיכה בהצעות קישור)'
      } elseif (-not $supported) {
        $line = 'נכשל: ' + $reportId + ' (השרת לא אישר שכל התמונות נשמרו; הדיווח עדיין שמור באוצריא)'
      }
    }
  } catch {
    $failed++
    $line = 'נכשל: ' + $reportId + ' (' + $_.Exception.Message + ')'
  }
  $lines += $line
  Write-Host $line
}
$reader.Close()

$summary = "נשלחו בהצלחה: $sent`r`nנכשלו: $failed`r`n`r`n" + ($lines -join "`r`n") + "`r`n`r`nניתן להריץ קובץ זה שוב בבטחה - דיווח שכבר נשלח מסונן אוטומטית בשרת ולא יישלח פעמיים."
[System.Windows.Forms.MessageBox]::Show($summary, 'שליחת דיווחים שמורים - אוצריא') | Out-Null
if ($failed -gt 0) { exit 1 }
exit 0
#OTZARIA_REPORTS_DATA
$payloadLines = @'
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000001","sender_email":"demo@example.com","subject":"דיווח על טעות: שולחן ערוך, אורח חיים","book_title":"שולחן ערוך, אורח חיים","current_ref":"סימן רעא, סעיף ד","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000002","sender_email":"demo@example.com","subject":"הצעת תיקון: משנה ברורה","book_title":"משנה ברורה","current_ref":"סימן שיח, ס\"ק כז","line_number":3,"selected_text":"שגיאה","error_details":"דיווח להדגמה בלבד\n\n--- הצעת תיקון ---\nמקור: שגיאה\nמוצע: תיקון","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z","schema_version":2,"report_kind":"text_correction","content_digest":"2f0fc68fc3a4c8eb7e068e7a10179621703e11b3862d2c0504fdc2ebf0cba678","location":{"line_index":2,"book_id":1,"library_build_id":"27","he_ref":"סימן שיח, ס\"ק כז"},"source_hint":{"source_folder":"","library_relative_path":"","repo_path":null},"client":{"app_version":"1.0.0","platform":"windows"},"correction":{"original_line":"שורה עם שגיאה להדגמה","original_selection":"שגיאה","selection_offset":{"unit":"utf16_code_units","start":8,"end":13},"proposed_text":"תיקון","context_before":"שורה עם ","context_after":" להדגמה"}}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000003","sender_email":"reporter@example.com","subject":"הצעת יעד מדויק לקישור","book_title":"ספר המקור","current_ref":"ספר המקור א","line_number":12,"selected_text":"ברכות ב א","error_details":"הקישור מפנה לפסקה הבאה.","context_text":"ראה ברכות","file_path":"אוצריא/ספר המקור.txt","source_folder":"sefaria","library_version":"27","created_at":"2026-12-02T12:00:00.000Z","schema_version":2,"report_kind":"link_target","content_digest":"145c9054c32170ecf095d22218bf9f8fd7a60abcc4893b9d9f962999f3b8e851","location":{"line_index":11,"book_id":42,"library_build_id":"27","he_ref":"ספר המקור א"},"source_hint":{"source_folder":"sefaria","library_relative_path":"אוצריא/ספר המקור.txt","repo_path":null},"client":{"app_version":"test","platform":"linux"},"link_context":{"version":1,"line_index_base":1,"sourceBook":{"id":42,"title":"ספר המקור","source":"o","categoryId":7,"versionTitle":"מהדורה א","fileType":"txt","filePath":"אוצריא/ספר המקור.txt","externalLibraryId":null},"sourceLines":{"first":12,"last":13},"sourceReference":"ספר המקור א","sourceText":"<b>ראה</b> ברכות &amp; 😀","readerReference":null,"linkedText":"ברכות ב א","targetBook":{"id":99,"title":"ברכות","path":"אוצריא/תלמוד/ברכות.txt","source":"o","categoryId":8,"fileType":"txt"},"targetLines":{"first":50,"last":53,"heRef":"ברכות ב א","heRefEnd":"ברכות ב ב"},"connectionType":"LINKER","anchor":{"start":4,"end":9,"label":"ברכות","offsetsAreRaw":false,"unit":"utf16_code_units","coordinate_space":"visible_text_with_notes","spans":[{"start":4,"end":9,"label":"ברכות"},{"start":40,"end":45,"label":"ברכות"}]},"targetAnchor":{"start":3,"end":8,"unit":"utf16_code_units","coordinate_space":"visible_text_with_notes"},"legacySpan":{"start":null,"end":null,"unit":"utf16_code_units","coordinate_space":"raw_text"},"selectedAnchorIndex":null},"proposed_target":"ברכות ב ע״א, הפסקה המתחילה ״מאימתי״"}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000004","sender_email":"demo@example.com","subject":"דיווח על טעות: בבא מציעא","book_title":"בבא מציעא","current_ref":"דף נט עמוד ב","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000005","sender_email":"demo@example.com","subject":"הצעת תיקון: רמב\"ם, הלכות שבת","book_title":"רמב\"ם, הלכות שבת","current_ref":"פרק ב, הלכה ג","line_number":3,"selected_text":"שגיאה","error_details":"דיווח להדגמה בלבד\n\n--- הצעת תיקון ---\nמקור: שגיאה\nמוצע: נוסח מתוקן","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z","schema_version":2,"report_kind":"text_correction","content_digest":"cab4f742ada609501b6114ccbb1fe4561735256ce4b67effbcba37929fe86506","location":{"line_index":2,"book_id":1,"library_build_id":"27","he_ref":"פרק ב, הלכה ג"},"source_hint":{"source_folder":"","library_relative_path":"","repo_path":null},"client":{"app_version":"1.0.0","platform":"windows"},"correction":{"original_line":"שורה עם שגיאה להדגמה","original_selection":"שגיאה","selection_offset":{"unit":"utf16_code_units","start":8,"end":13},"proposed_text":"נוסח מתוקן","context_before":"שורה עם ","context_after":" להדגמה"}}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000006","sender_email":"demo@example.com","subject":"דיווח על טעות: חידושי הרשב\"א על גיטין","book_title":"חידושי הרשב\"א על גיטין","current_ref":"דף לג עמוד א","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000007","sender_email":"demo@example.com","subject":"הצעת תיקון: ספר החינוך","book_title":"ספר החינוך","current_ref":"מצוה תקמו","line_number":3,"selected_text":"שגיאה","error_details":"דיווח להדגמה בלבד\n\n--- הצעת תיקון ---\nמקור: שגיאה\nמוצע: (מחיקה)","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z","schema_version":2,"report_kind":"text_correction","content_digest":"2e10e298b881167600d2031da4ad787809627700c16daa59e902a2662bc90411","location":{"line_index":2,"book_id":1,"library_build_id":"27","he_ref":"מצוה תקמו"},"source_hint":{"source_folder":"","library_relative_path":"","repo_path":null},"client":{"app_version":"1.0.0","platform":"windows"},"correction":{"original_line":"שורה עם שגיאה להדגמה","original_selection":"שגיאה","selection_offset":{"unit":"utf16_code_units","start":8,"end":13},"proposed_text":"","context_before":"שורה עם ","context_after":" להדגמה"}}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000008","sender_email":"demo@example.com","subject":"דיווח על טעות: מסילת ישרים","book_title":"מסילת ישרים","current_ref":"פרק יא","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000009","sender_email":"demo@example.com","subject":"הצעת תיקון: ירושלמי ברכות","book_title":"ירושלמי ברכות","current_ref":"פרק ט, הלכה ה","line_number":3,"selected_text":"שגיאה","error_details":"דיווח להדגמה בלבד\n\n--- הצעת תיקון ---\nמקור: שגיאה\nמוצע: (ללא הצעה)","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z","schema_version":2,"report_kind":"text_correction","content_digest":"2cb2407d0f807af7bc34707e337e3b175e0692a54532e3470790d70974e40dfb","location":{"line_index":2,"book_id":1,"library_build_id":"27","he_ref":"פרק ט, הלכה ה"},"source_hint":{"source_folder":"","library_relative_path":"","repo_path":null},"client":{"app_version":"1.0.0","platform":"windows"},"correction":{"original_line":"שורה עם שגיאה להדגמה","original_selection":"שגיאה","selection_offset":{"unit":"utf16_code_units","start":8,"end":13},"proposed_text":null,"context_before":"שורה עם ","context_after":" להדגמה"}}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000010","sender_email":"demo@example.com","subject":"דיווח על טעות: תהלים","book_title":"תהלים","current_ref":"פרק קיט, פסוק קה","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
'@
$payloadLines = @'
{"schema":1,"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000011","type":"bug","trigger":"manual","title":"החיפוש נתקע אחרי החלפת חלון","description":"דיווח להדגמה בלבד","reporterEmail":"demo@example.com","appVersion":"1.0.0","platform":"windows","createdAt":"2026-12-27T10:00:00.000Z","attachments":{"images":[{"fileName":"צילום מסך.png","mimeType":"image/png","data":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"}]}}
{"schema":1,"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000012","type":"crash","trigger":"crash_prompt","title":"אוצריא נסגרה במפתיע","description":"דיווח להדגמה בלבד","reporterEmail":"demo@example.com","appVersion":"1.0.0","platform":"windows","createdAt":"2026-12-27T10:00:00.000Z","attachments":{"minidump":{"fileName":"demo.dmp","data":"H4sIAAAAAAAAA/N18Q3QTUnNzQcArssGgwkAAAA="}}}
{"schema":1,"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000013","type":"performance","trigger":"manual","title":"פתיחת ספר גדול איטית","description":"דיווח להדגמה בלבד","reporterEmail":"demo@example.com","appVersion":"1.0.0","platform":"windows","createdAt":"2026-12-27T10:00:00.000Z"}
{"schema":1,"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000014","type":"suggestion","trigger":"manual","title":"קיצור מקשים לסימניות","description":"דיווח להדגמה בלבד","reporterEmail":"demo@example.com","appVersion":"1.0.0","platform":"windows","createdAt":"2026-12-27T10:00:00.000Z"}
'@
$payloadLines = @'
#images=2 id=b7e41c52-9a0d-4f36-8c1e-000000000015
{"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000015","pluginUid":"demo-plugin","pluginName":"לוח שיעורים","pluginVersion":"1.0","reportType":"bug","details":"דיווח להדגמה בלבד","platform":"windows","attachments":{"images":[{"fileName":"צילום מסך.png","mimeType":"image/png","data":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"},{"fileName":"צילום מסך.png","mimeType":"image/png","data":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"}]}}
{"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000016","pluginUid":"demo-plugin","pluginName":"דף יומי","pluginVersion":"1.0","reportType":"crash","details":"דיווח להדגמה בלבד","platform":"windows"}
{"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000017","pluginUid":"demo-plugin","pluginName":"מילון ארמי","pluginVersion":"1.0","reportType":"content","details":"דיווח להדגמה בלבד","platform":"windows"}
{"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000018","pluginUid":"demo-plugin","pluginName":"מחשבון זמנים","pluginVersion":"1.0","reportType":"other","details":"דיווח להדגמה בלבד","platform":"windows"}
'@
