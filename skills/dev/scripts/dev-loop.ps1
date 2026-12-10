<#
.SYNOPSIS
  loop 判定的原生 PowerShell 执行载体，逐分支对齐 loop/scripts/loop.sh。
.DESCRIPTION
  仅在 Windows 且 PATH 无 bash 时使用；有 bash 时一律走 loop.sh。
  规则唯一来源是 loop.sh：改判据先改 loop.sh，再同步本脚本，不要在两处各自发明规则。
.EXAMPLE
  pwsh -File dev-loop.ps1 -Command decide -Metric 123.4 -Goal perf
  pwsh -File dev-loop.ps1 -Command next
  pwsh -File dev-loop.ps1 -Command record -Iter 1 -Verdict keep -Metric 123.4 -Goal perf -Note '换算法' -Hyp 'A' -Commit 'abc1234'
  pwsh -File dev-loop.ps1 -Command revert
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [ValidateSet('best', 'decide', 'next', 'record', 'revert')]
  [string]$Command,
  [string]$Root = '.',
  [string]$Metric = 'NA',
  [string]$Goal = 'feature',
  [int]$Iter = 0,
  [string]$Verdict = 'unknown',
  [string]$Gate = 'PASS',
  [string]$Note = '',
  [string]$Hyp = '',
  [string]$NextHint = '',
  [string]$Rollback = '',
  [string]$Commit = ''
)

$ErrorActionPreference = 'Stop'

# 配置来源：.dev/loop.conf。默认值与 loop.sh 的 cfg_load 及 init 模板一致，
# 由 scripts/parity-test.sh 对拍保证；不要在此写行号锚点（loop.sh 一改行号就静默漂移）。
$cfg = @{
  METRIC_DIRECTION    = 'lower'
  METRIC_EPSILON_PCT  = '1.0'
  METRIC_TARGET       = ''
  MAX_ITERATIONS      = '5'
  MAX_NO_IMPROVE      = '2'
  MAX_GATE_FAILURES   = '3'
  KEEP_ON_FLAT        = '1'
  METRIC_NAME         = 'ns_per_op'
  AUDIT_BYPASS        = '0'
}
$confPath = Join-Path $Root '.dev/loop.conf'
if (Test-Path $confPath) {
  Get-Content $confPath | ForEach-Object {
    $line = ($_ -split '#', 2)[0]
    if ($line -match '^\s*([A-Z_]+)\s*=\s*(.*?)\s*$') {
      $cfg[$Matches[1]] = $Matches[2].Trim().Trim('"')
    }
  }
}
$dir    = $cfg['METRIC_DIRECTION']
$eps    = [double]$cfg['METRIC_EPSILON_PCT']
$target = $cfg['METRIC_TARGET']

$resultsPath = Join-Path $Root '.dev/results.tsv'
$rows = @()
if (Test-Path $resultsPath) {
  $rows = @(Import-Csv -Path $resultsPath -Delimiter "`t" | Where-Object { $_.iter -match '^\d+$' -or $_.verdict -eq 'baseline' })
}

function Test-IsNumber([string]$s) { return $s -match '^-?\d+\.?\d*$' }

function Test-HasBaseline { return @($rows | Where-Object { $_.verdict -eq 'baseline' }).Count -gt 0 }

function Get-Best {
  # 与 best_metric 一致：baseline/keep 且数值，含 baseline=NA 之外的数值基线
  $nums = @($rows | Where-Object {
    ($_.verdict -eq 'baseline' -or $_.verdict -eq 'keep') -and (Test-IsNumber $_.metric)
  } | ForEach-Object { [double]$_.metric })
  if ($nums.Count -eq 0) { return $null }
  if ($dir -eq 'higher') { return ($nums | Measure-Object -Maximum).Maximum }
  return ($nums | Measure-Object -Minimum).Minimum
}

function Get-Consecutive([string]$want) {
  $count = 0
  for ($i = $rows.Count - 1; $i -ge 0; $i--) {
    if ($rows[$i].verdict -eq $want) { $count++ } else { break }
  }
  return $count
}

function Get-RoundsDone {
  $nums = @($rows | Where-Object {
    $_.iter -match '^\d+$' -and [int]$_.iter -gt 0 -and $_.verdict -ne 'baseline'
  } | ForEach-Object { [int]$_.iter })
  if ($nums.Count -eq 0) { return 0 }
  return ($nums | Measure-Object -Maximum).Maximum
}

function Get-Doom {
  # 与 doom_detect 一致：末尾窗口 6 条非 keep/baseline 行，取 hyp 或 note 为 key
  $keys = @()
  foreach ($r in $rows) {
    if ($r.verdict -eq 'keep' -or $r.verdict -eq 'baseline') { continue }
    $key = $r.note
    if ($r.asi -and $r.asi -match '^hyp=([^|]*)') { $key = $Matches[1] }
    $key = ($key -replace '^\s+|\s+$', '' -replace '\s+', ' ')
    if ($key) { $keys += $key }
  }
  if ($keys.Count -eq 0) { return '' }
  $start = [Math]::Max(0, $keys.Count - 6)
  for ($i = $start; $i -lt $keys.Count; $i++) {
    for ($j = $i + 1; $j -lt $keys.Count; $j++) {
      if ($keys[$i] -eq $keys[$j]) {
        if ($j -eq $i + 1) { return "repeat`t$($keys[$i])" }
        return "oscillate`t$($keys[$i])"
      }
    }
  }
  return ''
}

function Test-Improved([double]$n, [double]$b) {
  if ($dir -eq 'lower') { return $n -le ($b * (1 - $eps / 100)) }
  return $n -ge ($b * (1 + $eps / 100))
}

function Test-HitTarget([double]$m) {
  if ([string]::IsNullOrEmpty($target)) { return $false }
  if ($dir -eq 'higher') { return $m -ge [double]$target }
  return $m -le [double]$target
}

function Clean-Field([string]$s) {
  return ($s -replace '[\t\r\n]', ' ')
}

function Get-Asi {
  $parts = @()
  if ($Hyp)      { $parts += 'hyp=' +     ($Hyp      -replace '\|', '/') }
  if ($NextHint) { $parts += 'next=' +    ($NextHint -replace '\|', '/') }
  if ($Rollback) { $parts += 'rollback=' + ($Rollback -replace '\|', '/') }
  return ($parts -join '|')
}

function Get-Delta([string]$m, $b) {
  if ($null -eq $b -or -not (Test-IsNumber $m) -or $m -eq 'NA' -or $m -eq 'SKIP') { return '-' }
  $o = [double]$b
  if ($o -eq 0) { return '0.00' }
  return ('{0:F2}' -f (([double]$m - $o) / $o * 100))
}

function Ensure-Header {
  if (-not (Test-Path $resultsPath)) {
    $dirName = Split-Path -Parent $resultsPath
    if ($dirName -and -not (Test-Path $dirName)) { New-Item -ItemType Directory -Force -Path $dirName | Out-Null }
    $header = "iter`tverdict`tmetric`tdelta_pct`tgate`tgoal`tnote`tts`tasi`tcommit`n"
    # PS 5.1 的 Out-File -Encoding utf8 会写 BOM，用无 BOM 编码建表头
    $enc = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($resultsPath, $header, $enc)
  }
}

function Write-Row([string]$v, [string]$m, [string]$cmt = '') {
  Ensure-Header
  $b = Get-Best
  $delta = Get-Delta $m $b
  $ts = Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'
  $line = "$Iter`t$v`t$m`t$delta`t$Gate`t$Goal`t$(Clean-Field $Note)`t$ts`t$(Get-Asi)`t$cmt`n"
  # 与 loop.sh 一致：无 BOM UTF-8 + LF，避免 CRLF 混入末列
  $enc = New-Object System.Text.UTF8Encoding($false)
  [IO.File]::AppendAllText($resultsPath, $line, $enc)
  Write-Host "已记录 iter=$Iter verdict=$v metric=$m delta=$delta% goal=$Goal"
}

switch ($Command) {
  'best' {
    $b = Get-Best
    if ($null -ne $b) { Write-Output $b }
  }

  'decide' {
    if ($Metric -ne 'NA' -and $Metric -ne 'SKIP' -and -not (Test-IsNumber $Metric)) {
      # 诊断写 stderr，stdout 首行只放 verdict——调用方按首行取判定，
      # 写 stdout 会让 "INVALID" 被警告文本顶掉（parity-test.sh 覆盖此例）
      [Console]::Error.WriteLine("指标 '$Metric' 不是数值。检查 gate 的指标抽取逻辑，不要重试同一条命令。")
      Write-Output 'INVALID'
      exit 2
    }
    if (-not (Test-HasBaseline)) { Write-Output 'BASELINE'; return }
    if ($Metric -eq 'NA' -or $Metric -eq 'SKIP') { Write-Output 'KEEP'; return }

    $b = Get-Best
    if ($null -eq $b) { Write-Output 'KEEP'; return }
    $m = [double]$Metric
    if (Test-HitTarget $m) { Write-Output 'KEEP'; return }
    if (Test-Improved $m $b) { Write-Output 'KEEP'; return }

    $flatKeep = $cfg['KEEP_ON_FLAT'] -eq '1'
    if ($Goal -eq 'perf' -and $flatKeep) { Write-Output 'REVERT'; return }
    if ($flatKeep) { Write-Output 'KEEP'; return }
    Write-Output 'REVERT'
  }

  'next' {
    if (-not (Test-Path $resultsPath)) { Write-Output 'CONTINUE 1'; return }

    $b = Get-Best
    if (-not [string]::IsNullOrEmpty($target) -and $null -ne $b) {
      if (Test-HitTarget ([double]$b)) { Write-Output 'STOP:target'; return }
    }
    if ((Get-Consecutive 'revert') -ge [int]$cfg['MAX_NO_IMPROVE']) { Write-Output 'STOP:no_improve'; return }
    if ((Get-Consecutive 'gatefail') -ge [int]$cfg['MAX_GATE_FAILURES']) { Write-Output 'STOP:gate_failures'; return }

    $doom = Get-Doom
    if ($doom) {
      $kind, $key = $doom -split "`t", 2
      if ($kind -eq 'repeat') { Write-Warning "同一假设重复：$key。停止重复，换结构性不同的方向。" }
      else { Write-Warning "假设震荡（A→B→A）：$key。停止往返，换结构性不同的方向。" }
      Write-Output 'STOP:doom_loop'; return
    }

    $doneN = Get-RoundsDone
    if ($doneN -ge [int]$cfg['MAX_ITERATIONS']) { Write-Output 'STOP:max_rounds'; return }
    Write-Output "CONTINUE $($doneN + 1)"
  }

  'record' {
    if ($cfg['AUDIT_BYPASS'] -ne '1') {
      if ($Iter -gt 0 -and -not (Test-HasBaseline)) {
        throw '账本审计未通过：iter>0 先于 baseline 出现，先 loop baseline'
      }
      if ($Verdict -eq 'keep' -and $Metric -ne 'NA' -and $Metric -ne 'SKIP' -and -not (Test-IsNumber $Metric)) {
        throw '账本审计未通过：keep 行指标非数值'
      }
    }
    Write-Row $Verdict $Metric ''
  }

  'revert' {
    # 只回滚代码，保留 .dev / .arch.json / tasks 三类过程资产
    $keepArgs = @('-qfd', '-e', '.dev', '-e', '.arch.json', '-e', 'tasks')
    $extra = Join-Path $Root '.dev/revert-keep'
    if (Test-Path $extra) {
      Get-Content $extra | ForEach-Object {
        $p = $_.Trim()
        if (-not $p -or $p.StartsWith('#')) { return }
        if ($p.Contains('..')) { throw "revert-keep 路径不能含 '..': $p" }
        $keepArgs += @('-e', $p)
      }
    }
    Push-Location $Root
    try {
      git reset -q --hard HEAD
      if ($LASTEXITCODE -ne 0) { throw 'git reset --hard 失败' }
      git clean @keepArgs
      if ($LASTEXITCODE -ne 0) { throw 'git clean 失败' }
    } finally {
      Pop-Location
    }
    Write-Host '已回滚到上一个 keep 状态（.dev / .arch.json / tasks/ 保留）'
  }
}
