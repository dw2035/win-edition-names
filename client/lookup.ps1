# =============================================================
#  lookup.ps1 - Windows EditionID -> friendly name
#  ONLINE ONLY: the dictionary is always fetched from GitHub.
#  Naming data only - no keys, no activation, no system changes.
#
#    powershell -File client\lookup.ps1               本机
#    powershell -File client\lookup.ps1 -Interactive  交互
#    powershell -File client\lookup.ps1 -Edition X    指定代号
#    powershell -File client\lookup.ps1 -List         列出全部
#    powershell -File client\lookup.ps1 -Json         单行 JSON
#    powershell -File client\lookup.ps1 -Guide        只读指引
#
# ---- 想改哪里？ ----
#   加/改版本名称      -> data/products.json（本文件不用动）
#   改数据源 URL       -> param 里的 $Source / $Fallback
#   改版本前缀规则     -> Get-Prefix
#   改显示格式         -> Show-Edition / 文件末尾“单次查询”段
#   改只读指引文字     -> $GUIDE_TEXT
#   改激活状态读取     -> Show-LicenseStatus
# =============================================================
param(
    [string]$Edition,
    [switch]$Interactive,
    [switch]$List,
    [switch]$Json,
    [switch]$Guide,
    [switch]$Force,   # 保留兼容：在线模式下每次都会重新拉取
    [string]$Source   = 'https://dw2035.github.io/win-edition-names/data/products.json',
    [string]$Fallback = 'https://raw.githubusercontent.com/dw2035/win-edition-names/main/data/products.json'
)

$ErrorActionPreference = 'SilentlyContinue'

# ---------------- local machine ----------------
$reg = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$me  = Get-ItemProperty $reg
$build = 0
[void][int]::TryParse([string]$me.CurrentBuild, [ref]$build)

# ---------------- 静态文本 ----------------
$GUIDE_TEXT = @'
================================================================
  当前状态指引（只读排查，脚本不会执行下面任何命令）
================================================================
  1. 查看激活状态        slmgr /xpr
  2. 查看详细授权信息    slmgr /dlv              (需管理员)
  3. 查看 KMS 指向       reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SoftwareProtectionPlatform" /v KeyManagementServiceName
  4. 清除 KMS 指向       slmgr /ckms             (需管理员，属于清理)
------------------------------------------------------------------
  说明:
   - 1~3 只读取状态，不修改任何设置
   - 4 仅清掉遗留的第三方 KMS 指向；已激活状态仍在，
     但续期会改走 DNS 自动发现，找不到则约 180 天后失效
   - 可先跑 slmgr /dlv，看“产品密钥通道”判断自己属于哪种授权
================================================================
'@

if ($Guide) { Write-Host ''; Write-Host $GUIDE_TEXT; exit 0 }

# ---------------- 版本前缀 ----------------
$serverBuilds = @{
    26100 = 'Windows Server 2025'
    20348 = 'Windows Server 2022'
    17763 = 'Windows Server 2019'
    14393 = 'Windows Server 2016'
    9600  = 'Windows Server 2012 R2'
    9200  = 'Windows Server 2012'
}

function Get-Prefix {
    param($family, $era)
    if ($era) { return "Windows $era" }
    switch ($family) {
        'iot'     { return 'Windows IoT' }
        'special' { return 'Windows' }
        'server'  {
            if ($serverBuilds.ContainsKey($build)) { return $serverBuilds[$build] }
            return 'Windows Server'
        }
    }
    if ($build -ge 22000) { return 'Windows 11' }
    if ($build -ge 10240) { return 'Windows 10' }
    if ($build -ge 9600)  { return 'Windows 8.1' }
    if ($build -ge 9200)  { return 'Windows 8' }
    if ($build -ge 7600)  { return 'Windows 7' }
    return 'Windows'
}

# ---------------- 数据加载 ----------------
function Get-Dictionary {
    foreach ($url in @($Source, $Fallback)) {
        if (-not $url) { continue }
        try {
            $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 15
            $d = $r.Content | ConvertFrom-Json
            if ($d.editions) { return @{ doc = $d; src = $url } }
        } catch {
            Write-Host ('  [!] fetch failed: ' + $url) -ForegroundColor DarkYellow
        }
    }
    return $null
}

$loaded = Get-Dictionary
if (-not $loaded) {
    Write-Host ''
    Write-Host '[ERROR] cannot load dictionary online (both sources failed)' -ForegroundColor Red
    Write-Host '  Check network / proxy, or point to a mirror:'
    Write-Host '    powershell -File client\lookup.ps1 -Source https://your.mirror/products.json'
    Write-Host ''
    exit 1
}
$doc = $loaded.doc
$dataSrc = $loaded.src

# ---------------- 查表 ----------------
function Find-Edition {
    param([string]$raw)
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    $e = $raw.Trim()
    # 兼容 SPP 长名称: "Windows(R), ProfessionalWorkstation edition"
    $m = [regex]::Match($e, ',\s*([A-Za-z0-9]+)\s+edition')
    if ($m.Success) { $e = $m.Groups[1].Value }
    $e = $e -replace '\s+', ''

    $p = $doc.editions.PSObject.Properties[$e]
    if ($p) { return @{ key = $p.Name; val = $p.Value } }
    foreach ($p in $doc.editions.PSObject.Properties) {
        if ($p.Name -ieq $e) { return @{ key = $p.Name; val = $p.Value } }
    }
    return $null
}

function Show-Edition {
    param($hit)
    $v   = $hit.val
    $pre = Get-Prefix $v.family $v.era
    Write-Host ('  [OK] ' + $hit.key) -ForegroundColor Green
    Write-Host ('       中文 : ' + $pre + ' ' + $v.zh)
    Write-Host ('       英文 : ' + $pre + ' ' + $v.en)
    if ($v.note) { Write-Host ('       备注 : ' + $v.note) }
}

# ---------------- 只读激活状态 ----------------
$licenseText = @{
    0 = 'Unlicensed (未授权)';  1 = 'Licensed (已激活)'
    2 = 'OOB Grace (初始宽限)'; 3 = 'OOT Grace (宽限期已过)'
    4 = 'Non-Genuine (非正版)'; 5 = 'Notification (未激活)'
    6 = 'Extended Grace (延长宽限)'
}

function Show-LicenseStatus {
    $lic = Get-CimInstance SoftwareLicensingProduct -Filter 'PartialProductKey IS NOT NULL' |
           Where-Object { $_.Name -like 'Windows*' } | Select-Object -First 1
    if (-not $lic) { Write-Host '  [i] 无法读取授权对象（可能需要管理员权限）'; return }

    $st = $licenseText[[int]$lic.LicenseStatus]
    if (-not $st) { $st = '状态码 ' + $lic.LicenseStatus }
    Write-Host ('  激活状态  : ' + $st)
    if ($lic.PartialProductKey) { Write-Host ('  密钥末5位 : ' + $lic.PartialProductKey) }
    if ([int]$lic.LicenseStatus -ne 1 -and $lic.GracePeriodRemaining -gt 0) {
        Write-Host ('  剩余宽限  : ' + [math]::Round([double]$lic.GracePeriodRemaining / 1440) + ' 天')
    }
    $spp = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SoftwareProtectionPlatform'
    $k = (Get-ItemProperty $spp -Name KeyManagementServiceName).KeyManagementServiceName
    if ($k -and $k.Trim()) {
        $p = (Get-ItemProperty $spp -Name KeyManagementServicePort).KeyManagementServicePort
        if (-not $p) { $p = 1688 }
        Write-Host ('  KMS 指向  : ' + $k.Trim() + ':' + $p)
    }
}

# =============================================================
#  模式分派
# =============================================================

# ---- 列出全部 ----
if ($List) {
    Write-Host ''
    foreach ($p in ($doc.editions.PSObject.Properties | Sort-Object Name)) {
        $pre = Get-Prefix $p.Value.family $p.Value.era
        Write-Host ('{0,-30} {1,-28} {2}' -f $p.Name, ($pre + ' ' + $p.Value.zh), ($pre + ' ' + $p.Value.en))
    }
    Write-Host ('total: ' + @($doc.editions.PSObject.Properties).Count + '   source: ' + $dataSrc)
    exit 0
}

# ---- 交互 ----
if ($Interactive) {
    Write-Host ''
    Write-Host '  Windows Edition Name Lookup  (interactive)'
    Write-Host ('  本机代号 : ' + $me.EditionID + '    版本 : ' + $me.CurrentBuild + ' ' + $me.DisplayVersion)
    Write-Host '  回车=本机    ?=指引    q=退出'
    Write-Host ''
    while ($true) {
        $ans = Read-Host '请输入代号'
        if ($null -eq $ans) { break }
        $ans = $ans.Trim()
        if ($ans -match '^(q|quit|exit)$') { break }
        if ($ans -match '^(\?|help|guide)$') { Write-Host ''; Write-Host $GUIDE_TEXT; continue }
        if ($ans -eq '') { $ans = [string]$me.EditionID }

        $hit = Find-Edition $ans
        if ($hit) { Show-Edition $hit }
        else {
            Write-Host ('  [X] 未收录: ' + $ans) -ForegroundColor Yellow
            Write-Host '      可向上游字典提交 PR 补充。'
        }
        if ((Read-Host '  查看本机激活状态? (y/N)') -match '^[yY]') { Show-LicenseStatus }
        Write-Host ''
    }
    Write-Host '  已退出。'
    exit 0
}

# ---- 单次查询 ----
$target = if ($Edition) { $Edition } else { [string]$me.EditionID }
$hit = Find-Edition $target

if (-not $hit) {
    if ($Json) {
        @{ ok = $false; edition = $target; source = $dataSrc } | ConvertTo-Json -Compress
    } else {
        Write-Host ''
        Write-Host ('  [X] 未收录: ' + $target) -ForegroundColor Yellow
        Write-Host '      可向上游字典提交 PR 补充。'
        Write-Host ''
    }
    exit 2
}

$v   = $hit.val
$pre = Get-Prefix $v.family $v.era
$zh  = $pre + ' ' + $v.zh
$en  = $pre + ' ' + $v.en

if ($Json) {
    [pscustomobject]@{
        ok          = $true
        edition     = $hit.key
        zh          = $zh
        en          = $en
        family      = $v.family
        tier        = $v.tier
        note        = $v.note
        machine     = $env:COMPUTERNAME
        build       = $me.CurrentBuild
        displayVer  = $me.DisplayVersion
        installType = $me.InstallationType
        source      = $dataSrc
    } | ConvertTo-Json -Compress
    exit 0
}

Write-Host ''
Write-Host '================================================================'
Write-Host '  Windows Edition Name Lookup'
Write-Host '================================================================'
Write-Host ('  EditionID    : ' + $hit.key)
Write-Host ('  中文名称     : ' + $zh)
Write-Host ('  English      : ' + $en)
Write-Host ('  产品族       : ' + $v.family + '   (tier ' + $v.tier + ')')
if ($v.note) { Write-Host ('  备注         : ' + $v.note) }
Write-Host ('  本机版本     : ' + $me.CurrentBuild + '  ' + $me.DisplayVersion + '  [' + $me.InstallationType + ']')
Write-Host ('  数据来源     : ' + $dataSrc + '   (schema v' + $doc.schemaVersion + ', updated ' + $doc.updated + ')')
Write-Host '================================================================'
Write-Host ''
exit 0
