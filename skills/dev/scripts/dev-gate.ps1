<#
.SYNOPSIS
  Go 门禁的原生 PowerShell 执行载体，判据与 go-gate/scripts/gate.sh 一致。
.DESCRIPTION
  仅在 Windows 且 PATH 无 bash 时使用；有 bash 时一律走 gate.sh。
  规则唯一来源是 gate.sh：改判据先改 gate.sh，再同步本脚本，不要在两处各自发明规则。
.EXAMPLE
  pwsh -File dev-gate.ps1 -SkillsRoot 'D:\code\skillforge' -Base origin/master
  pwsh -File dev-gate.ps1 -SkillsRoot <SR> -BenchPattern '^BenchmarkFoo$' -MetricName ns_per_op -LockDir <repo>\.dev\bench.lock
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$SkillsRoot,
  [string]$Base = 'origin/master',
  [string]$BenchPattern = '',
  [string]$MetricName = '',
  [string]$LockDir = '',
  [int]$LockTimeoutSec = 1200,
  [string]$LogDir = '',
  [switch]$AllowModChanges,
  [switch]$SkipLint,
  [switch]$NativeArch
)

$ErrorActionPreference = 'Stop'

function Assert-Exit([string]$what) {
  if ($LASTEXITCODE -ne 0) { throw "$what 失败（exit=$LASTEXITCODE）" }
}

function Write-Log([string]$label, [string]$path, [scriptblock]$body) {
  Write-Host "  [$label]"
  & $body 2>&1 | Tee-Object -FilePath $path
  Assert-Exit $label
}

if (-not (Test-Path '.git')) { throw '请在仓库根目录执行 dev-gate.ps1' }

if ([string]::IsNullOrWhiteSpace($LogDir)) {
  $LogDir = Join-Path '.dev' ("gate/" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

# 1. 依赖守卫：go.mod / go.sum 不得擅自变更（与 gate.sh 的 mod_guard 同判据）
if ($AllowModChanges) {
  Write-Host '  [ OK ] mod_guard (已显式放行 -AllowModChanges)'
} else {
  git diff --quiet -- go.mod go.sum
  if ($LASTEXITCODE -ne 0) {
    throw 'go.mod/go.sum 变更未获批准；确属预期才用 -AllowModChanges 放行'
  }
  Write-Host '  [ OK ] mod_guard'
}

# 2-3. 编译与静态检查
Write-Log 'build' (Join-Path $LogDir 'build.log') { go build ./... }
Write-Log 'vet'   (Join-Path $LogDir 'vet.log')   { go vet ./... }

# 6. 单元测试
Write-Log 'test' (Join-Path $LogDir 'test.log') { go test ./... }

# 8. lint（未安装则跳过，报告里写"未判定 lint"）
if ($SkipLint) {
  Write-Host '  [SKIP] lint (调用方指定 -SkipLint)'
} elseif (Get-Command golangci-lint -ErrorAction SilentlyContinue) {
  Write-Log 'lint' (Join-Path $LogDir 'lint.log') {
    golangci-lint run --new-from-rev=$Base ./...
  }
} else {
  Write-Host '  [SKIP] lint (未安装 golangci-lint；报告写"未判定 lint")'
}

# 架构判定：Python 跨平台，与 gate.sh 共用同一个 check-arch.py
$archScript = Join-Path $SkillsRoot 'go-gate/scripts/check-arch.py'
if ($NativeArch) {
  Write-Host '  [SKIP] arch (origin=native；改跑项目自带判定脚本作为证据)'
} elseif (-not (Test-Path $archScript)) {
  Write-Host '  [SKIP] arch (缺 check-arch.py；报告写"未判定分层")'
} elseif (-not (Get-Command python -ErrorAction SilentlyContinue)) {
  Write-Host '  [SKIP] arch (缺 python；报告写"未判定分层")'
} else {
  Write-Log 'arch' (Join-Path $LogDir 'arch.log') {
    python $archScript --root . --config .arch.json --verify
  }
  Write-Log 'arch_changed' (Join-Path $LogDir 'arch-changed.log') {
    python $archScript --root . --config .arch.json --changed-only --base $Base
  }
}

# 性能度量：3 次取中位数，固定 ns/op（与 gate.sh 同口径）
if ($BenchPattern) {
  $locked = $false
  try {
    if ($LockDir) {
      # 与 gate.sh bench_lock_acquire 同源：mkdir 原子锁 + 30 分钟残留回收；
      # 默认等锁 1200s 与 gate.sh 的 BENCH_LOCK_TIMEOUT 一致（parity-test.sh 对拍）
      $deadline = (Get-Date).AddSeconds($LockTimeoutSec)
      while (-not $locked -and (Get-Date) -lt $deadline) {
        try {
          New-Item -ItemType Directory -Path $LockDir -ErrorAction Stop | Out-Null
          $locked = $true
        } catch {
          $existing = Get-Item -Path $LockDir -ErrorAction SilentlyContinue
          if ($existing -and $existing.CreationTime -lt (Get-Date).AddMinutes(-30)) {
            Remove-Item -Path $LockDir -Recurse -Force -ErrorAction SilentlyContinue
          }
          Start-Sleep -Milliseconds 500
        }
      }
      if (-not $locked) {
        throw "等 bench 锁超时（${LockTimeoutSec}s：$LockDir），本轮判 FAIL，不得跳过锁直接跑"
      }
    }

    $vals = 1..3 | ForEach-Object {
      $out = (go test -run='^$' -bench=$BenchPattern -benchmem -count=1 ./... 2>&1 | Out-String)
      if ($LASTEXITCODE -ne 0) { throw 'bench 命令失败' }
      $m = [regex]::Match($out, '([\d.]+)\s+ns/op')
      if (-not $m.Success) { throw "bench 未匹配到 ns/op（pattern=$BenchPattern）" }
      [double]$m.Groups[1].Value
    }
    $metric = ($vals | Sort-Object)[1]
    $name = if ($MetricName) { $MetricName } else { 'ns_per_op' }
    Write-Output "METRIC $name=$metric"
  } finally {
    if ($locked) { Remove-Item -Path $LockDir -Recurse -Force -ErrorAction SilentlyContinue }
  }
}

Write-Host 'GATE PASS'
