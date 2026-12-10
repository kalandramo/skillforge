<#
.SYNOPSIS
  ts-gate 的原生 PowerShell 执行载体，判据与 ts-gate/scripts/ts_gate.sh 一致。
.DESCRIPTION
  仅在 Windows 且 PATH 无 bash 时使用；有 bash 时一律走 ts_gate.sh。
  规则唯一来源是 ts_gate.sh：改判据先改 bash 脚本，再同步本脚本，不要在两处各自发明规则。
  与 dev-gate.ps1 一样，Windows 原生路径没有 gate-all 分发器：按本轮改动扩展名
  分别调用本脚本与 dev-gate.ps1，任一失败即本轮失败。
.EXAMPLE
  pwsh -File dev-ts-gate.ps1 -Root 'D:\repo' -Base origin/master -Build
#>
[CmdletBinding()]
param(
  [string]$Root = '.',
  [string]$Base = '',
  [switch]$AllowDepChanges,
  [switch]$Build,
  [string[]]$Skip = @()
)

$ErrorActionPreference = 'Stop'

function Assert-Exit([string]$what) {
  if ($LASTEXITCODE -ne 0) { throw "$what 失败（exit=$LASTEXITCODE）" }
}

$Root = (Resolve-Path $Root).Path
$pkg = Join-Path $Root 'package.json'
if (-not (Test-Path $pkg)) { throw "$Root 下没有 package.json，不是 Node/TS 项目" }

$pkgData = Get-Content $pkg -Raw | ConvertFrom-Json
$scripts = $pkgData.scripts
function Has-Script([string]$name) {
  return ($scripts -and $scripts.PSObject.Properties.Name -contains $name)
}
function Is-Skipped([string]$name) { return ($Skip -contains $name) }

# 包管理器探测：与 ts_gate.sh 同优先级
if (Test-Path (Join-Path $Root 'pnpm-lock.yaml')) { $PM = 'pnpm' }
elseif (Test-Path (Join-Path $Root 'yarn.lock')) { $PM = 'yarn' }
elseif (Test-Path (Join-Path $Root 'package-lock.json')) { $PM = 'npm' }
else { $PM = 'npm' }

# 基线探测：不用本地 main/master，与 gate.sh / ts_gate.sh 同口径
if ([string]::IsNullOrWhiteSpace($Base)) {
  $up = & git -C $Root rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>$null
  if ($LASTEXITCODE -eq 0 -and $up) { $Base = $up } else {
    foreach ($c in @('origin/main', 'origin/master')) {
      & git -C $Root rev-parse --verify -q $c 2>$null
      if ($LASTEXITCODE -eq 0) { $Base = $c; break }
    }
  }
}
if ([string]::IsNullOrWhiteSpace($Base)) { throw '未找到可用的 diff 基线；用 -Base 显式指定' }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$logDir = Join-Path $Root ".dev/ts-gate/$stamp"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

$failed = $false

# 1. 依赖守卫：lockfile / package.json 变更需显式放行
if (-not $AllowDepChanges) {
  & git -C $Root diff --quiet -- package.json pnpm-lock.yaml yarn.lock package-lock.json 2>$null
  if ($LASTEXITCODE -ne 0) {
    throw '依赖文件变更未获批准；确属预期才用 -AllowDepChanges 放行'
  }
  Write-Host '  [ OK ] dep_guard'
} else {
  Write-Host '  [ OK ] dep_guard (已显式放行 -AllowDepChanges)'
}

# 2. typecheck
if (Is-Skipped 'typecheck') {
  Write-Host '  [SKIP] typecheck (调用方指定)'
} elseif (Has-Script 'typecheck') {
  & $PM -C $Root run typecheck 2>&1 | Tee-Object -FilePath (Join-Path $logDir 'typecheck.log')
  Assert-Exit 'typecheck'
} else {
  & npx -y tsc --noEmit --project $Root 2>&1 | Tee-Object -FilePath (Join-Path $logDir 'typecheck.log')
  Assert-Exit 'typecheck'
}

# 3. lint（只查本次改动；未安装则跳过并写明）
if (Is-Skipped 'lint') {
  Write-Host '  [SKIP] lint (调用方指定)'
} elseif (Has-Script 'lint') {
  & $PM -C $Root run lint 2>&1 | Tee-Object -FilePath (Join-Path $logDir 'lint.log')
  Assert-Exit 'lint'
} else {
  Write-Host '  [SKIP] lint (无 lint 脚本；报告写"未判定 lint")'
}

# 4. test
if (Is-Skipped 'test') {
  Write-Host '  [SKIP] test (调用方指定)'
} elseif (Has-Script 'test') {
  & $PM -C $Root run test 2>&1 | Tee-Object -FilePath (Join-Path $logDir 'test.log')
  Assert-Exit 'test'
} else {
  Write-Host '  [SKIP] test (无 test 脚本；报告写"未判定 test")'
}

# 5. build（可选）
if ($Build) {
  if (Is-Skipped 'build') {
    Write-Host '  [SKIP] build (调用方指定)'
  } elseif (Has-Script 'build') {
    & $PM -C $Root run build 2>&1 | Tee-Object -FilePath (Join-Path $logDir 'build.log')
    Assert-Exit 'build'
  } else {
    Write-Host '  [SKIP] build (无 build 脚本)'
  }
}

Write-Host "GATE PASS (ts, log: $logDir)"
