@echo off
rem קובץ הדגמה בלבד: הדיווחים בדויים, ושום דבר לא נשלח לאינטרנט.
if not defined OTZARIA_REPORTS_MODE copy /y "%~f0" "%TEMP%\otzaria_reports_demo_47832.bat" >nul 2>nul
set "OTZARIA_REPORTS_FILE=%TEMP%\otzaria_reports_demo_47832.bat"
if not defined OTZARIA_REPORTS_MODE set "OTZARIA_REPORTS_MODE=window" & set "OTZARIA_REPORTS_STYLE=-WindowStyle Hidden" & start "" /min "%ComSpec%" /d /c ""%%OTZARIA_REPORTS_FILE%%"" & exit /b
chcp 65001>nul
powershell %OTZARIA_REPORTS_STYLE% -NoProfile -ExecutionPolicy Bypass -Command "$r=New-Object IO.StreamReader($env:OTZARIA_REPORTS_FILE,[Text.Encoding]::UTF8); $s=[char]35+'OTZARIA_REPORTS_PS_BODY'; $e=[char]35+'OTZARIA_REPORTS_DATA'; while(($l=$r.ReadLine()) -ne $null -and $l -cne $s){}; $b=New-Object Text.StringBuilder; while(($l=$r.ReadLine()) -ne $null -and $l -cne $e){[void]$b.AppendLine($l)}; $r.Close(); iex $b.ToString()"
exit /b %ERRORLEVEL%
#OTZARIA_REPORTS_PS_BODY
$isLauncher = $false
if (-not $isLauncher) {
  $mock = [PowerShell]::Create()
  [void]$mock.AddScript({
    $listener = New-Object Net.HttpListener
    $listener.Prefixes.Add('http://localhost:47832/')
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
$ErrorActionPreference = 'Stop'
$mode = $env:OTZARIA_REPORTS_MODE
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$s = [hashtable]::Synchronized(@{
  Path = $env:OTZARIA_REPORTS_FILE
  Limit = 8
  PauseSeconds = 15
  ImagesNote = 'השרת לא אישר שכל התמונות נשמרו; הדיווח עדיין שמור באוצריא'
  Items = New-Object System.Collections.ArrayList
  Events = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
  Clock = [Diagnostics.Stopwatch]::StartNew()
  Attempts = @{}
  Average = 2.0
  FinishAt = 0.0
  WaitUntil = 0.0
  Sent = 0
  Failed = 0
  Current = -1
  Stop = $false
  Outcome = ''
  Stream = $null
  CanEdit = $true
})

$library = {
  $utf8 = New-Object System.Text.UTF8Encoding($false)

  function Open-ReportFile {
    for ($try = 1; ; $try++) {
      try {
        $s.Stream = New-Object IO.FileStream($s.Path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::Read)
        return
      } catch {
        $cause = $_.Exception.GetBaseException()
        # 0x80070020: תוכנה אחרת מחזיקה את הקובץ. כל כשל אחר הוא הגנה מכתיבה.
        if ($cause.HResult -ne -2147024864) {
          $s.CanEdit = $false
          $s.Stream = New-Object IO.FileStream($s.Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
          return
        }
        if ($try -ge 10) { throw 'הקובץ פתוח כבר בחלון שליחה אחר או בתוכנה אחרת.' }
        Start-Sleep -Milliseconds 200
      }
    }
  }

  # רושם היכן כל דיווח נמצא בקובץ. התוכן עצמו נקרא רק כשמגיע תורו להישלח.
  function Read-ReportIndex {
    $marker = '#' + 'OTZARIA_REPORTS_DATA'
    $head = New-Object byte[] 256
    $count = $s.Stream.Read($head, 0, $head.Length)
    $newline = 1
    if ([Array]::IndexOf($head, [byte]13, 0, $count) -ge 0) { $newline = 2 }
    $s.Stream.Position = 0
    $reader = New-Object IO.StreamReader($s.Stream, $utf8, $false, 65536, $true)
    $offset = [long]0
    $inData = $false
    $meta = $null
    $metaStart = [long]0
    while ($null -ne ($line = $reader.ReadLine())) {
      $start = $offset
      $length = $utf8.GetByteCount($line)
      $offset += $length + $newline
      if (-not $inData) {
        $inData = $line -ceq $marker
      } elseif ($null -ne $meta) {
        if ($length -gt 1 -and $line[0] -eq '{') {
          $title = [string]$meta.title
          if (-not $title.Trim()) { $title = [string]$meta.id }
          [void]$s.Items.Add([hashtable]::Synchronized(@{
            Id = [string]$meta.id
            Title = $title
            Detail = [string]$meta.detail
            Endpoint = [string]$meta.endpoint
            Images = [int]$meta.images
            Link = [bool]$meta.link
            Start = $metaStart
            BodyStart = $start
            BodyLength = $length
            Next = $offset
            State = 'pending'
            Note = ''
            Removed = ''
          }))
        }
        $meta = $null
      } elseif ($length -gt 2 -and $line[0] -eq '#' -and $line[1] -eq '{') {
        try { $meta = $line.Substring(1) | ConvertFrom-Json } catch { $meta = $null }
        $metaStart = $start
      }
    }
    $s.Newline = $newline
    $reader.Dispose()
  }
}

$engine = {
  $s = $args[0]
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

  function Send-Event($type, $index) {
    $item = $s.Items[$index]
    $s.Events.Enqueue(@{ Type = $type; Index = $index; State = $item.State; Note = $item.Note })
  }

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

  # מדמה את המשך השליחה, כולל ההמתנות למגבלת הקצב של כל יעד.
  function Update-FinishTime {
    $time = $s.Clock.Elapsed.TotalSeconds
    $logs = @{}
    foreach ($item in $s.Items) {
      if ($item.State -ne 'pending' -and $item.State -ne 'sending') { continue }
      if (-not $logs.ContainsKey($item.Endpoint)) {
        $log = New-Object System.Collections.ArrayList
        if ($s.Attempts.ContainsKey($item.Endpoint)) { $log.AddRange($s.Attempts[$item.Endpoint]) }
        $logs[$item.Endpoint] = $log
      }
      $log = $logs[$item.Endpoint]
      if ($log.Count -ge $s.Limit) {
        $time = [Math]::Max($time, $log[$log.Count - $s.Limit] + $s.PauseSeconds)
      }
      [void]$log.Add($time)
      $time += $s.Average
    }
    $s.FinishAt = $time
  }

  function Wait-Until($time, $index) {
    if ($s.Clock.Elapsed.TotalSeconds -ge $time) { return }
    $s.WaitUntil = $time
    Send-Event 'wait' $index
    while (-not $s.Stop -and $s.Clock.Elapsed.TotalSeconds -lt $time) { Start-Sleep -Milliseconds 100 }
    $s.WaitUntil = 0.0
  }

  function Send-Report($item) {
    $body = New-Object byte[] $item.BodyLength
    $s.Stream.Position = $item.BodyStart
    $read = 0
    while ($read -lt $body.Length) {
      $count = $s.Stream.Read($body, $read, $body.Length - $read)
      if ($count -eq 0) { break }
      $read += $count
    }
    if ($read -ne $body.Length -or $body[0] -ne 123 -or $body[$body.Length - 1] -ne 125) {
      return @{ Ok = $false; Status = -1; Note = 'הדיווח בקובץ פגום' }
    }
    try {
      $response = Invoke-WebRequest -Uri $item.Endpoint -Method Post -ContentType 'application/json; charset=utf-8' -Body $body -UseBasicParsing -TimeoutSec 100
    } catch {
      $status = 0
      try { $status = [int]$_.Exception.Response.StatusCode } catch {}
      if ($status -eq 0) { return @{ Ok = $false; Status = 0; Note = 'לא התקבלה תשובה מהשרת' } }
      return @{ Ok = $false; Status = $status; Note = "השרת החזיר שגיאה $status" }
    }
    $status = [int]$response.StatusCode
    if ($status -ne 200) { return @{ Ok = $false; Status = $status; Note = "השרת החזיר שגיאה $status" } }
    if ($item.Link) {
      $ack = Get-RootValue $response.Content 'link_target_supported'
      if (-not (($ack -is [bool]) -and $ack)) {
        return @{ Ok = $false; Status = $status; Note = 'השרת לא אישר תמיכה בהצעות קישור' }
      }
    } elseif ($item.Images -gt 0) {
      $success = Get-RootValue $response.Content 'success'
      $images = Get-RootValue $response.Content 'images'
      if (-not (($success -is [bool]) -and $success -and (($images -is [int]) -or ($images -is [long])) -and ($images -ge $item.Images))) {
        return @{ Ok = $false; Status = $status; Note = $s.ImagesNote }
      }
    }
    return @{ Ok = $true; Status = $status; Note = '' }
  }

  # מוחק את תוכן הדיווח מהקובץ במקום, כך שגם סגירה פתאומית לא תשלח אותו שוב.
  function Clear-Report($item) {
    if (-not $s.CanEdit) { return }
    try {
      $left = $item.Next - $s.Newline - $item.Start
      $blank = $utf8.GetBytes(' ' * 65536)
      $s.Stream.Position = $item.Start
      while ($left -gt 0) {
        $count = [int][Math]::Min($left, $blank.Length)
        $s.Stream.Write($blank, 0, $count)
        $left -= $count
      }
      $s.Stream.Flush($true)
      $item.Removed = 'blank'
    } catch { $s.CanEdit = $false }
  }

  function Copy-Range($target, $from, $to, $buffer) {
    $s.Stream.Position = $from
    $left = $to - $from
    while ($left -gt 0) {
      $count = $s.Stream.Read($buffer, 0, [int][Math]::Min($left, $buffer.Length))
      if ($count -eq 0) { break }
      $target.Write($buffer, 0, $count)
      $left -= $count
    }
  }

  # מקצר את הקובץ בלי השורות שנמחקו. כשל כאן אינו מזיק: התוכן כבר נמחק.
  function Compress-ReportFile {
    $removed = @($s.Items | Where-Object { $_.Removed -eq 'blank' })
    if (-not $s.CanEdit -or $removed.Count -eq 0) { return }
    $temp = $s.Path + '.tmp'
    $replaced = $false
    try {
      $target = [IO.File]::Create($temp)
      try {
        $buffer = New-Object byte[] 1048576
        $position = [long]0
        foreach ($item in $removed) {
          Copy-Range $target $position $item.Start $buffer
          $position = $item.Next
        }
        Copy-Range $target $position $s.Stream.Length $buffer
      } finally { $target.Close() }
      $s.Stream.Close()
      try {
        [IO.File]::Replace($temp, $s.Path, [NullString]::Value)
        $replaced = $true
      } finally { Open-ReportFile }
    } catch {}
    try { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force } } catch {}
    if (-not $replaced) { return }
    $shift = [long]0
    foreach ($item in $s.Items) {
      if ($item.Removed -eq 'blank') {
        $shift += $item.Next - $item.Start
        $item.Removed = 'gone'
      } elseif (-not $item.Removed) {
        $item.Start -= $shift
        $item.BodyStart -= $shift
        $item.Next -= $shift
      }
    }
  }

  $unanswered = 0
  $outcome = 'done'
  try {
    Update-FinishTime
    for ($i = 0; $i -lt $s.Items.Count; $i++) {
      $item = $s.Items[$i]
      if ($item.State -ne 'pending') { continue }
      if (-not $s.Attempts.ContainsKey($item.Endpoint)) {
        $s.Attempts[$item.Endpoint] = New-Object System.Collections.ArrayList
      }
      $log = $s.Attempts[$item.Endpoint]
      $s.Current = $i
      $result = $null
      for ($try = 1; $try -le 3; $try++) {
        if ($log.Count -ge $s.Limit) {
          Wait-Until ($log[$log.Count - $s.Limit] + $s.PauseSeconds) $i
        }
        if ($s.Stop) { break }
        $item.State = 'sending'
        Send-Event 'state' $i
        $started = $s.Clock.Elapsed.TotalSeconds
        [void]$log.Add($started)
        $result = Send-Report $item
        # 429: המכסה נוצלה כבר, למשל בהרצה קודמת של הקובץ. ממתינים ומנסים שוב.
        if ($result.Status -ne 429 -or $try -eq 3) { break }
        $item.State = 'pending'
        Send-Event 'state' $i
        $result = $null
        $s.FinishAt += $s.PauseSeconds
        Wait-Until ($s.Clock.Elapsed.TotalSeconds + $s.PauseSeconds) $i
        if ($s.Stop) { break }
      }
      if ($null -eq $result) { $outcome = 'paused'; break }
      $s.Average = 0.7 * $s.Average + 0.3 * ($s.Clock.Elapsed.TotalSeconds - $started)
      if ($result.Ok) {
        Clear-Report $item
        $item.Note = ''
        $item.State = 'sent'
        $s.Sent++
      } else {
        $item.Note = $result.Note
        $item.State = 'failed'
        $s.Failed++
      }
      Send-Event 'state' $i
      Update-FinishTime
      $unanswered = if ($result.Status -eq 0) { $unanswered + 1 } else { 0 }
      $isLast = @($s.Items | Where-Object { $_.State -eq 'pending' }).Count -eq 0
      if ($isLast) { break }
      if ($unanswered -ge 2) { $outcome = 'offline'; break }
      if ($s.Stop) { $outcome = 'paused'; break }
    }
  } finally {
    Compress-ReportFile
  }
  $s.Outcome = $outcome
}

function Start-Sending {
  $s.Stop = $false
  $s.Outcome = ''
  $shell = [PowerShell]::Create()
  [void]$shell.AddScript($library.ToString() + "`n" + $engine.ToString()).AddArgument($s)
  return @{ Shell = $shell; Handle = $shell.BeginInvoke() }
}

function Get-LeftText($count) {
  if ($count -eq 1) { return 'נשאר בקובץ דיווח אחד.' }
  return "נשארו בקובץ $count דיווחים."
}

. $library

if ($mode -ne 'window') {
  $total = 0
  try {
    Open-ReportFile
    Read-ReportIndex
    $total = $s.Items.Count
    $worker = Start-Sending
    $lines = @()
    $message = $null
    do {
      $finished = $worker.Handle.IsCompleted
      while ($s.Events.TryDequeue([ref]$message)) {
        $item = $s.Items[$message.Index]
        $number = $message.Index + 1
        $line = $null
        if ($message.Type -eq 'wait') {
          Write-Host "ממתינים לפני דיווח ${number}: שרת הדיווחים מקבל עד 8 דיווחים בדקה לכל סוג, לכן ממתינים 15 שניות לפני המשך השליחה. נא לא לסגור את החלון - השליחה תמשיך אוטומטית."
        } elseif ($message.State -eq 'sending') {
          Write-Host "שולח דיווח $number מתוך $total... ($($item.Title))"
        } elseif ($message.State -eq 'sent') {
          $line = "נשלח: $($item.Id) - $($item.Title)"
        } elseif ($message.State -eq 'failed') {
          $line = "נכשל: $($item.Id) ($($message.Note)) - $($item.Title)"
        }
        if ($line) {
          Write-Host $line
          $lines += $line
        }
      }
      if (-not $finished) { Start-Sleep -Milliseconds 50 }
    } until ($finished)
    [void]$worker.Shell.EndInvoke($worker.Handle)
  } catch {
    Write-Host $_.Exception.GetBaseException().Message
  } finally {
    if ($s.Stream) { $s.Stream.Close() }
  }
  $left = @($s.Items | Where-Object { $_.State -ne 'sent' }).Count
  Write-Host ''
  Write-Host "נשלחו בהצלחה: $($s.Sent)"
  Write-Host "נכשלו: $($s.Failed)"
  Write-Host "נותרו בקובץ: $left"
  Write-Host 'ניתן להריץ קובץ זה שוב בבטחה - דיווח שכבר נשלח מסונן אוטומטית בשרת ולא יישלח פעמיים.'
  if ($env:OTZARIA_REPORTS_HOLD) { [void](Read-Host 'לסגירה יש ללחוץ Enter') }
  if ($left -gt 0 -or $s.Outcome -ne 'done') { exit 1 }
  exit 0
}

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="שליחת דיווחים שמורים - אוצריא" Width="568" Height="648"
        Background="#FFF8F2"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen"
        FlowDirection="RightToLeft" FontFamily="Segoe UI" FontSize="14"
        Foreground="#201B13" UseLayoutRounding="True" SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Display">
  <!-- מסגרת של Windows, עם צל ופינות עגולות. AllowsTransparency מאט את הפתיחה. -->
  <WindowChrome.WindowChrome>
    <WindowChrome CaptionHeight="60" GlassFrameThickness="0,0,0,1" ResizeBorderThickness="0" UseAeroCaptionButtons="False"/>
  </WindowChrome.WindowChrome>
  <Window.TaskbarItemInfo><TaskbarItemInfo/></Window.TaskbarItemInfo>
  <Window.Resources>
    <SolidColorBrush x:Key="Primary" Color="#805610"/>
    <SolidColorBrush x:Key="Muted" Color="#6B5E4F"/>
    <SolidColorBrush x:Key="Line" Color="#E6D8C6"/>
    <SolidColorBrush x:Key="Good" Color="#2E7D32"/>
    <SolidColorBrush x:Key="Bad" Color="#BA1A1A"/>
    <LinearGradientBrush x:Key="Gold" StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#F0CB6B" Offset="0"/>
      <GradientStop Color="#B07D1C" Offset="0.55"/>
      <GradientStop Color="#DDB04A" Offset="1"/>
    </LinearGradientBrush>
    <DrawingImage x:Key="Logo">
      <DrawingImage.Drawing>
        <DrawingGroup>
          <GeometryDrawing Geometry="M4,15 V54 H25 Q32,61 39,54 H60 V15">
            <GeometryDrawing.Pen><Pen Brush="{StaticResource Gold}" Thickness="4" LineJoin="Round"/></GeometryDrawing.Pen>
          </GeometryDrawing>
          <GeometryDrawing Brush="#FFFDF7" Geometry="M32,13 C26,6 17,6 9,8 V47 C17,45 26,46 32,52 C38,46 47,45 55,47 V8 C47,6 38,6 32,13 Z">
            <GeometryDrawing.Pen><Pen Brush="{StaticResource Gold}" Thickness="4" LineJoin="Round"/></GeometryDrawing.Pen>
          </GeometryDrawing>
          <GeometryDrawing Geometry="M23,19 H17 V39 H23 M41,19 H47 V39 H41 M26,28 H38 M26,33 H38 M26,38 H38">
            <GeometryDrawing.Pen><Pen Brush="{StaticResource Gold}" Thickness="2.6"/></GeometryDrawing.Pen>
          </GeometryDrawing>
          <GeometryDrawing Brush="{StaticResource Gold}" Geometry="M27,18 H37 V24 H27 Z"/>
        </DrawingGroup>
      </DrawingImage.Drawing>
    </DrawingImage>

    <Style x:Key="ButtonBase" TargetType="Button">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Height" Value="40"/>
      <Setter Property="Padding" Value="24,0"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid>
              <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                      BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="8"/>
              <Border x:Name="Over" Background="{TemplateBinding Foreground}" CornerRadius="8" Opacity="0"/>
              <ContentPresenter Margin="{TemplateBinding Padding}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Over" Property="Opacity" Value="0.10"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Over" Property="Opacity" Value="0.18"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="FilledButton" TargetType="Button" BasedOn="{StaticResource ButtonBase}">
      <Setter Property="Background" Value="{StaticResource Primary}"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="BorderThickness" Value="0"/>
    </Style>
    <Style x:Key="OutlinedButton" TargetType="Button" BasedOn="{StaticResource ButtonBase}">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{StaticResource Primary}"/>
      <Setter Property="BorderBrush" Value="#C9B08C"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
    <Style x:Key="CaptionButton" TargetType="Button" BasedOn="{StaticResource ButtonBase}">
      <Setter Property="WindowChrome.IsHitTestVisibleInChrome" Value="True"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{StaticResource Muted}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Width" Value="36"/>
      <Setter Property="Height" Value="32"/>
      <Setter Property="Padding" Value="0"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/>
      <Setter Property="FontWeight" Value="Normal"/>
      <Setter Property="FontSize" Value="11"/>
    </Style>

    <Style x:Key="ShinyBar" TargetType="ProgressBar">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid>
              <Border x:Name="PART_Track" Background="#EFE2D0" CornerRadius="7"/>
              <Grid x:Name="PART_Indicator" HorizontalAlignment="Left">
                <Border x:Name="Fill" CornerRadius="7">
                  <Border.Background>
                    <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                      <GradientStop Color="#805610" Offset="0"/>
                      <GradientStop Color="#C48A22" Offset="0.7"/>
                      <GradientStop Color="#EBC15A" Offset="1"/>
                    </LinearGradientBrush>
                  </Border.Background>
                </Border>
                <Border CornerRadius="7">
                  <Border.Background>
                    <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                      <GradientStop Color="#66FFFFFF" Offset="0"/>
                      <GradientStop Color="#00FFFFFF" Offset="0.55"/>
                    </LinearGradientBrush>
                  </Border.Background>
                </Border>
                <Border x:Name="Shine" CornerRadius="7">
                  <Border.Background>
                    <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                      <LinearGradientBrush.RelativeTransform><TranslateTransform X="-1"/></LinearGradientBrush.RelativeTransform>
                      <GradientStop Color="#00FFFFFF" Offset="0.3"/>
                      <GradientStop Color="#B3FFFFFF" Offset="0.5"/>
                      <GradientStop Color="#00FFFFFF" Offset="0.7"/>
                    </LinearGradientBrush>
                  </Border.Background>
                </Border>
              </Grid>
            </Grid>
            <ControlTemplate.Triggers>
              <EventTrigger RoutedEvent="FrameworkElement.Loaded">
                <BeginStoryboard>
                  <Storyboard RepeatBehavior="Forever" Timeline.DesiredFrameRate="30">
                    <DoubleAnimation Storyboard.TargetName="Shine"
                      Storyboard.TargetProperty="(Border.Background).(Brush.RelativeTransform).(TranslateTransform.X)"
                      From="-1" To="1" Duration="0:0:1.8"/>
                  </Storyboard>
                </BeginStoryboard>
              </EventTrigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Shine" Property="Visibility" Value="Collapsed"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="10"/>
      <Setter Property="MinWidth" Value="10"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Track x:Name="PART_Track" IsDirectionReversed="True">
              <Track.Thumb>
                <Thumb>
                  <Thumb.Template>
                    <ControlTemplate TargetType="Thumb">
                      <Border Background="#C9B08C" CornerRadius="3" Margin="2,0"/>
                    </ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Row" TargetType="ListBoxItem">
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="AutomationProperties.Name" Value="{Binding Summary}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem"><ContentPresenter/></ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <DataTemplate x:Key="ReportRow">
      <Border x:Name="Frame" Padding="12,9" CornerRadius="8" Margin="0,0,6,2" ToolTip="{Binding Id}">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="34"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <Ellipse x:Name="Dot" Width="22" Height="22" HorizontalAlignment="Left" Fill="Transparent" Stroke="#D3C4B4" StrokeThickness="1.5" RenderTransformOrigin="0.5,0.5">
            <Ellipse.RenderTransform><RotateTransform/></Ellipse.RenderTransform>
          </Ellipse>
          <TextBlock x:Name="Mark" Width="22" HorizontalAlignment="Left" VerticalAlignment="Center" TextAlignment="Center"
                     FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="White"/>
          <StackPanel Grid.Column="1" VerticalAlignment="Center">
            <TextBlock x:Name="Name" Text="{Binding Title}" TextTrimming="CharacterEllipsis" FontWeight="SemiBold"/>
            <TextBlock x:Name="Detail" Text="{Binding Detail}" TextTrimming="CharacterEllipsis" FontSize="12" Foreground="{StaticResource Muted}"/>
            <TextBlock x:Name="Note" Text="{Binding Note}" TextWrapping="Wrap" FontSize="12" Foreground="{StaticResource Bad}"/>
          </StackPanel>
          <TextBlock x:Name="Status" Grid.Column="2" Text="{Binding Status}" Margin="12,0,0,0" VerticalAlignment="Center" FontSize="12" Foreground="{StaticResource Muted}"/>
        </Grid>
      </Border>
      <DataTemplate.Triggers>
        <DataTrigger Binding="{Binding Detail}" Value=""><Setter TargetName="Detail" Property="Visibility" Value="Collapsed"/></DataTrigger>
        <DataTrigger Binding="{Binding Note}" Value=""><Setter TargetName="Note" Property="Visibility" Value="Collapsed"/></DataTrigger>
        <DataTrigger Binding="{Binding State}" Value="sending">
          <Setter TargetName="Frame" Property="Background" Value="#FFEBD0"/>
          <Setter TargetName="Dot" Property="Stroke" Value="{StaticResource Primary}"/>
          <Setter TargetName="Dot" Property="StrokeThickness" Value="3"/>
          <Setter TargetName="Dot" Property="StrokeDashArray" Value="12 7"/>
          <Setter TargetName="Status" Property="Foreground" Value="{StaticResource Primary}"/>
          <DataTrigger.EnterActions>
            <BeginStoryboard>
              <Storyboard RepeatBehavior="Forever">
                <DoubleAnimation Storyboard.TargetName="Dot" Storyboard.TargetProperty="(UIElement.RenderTransform).(RotateTransform.Angle)" From="360" To="0" Duration="0:0:1"/>
              </Storyboard>
            </BeginStoryboard>
          </DataTrigger.EnterActions>
        </DataTrigger>
        <DataTrigger Binding="{Binding State}" Value="sent">
          <Setter TargetName="Dot" Property="Fill" Value="{StaticResource Good}"/>
          <Setter TargetName="Dot" Property="Stroke" Value="{StaticResource Good}"/>
          <Setter TargetName="Mark" Property="Text" Value="&#xE73E;"/>
          <Setter TargetName="Status" Property="Foreground" Value="{StaticResource Good}"/>
        </DataTrigger>
        <DataTrigger Binding="{Binding State}" Value="failed">
          <Setter TargetName="Dot" Property="Fill" Value="{StaticResource Bad}"/>
          <Setter TargetName="Dot" Property="Stroke" Value="{StaticResource Bad}"/>
          <Setter TargetName="Mark" Property="Text" Value="&#xE711;"/>
          <Setter TargetName="Status" Property="Foreground" Value="{StaticResource Bad}"/>
        </DataTrigger>
      </DataTemplate.Triggers>
    </DataTemplate>
  </Window.Resources>

  <DockPanel Background="#FFF8F2">
    <Border DockPanel.Dock="Top" Background="#F8EAD7" Padding="16,10,10,10">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
          <Button x:Name="Minimize" Style="{StaticResource CaptionButton}" Content="&#xE921;" ToolTip="מזעור" AutomationProperties.Name="מזעור"/>
          <Button x:Name="CloseMark" Style="{StaticResource CaptionButton}" Content="&#xE8BB;" ToolTip="סגירה" AutomationProperties.Name="סגירה"/>
        </StackPanel>
        <Image Source="{StaticResource Logo}" Width="40" Height="40" Margin="0,0,12,0"/>
        <StackPanel VerticalAlignment="Center">
          <TextBlock Text="אוצריא" FontSize="18" FontWeight="Bold" Foreground="{StaticResource Primary}"/>
          <TextBlock Text="שליחת דיווחים שמורים" FontSize="12" Foreground="{StaticResource Muted}"/>
        </StackPanel>
      </DockPanel>
    </Border>

    <DockPanel DockPanel.Dock="Bottom" Margin="24,12,24,20">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="Secondary" Style="{StaticResource OutlinedButton}" Content="סגור" Margin="0,0,8,0" Visibility="Collapsed"/>
        <Button x:Name="Primary" Style="{StaticResource FilledButton}" Content="השהה" MinWidth="112" IsEnabled="False"/>
      </StackPanel>
      <TextBlock x:Name="Footer" VerticalAlignment="Center" TextWrapping="Wrap" FontSize="12" Margin="0,0,16,0" Foreground="{StaticResource Muted}"/>
    </DockPanel>

    <StackPanel DockPanel.Dock="Top" Margin="24,20,24,14">
      <DockPanel>
        <TextBlock x:Name="Percent" FlowDirection="LeftToRight" DockPanel.Dock="Right" FontSize="34" FontWeight="Light" Foreground="{StaticResource Primary}" VerticalAlignment="Center" Margin="16,0,0,0"/>
        <StackPanel VerticalAlignment="Center">
          <TextBlock x:Name="Headline" Text="קורא את הדיווחים" FontSize="20" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
          <TextBlock x:Name="Subline" MinHeight="38" Margin="0,3,0,0" TextWrapping="Wrap" Foreground="{StaticResource Muted}"/>
        </StackPanel>
      </DockPanel>
      <ProgressBar x:Name="Progress" Style="{StaticResource ShinyBar}" Height="14" Minimum="0" Maximum="100" Margin="0,10,0,12" AutomationProperties.Name="התקדמות השליחה"/>
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
          <TextBlock x:Name="SentCount" FontWeight="SemiBold" Foreground="{StaticResource Good}"/>
          <TextBlock x:Name="LeftCount" Margin="16,0,0,0" Foreground="{StaticResource Muted}"/>
          <TextBlock x:Name="FailedCount" Margin="16,0,0,0" FontWeight="SemiBold" Foreground="{StaticResource Bad}"/>
        </StackPanel>
        <TextBlock x:Name="Estimate" FontWeight="SemiBold" Foreground="{StaticResource Primary}"/>
      </DockPanel>
    </StackPanel>

    <Border Margin="24,0" Padding="6,6,2,6" Background="White" BorderBrush="{StaticResource Line}" BorderThickness="1" CornerRadius="8">
      <ListBox x:Name="Reports" Background="Transparent" BorderThickness="0" Padding="0"
               ItemTemplate="{StaticResource ReportRow}" ItemContainerStyle="{StaticResource Row}"
               ScrollViewer.HorizontalScrollBarVisibility="Disabled" ScrollViewer.CanContentScroll="True"
               VirtualizingStackPanel.ScrollUnit="Pixel" AutomationProperties.Name="הדיווחים"/>
    </Border>
  </DockPanel>
</Window>
'@

function New-Row($item) {
  $status = switch ($item.State) {
    'sending' { 'שולח...' }
    'sent' { 'נשלח' }
    'failed' { 'לא נשלח' }
    default { 'ממתין' }
  }
  return [PSCustomObject]@{
    Id = $item.Id
    Title = $item.Title
    Detail = $item.Detail
    Note = $item.Note
    State = $item.State
    Status = $status
    Summary = "$($item.Title), $status"
  }
}

function Format-Remaining($seconds) {
  if ($seconds -lt 8) { return 'עוד רגע מסיימים' }
  if ($seconds -lt 50) { return "עוד כ-$([int][Math]::Ceiling($seconds / 10) * 10) שניות" }
  $minutes = [int][Math]::Ceiling($seconds / 60)
  if ($minutes -eq 1) { return 'עוד כדקה' }
  if ($minutes -eq 60) { return 'עוד כשעה' }
  if ($minutes -gt 60) { return 'עוד כ-{0}:{1:00} שעות' -f [int][Math]::Floor($minutes / 60), ($minutes % 60) }
  return "עוד כ-$minutes דקות"
}

function Set-Phase($phase, $headline, $subline) {
  $ui.Phase = $phase
  $ui.Headline.Text = $headline
  $ui.Subline.Text = $subline
}

function Set-Buttons($primary, $showClose) {
  $ui.Primary.Content = $primary
  $ui.Primary.IsEnabled = $true
  $ui.Secondary.Visibility = if ($showClose) { 'Visible' } else { 'Collapsed' }
}

function Set-Progress {
  $total = $s.Items.Count
  $value = if ($total) { 100.0 * $s.Sent / $total } else { 100.0 }
  if ($value -ne $ui.Value) {
    $ui.Value = $value
    $animation = New-Object Windows.Media.Animation.DoubleAnimation($value, (New-Object Windows.Duration([TimeSpan]::FromMilliseconds(600))))
    $animation.EasingFunction = New-Object Windows.Media.Animation.CubicEase
    $ui.Progress.BeginAnimation([Windows.Controls.Primitives.RangeBase]::ValueProperty, $animation)
    $ui.Window.TaskbarItemInfo.ProgressValue = $value / 100
  }
  $ui.Percent.Text = "$([int][Math]::Floor($value))%"
  $ui.SentCount.Text = "נשלחו $($s.Sent)"
  $ui.LeftCount.Text = "נותרו $($total - $s.Sent - $s.Failed)"
  $ui.FailedCount.Text = if ($s.Failed) { "לא נשלחו $($s.Failed)" } else { '' }
  $ui.Footer.Text = if ($s.CanEdit) { 'כל דיווח שנשלח נמחק מיד מהקובץ.' } else { 'אי אפשר למחוק מהקובץ את מה שנשלח, כי הוא מוגן מפני כתיבה. ניתן להריץ קובץ זה שוב בבטחה - דיווח שכבר נשלח מסונן אוטומטית בשרת ולא יישלח פעמיים.' }
}

function Start-WindowSending {
  for ($i = 0; $i -lt $s.Items.Count; $i++) {
    $item = $s.Items[$i]
    if ($item.State -eq 'failed' -or $item.State -eq 'sending') {
      $item.State = 'pending'
      $item.Note = ''
      $ui.Rows[$i] = New-Row $item
    }
  }
  $s.Failed = 0
  $ui.Progress.IsEnabled = $true
  $ui.Window.TaskbarItemInfo.ProgressState = 'Normal'
  Set-Phase 'running' 'מתחילים בשליחה' ''
  Set-Buttons 'השהה' $false
  $ui.Worker = Start-Sending
}

function Complete-Sending {
  $problem = ''
  try { [void]$ui.Worker.Shell.EndInvoke($ui.Worker.Handle) } catch { $problem = $_.Exception.GetBaseException().Message }
  $ui.Worker.Shell.Dispose()
  $ui.Worker = $null
  $ui.Estimate.Text = ''
  $ui.Progress.IsEnabled = $false
  if ($ui.Closing) { $ui.Window.Close(); return }
  $failed = $ui.Rows | Where-Object { $_.State -eq 'failed' } | Select-Object -First 1
  if ($failed) { $ui.Reports.ScrollIntoView($failed) }
  $left = Get-LeftText ($s.Items.Count - $s.Sent)
  $ui.Window.TaskbarItemInfo.ProgressState = 'Paused'
  if ($problem) {
    Set-Phase 'stopped' 'השליחה נעצרה' $problem
    Set-Buttons 'המשך' $true
  } elseif ($s.Outcome -eq 'paused') {
    Set-Phase 'stopped' 'השליחה מושהית' "$left אפשר להמשיך עכשיו, או לסגור ולהפעיל את הקובץ שוב אחר כך."
    Set-Buttons 'המשך' $true
  } elseif ($s.Outcome -eq 'offline') {
    Set-Phase 'stopped' 'אין תשובה מהשרת' "$left כדאי לבדוק את החיבור לאינטרנט וללחוץ על המשך."
    Set-Buttons 'המשך' $true
  } elseif ($s.Failed -gt 0) {
    $ui.Window.TaskbarItemInfo.ProgressState = 'Error'
    Set-Phase 'stopped' "נשלחו $($s.Sent) מתוך $($s.Items.Count)" "$left אפשר לנסות שוב עכשיו, או לסגור ולהפעיל את הקובץ שוב אחר כך."
    Set-Buttons 'נסה שוב' $true
  } else {
    $ui.Window.TaskbarItemInfo.ProgressState = 'None'
    $done = if ($s.CanEdit) { 'תודה! הדיווחים נמחקו מהקובץ, ואין בו עוד צורך.' } else { 'תודה! אין עוד צורך בקובץ.' }
    Set-Phase 'finished' 'כל הדיווחים נשלחו' $done
    Set-Buttons 'סגור' $false
  }
}

function Update-Window {
  $message = $null
  while ($s.Events.TryDequeue([ref]$message)) {
    $ui.Rows[$message.Index] = New-Row $s.Items[$message.Index]
    if ($message.State -eq 'sending' -and -not $ui.Reports.IsMouseOver) {
      $ui.Reports.ScrollIntoView($ui.Rows[$message.Index])
    }
  }
  Set-Progress
  if ($null -eq $ui.Worker) { return }
  if ($ui.Worker.Handle.IsCompleted -and $s.Events.IsEmpty) { Complete-Sending; return }
  $now = $s.Clock.Elapsed.TotalSeconds
  if ($ui.Phase -eq 'running' -and $s.Current -ge 0) {
    if ($s.WaitUntil -gt 0) {
      $wait = [int][Math]::Max(1, [Math]::Ceiling($s.WaitUntil - $now))
      Set-Phase 'running' 'הפסקה קצרה' "השרת מקבל עד $($s.Limit) דיווחים בדקה מכל סוג. השליחה תמשיך מעצמה בעוד $wait שניות."
    } else {
      Set-Phase 'running' "שולח דיווח $($s.Current + 1) מתוך $($s.Items.Count)" $s.Items[$s.Current].Title
    }
    $remaining = [Math]::Max(0, $s.FinishAt - $now)
    $text = Format-Remaining $remaining
    if ($remaining -ge 50) { $text += " (סיום בערך ב-$([DateTime]::Now.AddSeconds($remaining).ToString('HH:mm')))" }
    $ui.Estimate.Text = $text
  }
}

function Set-WindowIcon {
  $visual = New-Object Windows.Media.DrawingVisual
  $context = $visual.RenderOpen()
  $context.DrawImage($ui.Window.FindResource('Logo'), (New-Object Windows.Rect(0, 0, 64, 64)))
  $context.Close()
  $bitmap = New-Object Windows.Media.Imaging.RenderTargetBitmap(64, 64, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
  $bitmap.Render($visual)
  $ui.Window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create($bitmap)
}

function Request-Stop {
  $s.Stop = $true
  $ui.Primary.IsEnabled = $false
  $ui.Estimate.Text = ''
  Set-Phase 'stopping' 'עוצרים' 'מסיימים את הדיווח שכבר בדרך לשרת.'
}

$ui = @{ Phase = ''; Value = -1; Worker = $null; Closing = $false; Shown = $false }
try {
  Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
  $ui.Window = [Windows.Markup.XamlReader]::Parse($xaml)
  foreach ($name in 'Minimize', 'CloseMark', 'Primary', 'Secondary', 'Footer', 'Percent', 'Headline', 'Subline', 'Progress', 'SentCount', 'LeftCount', 'FailedCount', 'Estimate', 'Reports') {
    $ui[$name] = $ui.Window.FindName($name)
  }
  $ui.Window.Height = [Math]::Min($ui.Window.Height, [Windows.SystemParameters]::WorkArea.Height)

  $ui.Rows = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
  $ui.Reports.ItemsSource = $ui.Rows
  $ui.Timer = New-Object Windows.Threading.DispatcherTimer
  $ui.Timer.Interval = [TimeSpan]::FromMilliseconds(150)
  $ui.Timer.Add_Tick({ Update-Window })

  $ui.Minimize.Add_Click({ $ui.Window.WindowState = 'Minimized' })
  $ui.CloseMark.Add_Click({ $ui.Window.Close() })
  $ui.Secondary.Add_Click({ $ui.Window.Close() })
  $ui.Primary.Add_Click({
    if ($ui.Phase -eq 'running') { Request-Stop }
    elseif ($ui.Phase -eq 'stopped') { Start-WindowSending }
    elseif ($ui.Phase -eq 'finished') { $ui.Window.Close() }
  })
  # סגירה באמצע ממתינה לסיום הדיווח הנוכחי; סגירה שנייה יוצאת מיד.
  $ui.Window.Add_Closing({
    param($source, $closing)
    if ($null -ne $ui.Worker -and -not $ui.Closing) {
      $closing.Cancel = $true
      $ui.Closing = $true
      Request-Stop
    }
  })
  $ui.Window.Add_ContentRendered({
    $ui.Shown = $true
    # התהליך מתחיל מוסתר, ולכן בלי זה החלון עלול להיפתח מאחורי חלונות אחרים.
    $ui.Window.Topmost = $true
    [void]$ui.Window.Activate()
    $ui.Window.Topmost = $false
    Set-WindowIcon
    try {
      Open-ReportFile
      Read-ReportIndex
    } catch {
      Set-Phase 'finished' 'אי אפשר לקרוא את הקובץ' $_.Exception.GetBaseException().Message
      Set-Buttons 'סגור' $false
      return
    }
    foreach ($item in $s.Items) { $ui.Rows.Add((New-Row $item)) }
    Set-Progress
    if ($s.Items.Count -eq 0) {
      Set-Phase 'finished' 'אין דיווחים לשליחה' 'כל הדיווחים שהיו בקובץ כבר נשלחו, ואין בו עוד צורך.'
      Set-Buttons 'סגור' $false
      return
    }
    Start-WindowSending
    $ui.Timer.Start()
  })
  [void]$ui.Window.ShowDialog()
} catch {
  # בלי WPF השליחה עוברת למסוף גלוי, ולא נעלמת עם החלון המוסתר.
  if (-not $ui.Shown) {
    $env:OTZARIA_REPORTS_MODE = 'console'
    $env:OTZARIA_REPORTS_HOLD = '1'
    $env:OTZARIA_REPORTS_STYLE = ''
    # הנתיב מגיע מהסביבה, כך שתווים מיוחדים בשם התיקייה לא נשברים.
    Start-Process -FilePath $env:ComSpec -ArgumentList '/d /c ""%OTZARIA_REPORTS_FILE%""'
  }
}
if ($s.Stream) { $s.Stream.Close() }
[Environment]::Exit([int]($s.Sent -lt $s.Items.Count))
#OTZARIA_REPORTS_DATA
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000001","title":"שולחן ערוך, אורח חיים","detail":"סימן רעא, סעיף ד","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":false}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000001","sender_email":"demo@example.com","subject":"דיווח על טעות: שולחן ערוך, אורח חיים","book_title":"שולחן ערוך, אורח חיים","current_ref":"סימן רעא, סעיף ד","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000002","title":"משנה ברורה","detail":"סימן שיח, ס\"ק כז","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":false}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000002","sender_email":"demo@example.com","subject":"הצעת תיקון: משנה ברורה","book_title":"משנה ברורה","current_ref":"סימן שיח, ס\"ק כז","line_number":3,"selected_text":"שגיאה","error_details":"דיווח להדגמה בלבד\n\n--- הצעת תיקון ---\nמקור: שגיאה\nמוצע: תיקון","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z","schema_version":2,"report_kind":"text_correction","content_digest":"2f0fc68fc3a4c8eb7e068e7a10179621703e11b3862d2c0504fdc2ebf0cba678","location":{"line_index":2,"book_id":1,"library_build_id":"27","he_ref":"סימן שיח, ס\"ק כז"},"source_hint":{"source_folder":"","library_relative_path":"","repo_path":null},"client":{"app_version":"1.0.0","platform":"windows"},"correction":{"original_line":"שורה עם שגיאה להדגמה","original_selection":"שגיאה","selection_offset":{"unit":"utf16_code_units","start":8,"end":13},"proposed_text":"תיקון","context_before":"שורה עם ","context_after":" להדגמה"}}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000003","title":"ספר המקור","detail":"ספר המקור א","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":true}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000003","sender_email":"reporter@example.com","subject":"הצעת יעד מדויק לקישור","book_title":"ספר המקור","current_ref":"ספר המקור א","line_number":12,"selected_text":"ברכות ב א","error_details":"הקישור מפנה לפסקה הבאה.","context_text":"ראה ברכות","file_path":"אוצריא/ספר המקור.txt","source_folder":"sefaria","library_version":"27","created_at":"2026-12-02T12:00:00.000Z","schema_version":2,"report_kind":"link_target","content_digest":"145c9054c32170ecf095d22218bf9f8fd7a60abcc4893b9d9f962999f3b8e851","location":{"line_index":11,"book_id":42,"library_build_id":"27","he_ref":"ספר המקור א"},"source_hint":{"source_folder":"sefaria","library_relative_path":"אוצריא/ספר המקור.txt","repo_path":null},"client":{"app_version":"test","platform":"linux"},"link_context":{"version":1,"line_index_base":1,"sourceBook":{"id":42,"title":"ספר המקור","source":"o","categoryId":7,"versionTitle":"מהדורה א","fileType":"txt","filePath":"אוצריא/ספר המקור.txt","externalLibraryId":null},"sourceLines":{"first":12,"last":13},"sourceReference":"ספר המקור א","sourceText":"<b>ראה</b> ברכות &amp; 😀","readerReference":null,"linkedText":"ברכות ב א","targetBook":{"id":99,"title":"ברכות","path":"אוצריא/תלמוד/ברכות.txt","source":"o","categoryId":8,"fileType":"txt"},"targetLines":{"first":50,"last":53,"heRef":"ברכות ב א","heRefEnd":"ברכות ב ב"},"connectionType":"LINKER","anchor":{"start":4,"end":9,"label":"ברכות","offsetsAreRaw":false,"unit":"utf16_code_units","coordinate_space":"visible_text_with_notes","spans":[{"start":4,"end":9,"label":"ברכות"},{"start":40,"end":45,"label":"ברכות"}]},"targetAnchor":{"start":3,"end":8,"unit":"utf16_code_units","coordinate_space":"visible_text_with_notes"},"legacySpan":{"start":null,"end":null,"unit":"utf16_code_units","coordinate_space":"raw_text"},"selectedAnchorIndex":null},"proposed_target":"ברכות ב ע״א, הפסקה המתחילה ״מאימתי״"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000004","title":"בבא מציעא","detail":"דף נט עמוד ב","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":false}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000004","sender_email":"demo@example.com","subject":"דיווח על טעות: בבא מציעא","book_title":"בבא מציעא","current_ref":"דף נט עמוד ב","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000005","title":"רמב\"ם, הלכות שבת","detail":"פרק ב, הלכה ג","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":false}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000005","sender_email":"demo@example.com","subject":"הצעת תיקון: רמב\"ם, הלכות שבת","book_title":"רמב\"ם, הלכות שבת","current_ref":"פרק ב, הלכה ג","line_number":3,"selected_text":"שגיאה","error_details":"דיווח להדגמה בלבד\n\n--- הצעת תיקון ---\nמקור: שגיאה\nמוצע: נוסח מתוקן","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z","schema_version":2,"report_kind":"text_correction","content_digest":"cab4f742ada609501b6114ccbb1fe4561735256ce4b67effbcba37929fe86506","location":{"line_index":2,"book_id":1,"library_build_id":"27","he_ref":"פרק ב, הלכה ג"},"source_hint":{"source_folder":"","library_relative_path":"","repo_path":null},"client":{"app_version":"1.0.0","platform":"windows"},"correction":{"original_line":"שורה עם שגיאה להדגמה","original_selection":"שגיאה","selection_offset":{"unit":"utf16_code_units","start":8,"end":13},"proposed_text":"נוסח מתוקן","context_before":"שורה עם ","context_after":" להדגמה"}}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000006","title":"חידושי הרשב\"א על גיטין","detail":"דף לג עמוד א","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":false}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000006","sender_email":"demo@example.com","subject":"דיווח על טעות: חידושי הרשב\"א על גיטין","book_title":"חידושי הרשב\"א על גיטין","current_ref":"דף לג עמוד א","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000007","title":"ספר החינוך","detail":"מצוה תקמו","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":false}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000007","sender_email":"demo@example.com","subject":"הצעת תיקון: ספר החינוך","book_title":"ספר החינוך","current_ref":"מצוה תקמו","line_number":3,"selected_text":"שגיאה","error_details":"דיווח להדגמה בלבד\n\n--- הצעת תיקון ---\nמקור: שגיאה\nמוצע: (מחיקה)","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z","schema_version":2,"report_kind":"text_correction","content_digest":"2e10e298b881167600d2031da4ad787809627700c16daa59e902a2662bc90411","location":{"line_index":2,"book_id":1,"library_build_id":"27","he_ref":"מצוה תקמו"},"source_hint":{"source_folder":"","library_relative_path":"","repo_path":null},"client":{"app_version":"1.0.0","platform":"windows"},"correction":{"original_line":"שורה עם שגיאה להדגמה","original_selection":"שגיאה","selection_offset":{"unit":"utf16_code_units","start":8,"end":13},"proposed_text":"","context_before":"שורה עם ","context_after":" להדגמה"}}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000008","title":"מסילת ישרים","detail":"פרק יא","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":false}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000008","sender_email":"demo@example.com","subject":"דיווח על טעות: מסילת ישרים","book_title":"מסילת ישרים","current_ref":"פרק יא","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000009","title":"ירושלמי ברכות","detail":"פרק ט, הלכה ה","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":false}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000009","sender_email":"demo@example.com","subject":"הצעת תיקון: ירושלמי ברכות","book_title":"ירושלמי ברכות","current_ref":"פרק ט, הלכה ה","line_number":3,"selected_text":"שגיאה","error_details":"דיווח להדגמה בלבד\n\n--- הצעת תיקון ---\nמקור: שגיאה\nמוצע: (ללא הצעה)","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z","schema_version":2,"report_kind":"text_correction","content_digest":"2cb2407d0f807af7bc34707e337e3b175e0692a54532e3470790d70974e40dfb","location":{"line_index":2,"book_id":1,"library_build_id":"27","he_ref":"פרק ט, הלכה ה"},"source_hint":{"source_folder":"","library_relative_path":"","repo_path":null},"client":{"app_version":"1.0.0","platform":"windows"},"correction":{"original_line":"שורה עם שגיאה להדגמה","original_selection":"שגיאה","selection_offset":{"unit":"utf16_code_units","start":8,"end":13},"proposed_text":null,"context_before":"שורה עם ","context_after":" להדגמה"}}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000010","title":"תהלים","detail":"פרק קיט, פסוק קה","endpoint":"http://localhost:47832/reportingerrors","images":0,"link":false}
{"report_id":"b7e41c52-9a0d-4f36-8c1e-000000000010","sender_email":"demo@example.com","subject":"דיווח על טעות: תהלים","book_title":"תהלים","current_ref":"פרק קיט, פסוק קה","line_number":12,"selected_text":"","error_details":"דיווח להדגמה בלבד","context_text":"","file_path":"","source_folder":"","library_version":"unknown","created_at":"2026-12-27T10:00:00.000Z"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000011","title":"החיפוש נתקע אחרי החלפת חלון","detail":"דיווח על התוכנה","endpoint":"http://localhost:47832/app-reports","images":0,"link":false}
{"schema":1,"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000011","type":"bug","trigger":"manual","title":"החיפוש נתקע אחרי החלפת חלון","description":"דיווח להדגמה בלבד","reporterEmail":"demo@example.com","appVersion":"1.0.0","platform":"windows","createdAt":"2026-12-27T10:00:00.000Z","attachments":{"images":[{"fileName":"צילום מסך.png","mimeType":"image/png","data":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"}]}}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000012","title":"אוצריא נסגרה במפתיע","detail":"דיווח על התוכנה","endpoint":"http://localhost:47832/app-reports","images":0,"link":false}
{"schema":1,"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000012","type":"crash","trigger":"crash_prompt","title":"אוצריא נסגרה במפתיע","description":"דיווח להדגמה בלבד","reporterEmail":"demo@example.com","appVersion":"1.0.0","platform":"windows","createdAt":"2026-12-27T10:00:00.000Z","attachments":{"minidump":{"fileName":"demo.dmp","data":"H4sIAAAAAAAAA/N18Q3QTUnNzQcArssGgwkAAAA="}}}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000013","title":"פתיחת ספר גדול איטית","detail":"דיווח על התוכנה","endpoint":"http://localhost:47832/app-reports","images":0,"link":false}
{"schema":1,"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000013","type":"performance","trigger":"manual","title":"פתיחת ספר גדול איטית","description":"דיווח להדגמה בלבד","reporterEmail":"demo@example.com","appVersion":"1.0.0","platform":"windows","createdAt":"2026-12-27T10:00:00.000Z"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000014","title":"קיצור מקשים לסימניות","detail":"דיווח על התוכנה","endpoint":"http://localhost:47832/app-reports","images":0,"link":false}
{"schema":1,"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000014","type":"suggestion","trigger":"manual","title":"קיצור מקשים לסימניות","description":"דיווח להדגמה בלבד","reporterEmail":"demo@example.com","appVersion":"1.0.0","platform":"windows","createdAt":"2026-12-27T10:00:00.000Z"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000015","title":"לוח שיעורים","detail":"דיווח על תוסף","endpoint":"http://localhost:47832/plugin-reports","images":2,"link":false}
{"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000015","pluginUid":"demo-plugin","pluginName":"לוח שיעורים","pluginVersion":"1.0","reportType":"bug","details":"דיווח להדגמה בלבד","platform":"windows","attachments":{"images":[{"fileName":"צילום מסך.png","mimeType":"image/png","data":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"},{"fileName":"צילום מסך.png","mimeType":"image/png","data":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"}]}}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000016","title":"דף יומי","detail":"דיווח על תוסף","endpoint":"http://localhost:47832/plugin-reports","images":0,"link":false}
{"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000016","pluginUid":"demo-plugin","pluginName":"דף יומי","pluginVersion":"1.0","reportType":"crash","details":"דיווח להדגמה בלבד","platform":"windows"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000017","title":"מילון ארמי","detail":"דיווח על תוסף","endpoint":"http://localhost:47832/plugin-reports","images":0,"link":false}
{"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000017","pluginUid":"demo-plugin","pluginName":"מילון ארמי","pluginVersion":"1.0","reportType":"content","details":"דיווח להדגמה בלבד","platform":"windows"}
#{"id":"b7e41c52-9a0d-4f36-8c1e-000000000018","title":"מחשבון זמנים","detail":"דיווח על תוסף","endpoint":"http://localhost:47832/plugin-reports","images":0,"link":false}
{"reportId":"b7e41c52-9a0d-4f36-8c1e-000000000018","pluginUid":"demo-plugin","pluginName":"מחשבון זמנים","pluginVersion":"1.0","reportType":"other","details":"דיווח להדגמה בלבד","platform":"windows"}
