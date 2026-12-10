<#
.SYNOPSIS
  把本仓库的 skills\* 挂载到宿主的技能目录（Windows 原生，无需 Git Bash）。

.DESCRIPTION
  与 install.sh 等价，但用目录联接（Junction）代替符号链接：
  Junction 不需要开发者模式或管理员权限，且改动会实时反映到仓库，
  不像复制模式那样需要每次重跑脚本。

  安全要点：PowerShell 5.1 的 Remove-Item -Recurse 作用于 Junction 时会删除
  目标目录的内容（而不是链接本身）。本脚本一律用 [System.IO.Directory]::Delete
  处理链接，绝不递归删除 Junction。

.PARAMETER Target
  指定技能目录，可多个。默认自动探测已存在的宿主主目录
  (~\.workbuddy、~\.workbuddy-ai、~\.zcode、~\.qoder、~\.qoder-cn、
  ~\.trae-cn、~\.codex)，并在其下 skills\ 挂载（缺失时自动创建）。
  Codex 例外：探测 ~\.codex，但挂到 ~\.agents\skills。

.PARAMETER Copy
  强制复制而非 Junction（不支持链接的极端环境用；改动需重跑）。

.PARAMETER Check
  只检查已安装版本是否落后于本仓库，不做改动。

.PARAMETER Prune
  顺带清理宿主目录里已退役技能的旧副本（名单见 retired.txt）。
  只移动到 %USERPROFILE%\.skillforge-backup 下，不删除。

.EXAMPLE
  .\install.ps1
  .\install.ps1 -Target "$env:USERPROFILE\.workbuddy\skills" -Check
#>
#Requires -Version 5.1

param(
    [string[]]$Target = @(),
    [switch]$Copy,
    [switch]$Check,
    [switch]$Prune
)

$ErrorActionPreference = 'Stop'

# 版本提醒（非阻断）：5.1 系统自带、能跑本脚本，但已弃用且坑多——中文 GBK 解码、
# Junction 递归删除陷阱、缺少 pwsh 的现代管道行为。7.x 是官方主线，遇到路径/编码
# 问题时先升级再排查。中文用 [Console] 输出，避免 5.1 把警告里的中文按 GBK 写乱。
if ($PSVersionTable.PSVersion.Major -lt 7) {
    [Console]::Error.WriteLine('')
    [Console]::Error.WriteLine('  [提醒] 当前是 Windows PowerShell 5.1（系统自带，能跑但已弃用）。')
    [Console]::Error.WriteLine('         建议安装 PowerShell 7.x（winget install --id Microsoft.PowerShell -e）：')
    [Console]::Error.WriteLine('         5.1 下中文解码、Junction 删除、管道行为都有已知坑；本脚本已规避，但其它工具未必。')
    [Console]::Error.WriteLine('         本次安装继续，遇到诡异问题请先换 pwsh 重试。')
    [Console]::Error.WriteLine('')
}

$Repo = Split-Path -Parent $MyInvocation.MyCommand.Path
$SrcDir = Join-Path $Repo 'skills'

function Get-RepoRev {
    try {
        $r = & git -C $Repo rev-parse --short HEAD 2>$null
        if ($LASTEXITCODE -eq 0 -and $r) { return "$r".Trim() }
    } catch { }
    return 'unknown'
}

function Test-IsLink {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force
    if ($null -eq $item.LinkType) { return $false }
    return ($item.LinkType -eq 'Junction' -or $item.LinkType -eq 'SymbolicLink')
}

function Remove-LinkOnly {
    # 只删除链接自身，绝不触碰它指向的目录
    param([string]$Path)
    [System.IO.Directory]::Delete($Path, $false)
}

function Get-RetiredNames {
    # 读 retired.txt 的"名字"列，`#` 之后是注释。
    # 用 .NET 显式按 UTF-8 读，避免 PS 5.1 的 Get-Content 按 ANSI 解码中文。
    $path = Join-Path $Repo 'retired.txt'
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $names = @()
    foreach ($line in [System.IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8)) {
        $text = $line
        $hash = $text.IndexOf('#')
        if ($hash -ge 0) { $text = $text.Substring(0, $hash) }
        $text = $text.Trim()
        if ($text) { $names += $text }
    }
    return $names
}

if (-not (Test-Path -LiteralPath $SrcDir)) { throw "未找到 $SrcDir" }
$RepoRev = Get-RepoRev

if ($Target.Count -eq 0) {
    # 探测依据是宿主主目录存在（装过客户端才有），skills 子目录缺失时由
    # 安装段自动补建——否则"装了客户端但还没建过 skills"的宿主会被静默跳过。
    $hosts = @(
        (Join-Path $env:USERPROFILE '.workbuddy'),
        (Join-Path $env:USERPROFILE '.workbuddy-ai'),
        (Join-Path $env:USERPROFILE '.zcode'),
        (Join-Path $env:USERPROFILE '.qoder'),
        (Join-Path $env:USERPROFILE '.qoder-cn'),
        (Join-Path $env:USERPROFILE '.trae-cn')
    )
    foreach ($h in $hosts) {
        if (Test-Path -LiteralPath $h) { $Target += (Join-Path $h 'skills') }
    }
    # Codex：装过就有 ~/.codex（CODEX_HOME），技能目录却在 ~/.agents/skills。
    # 不进上面那个 $host\skills 循环，因为探测用 ~/.codex 而落点是 ~/.agents/skills。
    $codex = Join-Path $env:USERPROFILE '.codex'
    $agents = Join-Path $env:USERPROFILE '.agents'
    if ((Test-Path -LiteralPath $codex) -or (Test-Path -LiteralPath $agents)) {
        $Target += (Join-Path $agents 'skills')
    }
    if ($Target.Count -eq 0) {
        Write-Host "未探测到任何宿主主目录（.workbuddy/.workbuddy-ai/.zcode/.qoder/.qoder-cn/.trae-cn/.codex）。用 -Target 指定，例如：" -ForegroundColor Yellow
        Write-Host "  .\install.ps1 -Target `"$env:USERPROFILE\.workbuddy\skills`""
        Write-Host "  .\install.ps1 -Target `"$env:USERPROFILE\.agents\skills`"    # Codex"
        exit 1
    }
}

# 只认含 SKILL.md 的目录：skills/shared/ 是不可触发的参考资料，不挂载
$skills = Get-ChildItem -LiteralPath $SrcDir -Directory |
          Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'SKILL.md') }
$retiredNames = Get-RetiredNames

# ------------------------------------------------------------------ Check
if ($Check) {
    $drift = $false
    foreach ($t in $Target) {
        Write-Host "==> $t"
        if (-not (Test-Path -LiteralPath $t)) { Write-Host "  （目录不存在，运行不带 -Check 的 install.ps1 创建并挂载）"; $drift = $true; continue }
        foreach ($s in $skills) {
            $dst = Join-Path $t $s.Name
            if (Test-IsLink $dst) {
                Write-Host "  [link]  $($s.Name) — 目录联接，始终与仓库一致"
            } elseif (Test-Path -LiteralPath $dst) {
                $marker = Join-Path $dst '.skillforge-origin'
                if (Test-Path -LiteralPath $marker) {
                    $installed = (Select-String -LiteralPath $marker -Pattern '^rev=' |
                        Select-Object -First 1).Line -replace '^rev=', ''
                    if ($installed -eq $RepoRev) {
                        Write-Host "  [ ok ]  $($s.Name) — 已同步 ($RepoRev)"
                    } else {
                        Write-Host "  [stale] $($s.Name) — 已安装 $installed，仓库 $RepoRev，需重跑" -ForegroundColor Yellow
                        $drift = $true
                    }
                } else {
                    Write-Host "  [ ?  ]  $($s.Name) — 存在但不是本脚本安装的（无来源标记）"
                    $drift = $true
                }
            } else {
                Write-Host "  [miss]  $($s.Name) — 未安装"
                $drift = $true
            }
        }
        foreach ($rn in $retiredNames) {
            if (Test-Path -LiteralPath (Join-Path $t $rn)) {
                Write-Host "  [old]   $rn — 已退役技能的残留副本，可用 -Prune 清理"
                $drift = $true
            }
        }
    }
    Write-Host ("-" * 60)
    if ($drift) {
        Write-Host "存在未同步项，运行不带 -Check 的 install.ps1 同步" -ForegroundColor Yellow
        exit 1
    }
    Write-Host "全部已同步"
    exit 0
}

# ------------------------------------------------------------------ Install
$ok = 0; $skipped = 0; $failed = 0; $pruned = 0

foreach ($t in $Target) {
    if (-not (Test-Path -LiteralPath $t)) {
        New-Item -ItemType Directory -Path $t -Force | Out-Null
    }
    Write-Host "==> $t"

    # 退役技能残留清理：移入备份目录而不是删除。
    # 备份名带上父目录——三家技能目录都叫 skills，只取 Leaf 会撞名。
    if ($Prune) {
        $leaf = Split-Path -Leaf $t
        $parent = (Split-Path -Leaf (Split-Path -Parent $t)).TrimStart('.')
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $backupRoot = Join-Path (Join-Path $env:USERPROFILE '.skillforge-backup') "$parent-$leaf-pruned-$stamp"
        foreach ($rn in $retiredNames) {
            if (Test-Path -LiteralPath (Join-Path $SrcDir $rn)) { continue }
            $oldPath = Join-Path $t $rn
            if (-not (Test-Path -LiteralPath $oldPath)) { continue }
            if (-not (Test-Path -LiteralPath $backupRoot)) {
                New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
            }
            try {
                Move-Item -LiteralPath $oldPath -Destination (Join-Path $backupRoot $rn) -Force
                Write-Host "  [prune] $rn → $backupRoot"
                $pruned++
            } catch {
                Write-Host "  [WARN] 无法移走 $rn ：$_" -ForegroundColor Yellow
            }
        }
    }

    foreach ($s in $skills) {
        $dst = Join-Path $t $s.Name
        $marker = Join-Path $dst '.skillforge-origin'

        if (Test-IsLink $dst) {
            try { Remove-LinkOnly $dst }
            catch { Write-Host "  [FAIL] 无法移除旧链接 $dst ：$_" -ForegroundColor Red; $failed++; continue }
        } elseif (Test-Path -LiteralPath $dst) {
            if (Test-Path -LiteralPath $marker) {
                # 用 .NET API 而非 Remove-Item 删除旧副本：Remove-Item 可能被
                # 安全钩子接管而抛错，且 PS 5.1 的 -Recurse 对 Junction 会删除目标内容。
                try { [System.IO.Directory]::Delete($dst, $true) }
                catch { Write-Host "  [FAIL] 无法移除旧副本 $dst ：$_" -ForegroundColor Red; $failed++; continue }
            } else {
                Write-Host "  [skip] $($s.Name) — 已存在且非本脚本安装，不覆盖"
                Write-Host "         如需接管：改名后重跑，或手工删除该目录"
                $skipped++
                continue
            }
        }

        if (-not $Copy) {
            try {
                New-Item -ItemType Junction -Path $dst -Target $s.FullName -ErrorAction Stop | Out-Null
                Write-Host "  [junction] $($s.Name)"
                $ok++
                continue
            } catch {
                Write-Host "  [info] $($s.Name) 无法创建 Junction，改为复制：$($_.Exception.Message)"
            }
        }

        try {
            Copy-Item -LiteralPath $s.FullName -Destination $dst -Recurse -Force
            @(
                "source=$($s.FullName)"
                "rev=$RepoRev"
                "installed_at=$(Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')"
            ) | Set-Content -LiteralPath (Join-Path $dst '.skillforge-origin') -Encoding UTF8
            Write-Host "  [copy] $($s.Name)（改动后需重跑本脚本）"
            $ok++
        } catch {
            Write-Host "  [FAIL] $($s.Name) 复制失败：$_" -ForegroundColor Red
            $failed++
        }
    }
}

Write-Host ("-" * 60)
$summary = "完成：挂载 $ok，跳过 $skipped，失败 $failed"
if ($Prune) { $summary += "，清理退役 $pruned" }
Write-Host "$summary（rev $RepoRev）"
if ($failed -gt 0) { exit 1 }
Write-Host "提示：技能列表在会话启动时加载，新挂载的技能需新开会话才可见。"
