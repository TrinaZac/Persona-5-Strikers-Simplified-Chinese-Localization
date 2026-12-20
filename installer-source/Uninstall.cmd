@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "P5S_SELF=%~f0"
set "P5S_GAME="
set "P5S_YES="
set "P5S_ACTION=Uninstall"
:args
if "%~1"=="" goto run
if /i "%~1"=="--game" (
  if "%~2"=="" goto usage
  set "P5S_GAME=%~f2"
  shift
  shift
  goto args
)
if /i "%~1"=="--yes" (set "P5S_YES=1") else if /i "%~1"=="--check" (set "P5S_ACTION=Check") else if /i "%~1"=="--recover" (set "P5S_ACTION=Recover") else if /i "%~1"=="--repair" (set "P5S_ACTION=Install") else if /i "%~1"=="--credits" (set "P5S_ACTION=Credits") else if /i "%~1"=="--help" (goto usage) else goto usage
shift
goto args
:usage
echo Usage: %~nx0 [--game "P5S folder"] [--yes] [--check] [--recover] [--repair] [--credits]
if /i "%~1"=="--help" exit /b 0
exit /b 2
:run
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Sta -Command "$s=[IO.File]::ReadAllText($env:P5S_SELF,[Text.Encoding]::UTF8); . ([scriptblock]::Create($s.Substring($s.LastIndexOf(':P5S_SCRIPT')+11)))"
set "P5S_RESULT=%ERRORLEVEL%"
if not "%P5S_PATCH_NO_PAUSE%"=="1" if not "%P5S_YES%"=="1" pause
exit /b %P5S_RESULT%
:P5S_SCRIPT
# The .cmd launchers run this plain-text script with the Windows PowerShell included in Windows.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$version = '1.2.0'
$pin = 'da2ba08c059f50f036e15e0dc754929e5933b0d3050989a97baf514ba5fb5da5'
$action = $env:P5S_ACTION
$package = [IO.Path]::GetDirectoryName($env:P5S_SELF)
$streams = @()
$gate = $null
$locked = $false
$hasher = [Security.Cryptography.SHA256]::Create()
$utf8 = [Text.UTF8Encoding]::new($false)
$storeName = '.p5s-simplified-chinese'

function Get-Hex([byte[]]$bytes) {
    return [BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant()
}
function Get-Digest([byte[]]$bytes) {
    return Get-Hex ($hasher.ComputeHash($bytes))
}
function Read-At([IO.Stream]$file, [long]$at, [int]$size) {
    if ($at -lt 0 -or $at + $size -gt $file.Length) {
        throw ('资源缺少目标区段，偏移 0x{0:X}，需要 {1} 字节。' -f $at,$size)
    }
    $file.Position = $at
    $result = [byte[]]::new($size)
    $done = 0
    while ($done -lt $size) {
        $n = $file.Read($result, $done, $size - $done)
        if (!$n) { throw '文件读取不完整。' }
        $done += $n
    }
    return ,$result
}
function Read-Entry($zip, [string]$name) {
    $e = $zip.GetEntry($name)
    if (!$e -or $e.Length -gt 33554432) { throw "汉化数据缺失或异常。$name" }
    $br = [IO.BinaryReader]::new($e.Open())
    try {
        $data = $br.ReadBytes([int]$e.Length)
        if ($data.Length -ne $e.Length) { throw "汉化数据不完整。$name" }
        return ,$data
    } finally { $br.Dispose() }
}
function Read-Package {
    Add-Type -AssemblyName System.IO.Compression
    $file = [IO.File]::OpenRead([IO.Path]::Combine($package, 'P5S-Simplified-Chinese.p5sc'))
    try {
        if ((Get-Hex ($hasher.ComputeHash($file))) -ne $pin) {
            throw 'PACKAGE_ERROR：汉化数据损坏或版本不符。请将同一压缩包的三个文件完整解压到一起。'
        }
        $file.Position = 0
        $zip = [IO.Compression.ZipArchive]::new($file, [IO.Compression.ZipArchiveMode]::Read)
        try {
            $map = $utf8.GetString((Read-Entry $zip 'localization.json')) | ConvertFrom-Json
            if ($map.version -ne $version) { throw '汉化版本不匹配。' }
            foreach ($item in @($map.fonts) + @($map.inputFiles)) {
                $item | Add-Member NoteProperty bytes (Read-Entry $zip $item.entry)
            }
            $data = Read-Entry $zip 'changes.bin'
        } finally { $zip.Dispose() }
    } finally { $file.Dispose() }
    $br = [IO.BinaryReader]::new([IO.MemoryStream]::new($data, $false))
    try {
        $count = $br.ReadInt32()
        if ($count -ne $map.blocks) { throw '补丁区段数不一致。' }
        $start = 0
        $blocks = for ($i = 0; $i -lt $count; $i++) {
            $which = $br.ReadByte()
            $offset = $br.ReadInt64()
            $length = $br.ReadInt32()
            $size = $br.ReadInt32()
            $pairs = [int[]]::new(2 * $br.ReadInt32())
            [Buffer]::BlockCopy($br.ReadBytes(4*$pairs.Length), 0, $pairs, 0, 4*$pairs.Length)
            $hash = Get-Hex ($br.ReadBytes(32))
            $target = $br.ReadBytes($size)
            [pscustomobject]@{ File=$which; Offset=$offset; Length=$length; Size=$size; Pairs=$pairs
                              Hash=$hash; Target=$target; Start=$start }
            $start += $size
        }
        if ($start -ne $map.backupBytes -or $br.BaseStream.Position -ne $data.Length) { throw '汉化数据长度异常。' }
        $map | Add-Member NoteProperty changes $blocks
        return $map
    } finally { $br.Dispose() }
}
function Assert-NoLink([string]$path) {
    while ($path) {
        if (([IO.File]::Exists($path) -or [IO.Directory]::Exists($path)) -and
            ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint)) {
            throw "拒绝通过链接写入。$path"
        }
        $path = [IO.Path]::GetDirectoryName($path)
    }
}
function Find-Game {
    if ($env:P5S_GAME) { return $env:P5S_GAME }
    $candidates = @($package, [IO.Path]::GetDirectoryName($package))
    $libraries = @()
    foreach ($reg in 'HKCU:\Software\Valve\Steam','HKLM:\SOFTWARE\WOW6432Node\Valve\Steam') {
        $key = Get-Item -LiteralPath $reg -ErrorAction SilentlyContinue
        if (!$key) { continue }
        foreach ($field in 'SteamPath','InstallPath') {
            $steam = $key.GetValue($field)
            if (!$steam) { continue }
            $libraries += $steam
            $vdf = [IO.Path]::Combine($steam,'steamapps\libraryfolders.vdf')
            if ([IO.File]::Exists($vdf)) {
                foreach ($match in [regex]::Matches([IO.File]::ReadAllText($vdf), '"path"\s*"([^"]+)"')) {
                    $libraries += $match.Groups[1].Value.Replace('\\','\')
                }
            }
        }
    }
    foreach ($lib in $libraries) { $candidates += [IO.Path]::Combine($lib,'steamapps\common\P5S') }
    $found = @($candidates | Where-Object { $_ -and [IO.File]::Exists([IO.Path]::Combine($_,'game.exe')) -and
               [IO.File]::Exists([IO.Path]::Combine($_, $map.paths[3])) } |
               ForEach-Object { [IO.Path]::GetFullPath($_) } | Sort-Object -Unique)
    if ($found.Count -eq 1) { return $found[0] }
    if ($env:P5S_YES) { throw '请用 --game 指定包含 game.exe 的 P5S 目录。' }
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = [Windows.Forms.FolderBrowserDialog]::new()
    try {
        $dialog.Description = '选择 Persona 5 Strikers 目录（包含 game.exe 和 data）'
        $dialog.ShowNewFolderButton = $false
        if ($dialog.ShowDialog() -ne 'OK') { throw [OperationCanceledException]::new() }
        return $dialog.SelectedPath
    } finally { $dialog.Dispose() }
}
function Assert-GameClosed {
    foreach ($p in [Diagnostics.Process]::GetProcessesByName('game')) {
        try {
            if (!$p.HasExited -and $p.MainModule.FileName -eq $exe) { throw '请先退出 P5S。' }
        } finally { $p.Dispose() }
    }
}
function Get-SteamField([string]$data, [string]$name) {
    return [regex]::Match($data, ('(?i)"'+$name+'"\s*"([^"]*)"')).Groups[1].Value
}
function Test-SteamReady {
    $common = [IO.Directory]::GetParent($root)
    if (!$common -or $common.Name -ne 'common' -or !$common.Parent -or $common.Parent.Name -ne 'steamapps') { return $true }
    $acf = [IO.Path]::Combine($common.Parent.FullName, 'appmanifest_1382330.acf')
    if (![IO.File]::Exists($acf)) { return $true }
    try { $data = [IO.File]::ReadAllText($acf) } catch { return $true }
    if ((Get-SteamField $data 'appid') -ne '1382330' -or
        (Get-SteamField $data 'installdir') -ne [IO.Path]::GetFileName($root)) { return $true }
    $user = [regex]::Match($data, '(?i)"UserConfig"\s*\{([^{}]*)\}').Groups[1].Value
    $lang = Get-SteamField $user 'language'
    $ready = $true
    if ($lang -and $lang -ne 'tchinese' -and $action -in 'Install','Check') {
        Write-Host "LANGUAGE_REQUIRED：当前语言为 $lang。请在 Steam 游戏属性中选择繁体中文，等待下载完成。"
        $ready = $false
    }
    # Build IDs and MountedConfig are advisory. Only an actual unfinished Steam task blocks writes.
    $flags = [long](Get-SteamField $data 'StateFlags')
    $busy = ($flags -band 0x007f0500) -ne 0
    foreach ($pair in @(@('BytesToDownload','BytesDownloaded'),@('BytesToStage','BytesStaged'))) {
        $total = Get-SteamField $data $pair[0]
        $done = Get-SteamField $data $pair[1]
        if ($total -match '^\d+$' -and $done -match '^\d+$' -and [long]$total -gt [long]$done) { $busy = $true }
    }
    if ($busy) { Write-Host 'STEAM_NOT_READY：请等待 Steam 下载、校验或更新完成后重试。'; $ready = $false }
    return $ready
}
function Test-InputBuild {
    $f = [IO.File]::OpenRead($exe)
    try {
        $dos = Read-At $f 0 64
        $pe = [BitConverter]::ToInt32($dos,60)
        if ([BitConverter]::ToUInt16($dos,0) -ne 0x5a4d -or $pe -lt 64 -or $pe -gt $f.Length-6) { throw '请选择有效的 P5S 游戏目录。' }
        $head = Read-At $f $pe 6
        if ([BitConverter]::ToInt32($head,0) -ne 0x4550 -or [BitConverter]::ToUInt16($head,4) -ne 0x8664) {
            throw '需要 Windows x64 版 P5S。'
        }
        foreach ($sig in $map.inputSignatures) {
            $n = $sig.value.Length / 2
            if ($sig.offset + $n -gt $f.Length -or (Get-Hex (Read-At $f $sig.offset $n)) -ne $sig.value) { return $false }
        }
        return $true
    } finally { $f.Dispose() }
}
function Confirm-Change([string]$prompt) {
    Write-Host $prompt
    if (!$env:P5S_YES -and (Read-Host '输入 Y 继续') -ne 'Y') { throw [OperationCanceledException]::new() }
}

# The index guards only cover identity, data interpretation and the referenced location.
# Extra metadata, alignment bytes, other rows and the archive's total size are irrelevant.
function Assert-ResourceHeaders {
    foreach ($i in 3,4) {
        if ([Text.Encoding]::ASCII.GetString((Read-At $streams[$i] 0 4)) -cne '_DRK') {
            throw ('INDEX_CONFLICT：无法识别资源索引 ' + $map.paths[$i])
        }
    }
    foreach ($r in $map.resources) {
        $row = Read-At $streams[3+$r.archive] $r.row $r.rowSize
        $bin = Read-At $streams[$r.archive] $r.offset 48
        $label = '{0}，资源 {1:x8}' -f $map.paths[$r.archive+3],$r.id
        foreach ($header in $row,$bin) {
            if ([Text.Encoding]::ASCII.GetString($header,0,4) -cne 'IDRK' -or
                [BitConverter]::ToUInt32($header,36) -ne $r.id -or
                [BitConverter]::ToUInt32($header,40) -ne $r.type -or
                [BitConverter]::ToUInt32($header,32) -ne $r.kind) {
                throw "INDEX_CONFLICT：汉化目标资源标识已改变。$label"
            }
        }
        if ([BitConverter]::ToInt64($bin,8) -ne $r.packedSize -or
            [BitConverter]::ToInt64($bin,16) -ne $r.contentSize -or
            [BitConverter]::ToInt64($bin,24) -ne $r.rawSize -or
            $streams[$r.archive].Length -lt $r.offset + $r.packedSize -or
            (([BitConverter]::ToUInt32($bin,44) -bxor $r.packedFlags) -band 0x320000) -or
            (([BitConverter]::ToUInt32($row,44) -bxor $r.flags) -band 0x320000)) {
            throw "INDEX_CONFLICT：汉化目标压缩数据的布局已改变。$label"
        }
        if ($r.id -in $map.fonts.id) { continue }
        $loc = [Text.Encoding]::ASCII.GetString($row,$r.rowSize-$r.locationSize,$r.locationSize).TrimEnd([char]0)
        if ([BitConverter]::ToInt64($row,8) -ne $r.rowSize -or
            [BitConverter]::ToInt64($row,16) -ne $r.locationSize -or
            [BitConverter]::ToInt64($row,24) -ne $r.rawSize -or $loc -ne $r.location) {
            throw "INDEX_CONFLICT：目标资源位置已改变。$label"
        }
    }
}
function Get-BlockBytes($b) {
    $window = Read-At $streams[$b.File] $b.Offset $b.Length
    $data = [byte[]]::new($b.Size)
    $pos = 0
    $pairs = $b.Pairs
    for ($i = 0; $i -lt $pairs.Length; $i += 2) {
        $n = $pairs[$i+1]
        [Buffer]::BlockCopy($window,$pairs[$i],$data,$pos,$n)
        $pos += $n
    }
    return ,$data
}
function Test-Mixture([byte[]]$current, [byte[]]$original, [int]$start, [byte[]]$patch) {
    for ($j = 0; $j -lt $current.Length; $j++) {
        if ($current[$j] -ne $original[$start+$j] -and $current[$j] -ne $patch[$j]) { return $false }
    }
    return $true
}
function Get-BlockFlags([bool]$fresh) {
    $flags = [Text.StringBuilder]::new()
    foreach ($b in $map.changes) {
        $data = Get-BlockBytes $b
        if ((Get-Digest $data) -ceq $b.Hash) {
            if ($fresh) { [Buffer]::BlockCopy($data,0,$backup,$b.Start,$b.Size) }
            [void]$flags.Append('0')
        } elseif ([Linq.Enumerable]::SequenceEqual($data,$b.Target)) {
            if ($fresh) { throw 'MISSING_BACKUP：检测到旧汉化或缺少还原记录。请先用原来的汉化包卸载，或通过 Steam 恢复原版。' }
            [void]$flags.Append('1')
        } elseif (!$fresh -and (Test-Mixture $data $backup $b.Start $b.Target)) {
            [void]$flags.Append('2')
        } else {
            $at = $b.Offset + $b.Pairs[0]
            throw ('REGION_CONFLICT：将要替换的字节有冲突。{0}，区段起点 0x{1:X}。请先处理修改同一处内容的补丁。' -f $map.paths[$b.File],$at)
        }
    }
    if ($fresh -and (Get-Digest $backup) -cne $map.backupSha256) { throw '原始数据备份校验失败。' }
    return $flags.ToString()
}
# If Steam selectively restores bytes, the trusted backup tells us exactly which values
# are ours. Only such mixed blocks need a bitmap while a repair is in progress.
function Get-MixedMask([string]$flags) {
    if (!$flags.Contains('2')) { return '' }
    $bits = [Collections.BitArray]::new($backup.Length)
    for ($i=0; $i -lt $flags.Length; $i++) {
        if ($flags[$i] -ne '2') { continue }
        $b = $map.changes[$i]
        $bytes = Get-BlockBytes $b
        for ($k=0; $k -lt $bytes.Length; $k++) {
            if ($bytes[$k] -eq $b.Target[$k]) { $bits.Set($b.Start+$k,$true) }
        }
    }
    $packed = [byte[]]::new([Math]::Ceiling($backup.Length / 8.0))
    $bits.CopyTo($packed,0)
    return [Convert]::ToBase64String($packed)
}
function Set-Blocks([string]$current, $target) {
    $wanted = $target.Blocks
    if ($wanted.Contains('2')) {
        $bits = [Collections.BitArray]::new([Convert]::FromBase64String($target.Mask))
    }
    $index = 0
    foreach ($b in $map.changes) {
        $i = $index++
        if ($current[$i] -eq $wanted[$i] -and $wanted[$i] -ne '2') { continue }
        $src = $backup
        $pos = $b.Start
        if ($wanted[$i] -eq '1') { $src = $b.Target; $pos = 0 }
        if ($wanted[$i] -eq '2') {
            $src = [byte[]]::new($b.Size)
            [Buffer]::BlockCopy($backup,$b.Start,$src,0,$b.Size)
            for ($k=0; $k -lt $b.Size; $k++) {
                if ($bits.Get($b.Start+$k)) { $src[$k] = $b.Target[$k] }
            }
            $pos = 0
        }
        $pairs = $b.Pairs
        $file = $streams[$b.File]
        # The exclusive stream stays open between preflight, write and verification.
        # Write only the sparse runs, even inside a changed compression block.
        for ($j = 0; $j -lt $pairs.Length; $j += 2) {
            $n = $pairs[$j+1]
            $file.Position = $b.Offset + $pairs[$j]
            $file.Write($src,$pos,$n)
            $pos += $n
        }
    }
}

function New-FontPlan([long]$base, [string]$pad) {
    if ($base -lt 1 -or $base -gt 4294967295) { throw '字库追加位置超出索引可表示的范围。' }
    $cursor = $base
    $entries = foreach ($font in $map.fonts) {
        $r = $map.resources | Where-Object { $_.id -eq $font.id }
        $off = ($cursor + 65535L) -band (-65536L)
        $loc = '{0:x}@{1:x}' -f $off,$font.length
        if ($loc.Length -gt 15 -or $off + $font.length -gt 4294967296L) { throw '字库地址超出索引容量。' }
        $before = [byte[]]::new(40)
        $after = [byte[]]::new(40)
        [BitConverter]::GetBytes([long]$r.rowSize).CopyTo($before,0)
        [BitConverter]::GetBytes([long]$r.locationSize).CopyTo($before,8)
        [BitConverter]::GetBytes([long]$r.rawSize).CopyTo($before,16)
        [Text.Encoding]::ASCII.GetBytes($r.location).CopyTo($before,24)
        if ($r.rowSize -eq 69) {
            $padding = [Convert]::FromBase64String($pad)
            if ($padding.Length -ne 3) { throw '字库索引还原记录损坏。' }
            $padding.CopyTo($before,37)
        }
        [BitConverter]::GetBytes(72L).CopyTo($after,0)
        [BitConverter]::GetBytes(16L).CopyTo($after,8)
        [BitConverter]::GetBytes([long]$font.raw).CopyTo($after,16)
        [Text.Encoding]::ASCII.GetBytes($loc).CopyTo($after,24)
        [pscustomobject]@{ Row=$r.row; Offset=$off; Original=$before; Target=$after; Data=$font.bytes }
        $cursor = $off + $font.length
    }
    $tail = [byte[]]::new($cursor-$base)
    foreach ($f in $entries) { $f.Data.CopyTo($tail, [int]($f.Offset-$base)) }
    return [pscustomobject]@{ Base=$base; End=$cursor; Entries=$entries; Tail=$tail }
}
function Get-FontFlags([bool]$recovering) {
    $flags = ''
    foreach ($f in $fonts.Entries) {
        $data = [byte[]]::new(40)
        (Read-At $streams[3] ($f.Row+8) 24).CopyTo($data,0)
        (Read-At $streams[3] ($f.Row+56) 16).CopyTo($data,24)
        if ([Linq.Enumerable]::SequenceEqual($data,$f.Original)) { $flags += '0' }
        elseif ([Linq.Enumerable]::SequenceEqual($data,$f.Target)) { $flags += '1' }
        elseif ($recovering -and (Test-Mixture $data $f.Original 0 $f.Target)) { $flags += '2' }
        else { throw ('FONT_CONFLICT：字库索引 0x{0:X} 已被替换。旧版汉化请先用对应版本卸载。' -f $f.Row) }
    }
    return $flags
}
function Get-TailStatus {
    $f = $streams[0]
    if ($f.Length -lt $fonts.Base) { return 'Short' }
    if ($f.Length -eq $fonts.Base) { return 'Empty' }
    $n = [int][Math]::Min([long]$fonts.Tail.Length, [long]($f.Length-$fonts.Base))
    $part = Read-At $f $fonts.Base $n
    if ($n -lt $fonts.Tail.Length) {
        $prefix = [byte[]]::new($n)
        [Buffer]::BlockCopy($fonts.Tail,0,$prefix,0,$n)
        if ([Linq.Enumerable]::SequenceEqual($part,$prefix)) { return 'Partial' }
        return 'Other'
    }
    if ($f.Length -eq $fonts.End -and [Linq.Enumerable]::SequenceEqual($part,$fonts.Tail)) { return 'Exact' }
    foreach ($item in $fonts.Entries) {
        if (![Linq.Enumerable]::SequenceEqual((Read-At $f $item.Offset $item.Data.Length),$item.Data)) { return 'Other' }
    }
    return 'Shared'
}
function Set-FontRows([string]$current, [string]$wanted) {
    for ($i = 0; $i -lt 2; $i++) {
        if ($current[$i] -eq $wanted[$i]) { continue }
        $f = $fonts.Entries[$i]
        $data = $f.Original
        if ($wanted[$i] -eq '1') { $data = $f.Target }
        $streams[3].Position = $f.Row + 8
        $streams[3].Write($data,0,24)
        $streams[3].Position = $f.Row + 56
        $streams[3].Write($data,24,16)
    }
    $streams[3].Flush($true)
}

# A single durable journal holds only the original changed bytes and the installation metadata.
# No paths from that journal are used for writes.
function Read-Journal {
    if (![IO.File]::Exists($journal)) { return $null }
    $len = [IO.FileInfo]::new($journal).Length
    if ($len -le $backup.Length + 32 -or $len -gt $backup.Length + 1048576) { throw 'BACKUP_ERROR：还原文件长度不正确。' }
    $data = [IO.File]::ReadAllBytes($journal)
    $hash = $hasher.ComputeHash($data,0,$data.Length-32)
    if ([Convert]::ToBase64String($hash) -cne [Convert]::ToBase64String($data,$data.Length-32,32)) {
        throw 'BACKUP_ERROR：安装记录校验失败，请保留还原文件。'
    }
    [Buffer]::BlockCopy($data,0,$backup,0,$backup.Length)
    $record = $utf8.GetString($data,$backup.Length,($data.Length-$backup.Length-32)) | ConvertFrom-Json
    if ($record.Version -ne $version -or $record.Payload -cne $pin -or (Get-Digest $backup) -cne $map.backupSha256 -or
        $record.Owned -lt 0 -or $record.Owned -gt 15) { throw 'BACKUP_ERROR：还原数据与汉化包不匹配。' }
    if ($null -ne $record.Pending) {
        $p = $record.Pending
        if ($p.Blocks.Length -ne $map.blocks -or $p.Blocks -notmatch '^[012]+$' -or
            ($p.Blocks.Contains('2') -and [Convert]::FromBase64String($p.Mask).Length -ne [Math]::Ceiling($backup.Length / 8.0)) -or
            $p.Rows -notmatch '^[01]{2}$' -or $p.Tail -notin 'Empty','Exact','Keep' -or
            $p.Add -lt 0 -or $p.Add -gt 15 -or $p.Remove -lt 0 -or $p.Remove -gt 15 -or
            ($p.Add -band $p.Remove) -or ($p.Remove -band (-bnot $record.Owned))) { throw 'BACKUP_ERROR：中断记录无效。' }
    }
    return $record
}
function Save-Journal($record) {
    Assert-NoLink $store
    [void][IO.Directory]::CreateDirectory($store)
    $head = $utf8.GetBytes(($record | ConvertTo-Json -Compress -Depth 5))
    $data = [byte[]]::new($backup.Length + $head.Length + 32)
    $backup.CopyTo($data,0)
    $head.CopyTo($data,$backup.Length)
    $hasher.ComputeHash($data,0,$data.Length-32).CopyTo($data,$data.Length-32)
    $tmp = $journal + '.' + [Guid]::NewGuid().ToString('N') + '.writing'
    Assert-NoLink $tmp
    $out = [IO.File]::Open($tmp,'CreateNew','Write','None')
    try {
        try { $out.Write($data,0,$data.Length); $out.Flush($true) } finally { $out.Dispose() }
        Assert-NoLink $journal
        if ([IO.File]::Exists($journal)) {
            [IO.File]::Replace($tmp,$journal,[System.Management.Automation.Language.NullString]::Value)
        } else { [IO.File]::Move($tmp,$journal) }
    } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
}
function Remove-Journal($record) {
    Assert-NoLink $journal
    [IO.File]::Delete($journal)
    try {
        $lic = [IO.Path]::Combine($root,'license')
        if ($record.NewLicenses -and [IO.Directory]::Exists($lic) -and [IO.Directory]::GetFileSystemEntries($lic).Length -eq 0) {
            Assert-NoLink $lic
            [IO.Directory]::Delete($lic,$false)
        }
        if ($record.NewStore -and [IO.Directory]::GetFileSystemEntries($store).Length -eq 0) { [IO.Directory]::Delete($store,$false) }
    } catch { Write-Host "还原记录已移除，保留目录 $store" }
}
function Get-InputState {
    $same = 0
    $other = 0
    for ($i = 0; $i -lt $map.inputFiles.Count; $i++) {
        $component = $map.inputFiles[$i]
        $path = [IO.Path]::Combine($root,$component.path)
        Assert-NoLink $path
        if ([IO.Directory]::Exists($path)) { $other = $other -bor (1 -shl $i); continue }
        if (![IO.File]::Exists($path)) { continue }
        if ([IO.FileInfo]::new($path).Length -eq $component.bytes.Length -and
            (Get-Digest ([IO.File]::ReadAllBytes($path))) -ceq $component.sha256) {
            $same = $same -bor (1 -shl $i)
        } else { $other = $other -bor (1 -shl $i) }
    }
    return [pscustomobject]@{ Same=$same; Other=$other }
}
function Test-SharedLoader {
    try {
        foreach ($file in [IO.Directory]::EnumerateFiles($root,'*.asi')) {
            if ([IO.Path]::GetFileName($file) -ne 'P5SUnicodeInput.asi') { return $true }
        }
        $queue = [Collections.Generic.Queue[string]]::new()
        foreach ($name in 'scripts','plugins') {
            $path = [IO.Path]::Combine($root,$name)
            if ([IO.Directory]::Exists($path)) { $queue.Enqueue($path) }
        }
        while ($queue.Count) {
            $folder = $queue.Dequeue()
            Assert-NoLink $folder
            foreach ($file in [IO.Directory]::EnumerateFiles($folder,'*.asi')) { return $true }
            foreach ($dir in [IO.Directory]::EnumerateDirectories($folder)) { $queue.Enqueue($dir) }
        }
    } catch { return $true }
    return $false
}
function New-InputPlan($files, [bool]$install) {
    $add = 0
    $remove = 0
    if ($install) {
        if (!$inputBuild) { throw 'INPUT_CONFLICT：当前 game.exe 的起名输入代码与组件不匹配。未改动游戏文件。' }
        if ($files.Other -band 5) {
            $name = if ($files.Other -band 1) { 'dinput8.dll' } else { 'P5SUnicodeInput.asi' }
            throw "INPUT_CONFLICT：$name 已有其他版本。请先处理同名组件。不会覆盖现有文件。"
        }
        $add = 15 -band (-bnot ($files.Same -bor $files.Other))
        if ($files.Other -band 10) { Write-Host '保留已有的第三方许可文件。' }
    } else {
        $remove = $state.Owned -band $files.Same
        if ($files.Other -band $state.Owned) { Write-Host '保留安装后由其他程序修改的输入组件。' }
        if ((Test-SharedLoader) -or (($files.Same -bor $files.Other) -band 4 -band (-bnot $remove))) {
            $remove = $remove -band 12
        }
        if (($files.Same -bor $files.Other) -band 1 -band (-bnot $remove)) { $remove = $remove -band 13 }
        if (($files.Same -bor $files.Other) -band 4 -band (-bnot $remove)) { $remove = $remove -band 7 }
        if (($files.Same -bor $files.Other) -band 1 -band (-bnot $remove)) { Write-Host '保留已有或共享的 dinput8.dll。' }
    }
    return [pscustomobject]@{ Add=$add; Remove=$remove }
}
function Assert-InputPlan($files,$plan) {
    $current = Get-InputState
    if ($current.Same -ne $files.Same -or $current.Other -ne $files.Other) {
        throw 'INPUT_CONFLICT：等待确认时输入组件发生变化，请重试。'
    }
    for ($i = 0; $i -lt $map.inputFiles.Count; $i++) {
        $bit = 1 -shl $i
        $path = [IO.Path]::Combine($root,$map.inputFiles[$i].path)
        if (($plan.Add -band $bit) -and [IO.File]::Exists([IO.Path]::GetDirectoryName($path))) {
            throw "INPUT_CONFLICT：安装目录被同名文件占用。$path"
        }
        if ($plan.Remove -band $bit) {
            if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReadOnly) {
                throw "INPUT_READONLY：将要移除的文件为只读。$path"
            }
            [IO.File]::Open($path,'Open','ReadWrite','None').Dispose()
        }
    }
}
function Set-InputFiles([int]$add, [int]$remove) {
    $status = Get-InputState
    if ($status.Other -band ($add -bor $remove)) { throw '输入组件在操作期间被改动，已保留现有文件。' }
    foreach ($i in 2,3,0,1) {
        $bit = 1 -shl $i
        if (!($remove -band $status.Same -band $bit)) { continue }
        $item = $map.inputFiles[$i]
        $path = [IO.Path]::Combine($root,$item.path)
        Assert-NoLink $path
        if ((Get-Digest ([IO.File]::ReadAllBytes($path))) -cne $item.sha256) { throw "组件刚刚发生变化。$path" }
        [IO.File]::Delete($path)
    }
    foreach ($i in 1,3,0,2) {
        $bit = 1 -shl $i
        if (!($add -band $bit) -or ($status.Same -band $bit)) { continue }
        $item = $map.inputFiles[$i]
        $path = [IO.Path]::Combine($root,$item.path)
        Assert-NoLink $path
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        $tmp = [IO.Path]::Combine($store,('component-' + $i + '.' + [Guid]::NewGuid().ToString('N') + '.writing'))
        Assert-NoLink $tmp
        $out = [IO.File]::Open($tmp,'CreateNew','Write','None')
        try {
            try { $out.Write($item.bytes,0,$item.bytes.Length); $out.Flush($true) } finally { $out.Dispose() }
            if ((Get-Digest ([IO.File]::ReadAllBytes($tmp))) -cne $item.sha256) { throw "组件暂存校验失败。$path" }
            [IO.File]::Move($tmp,$path)
        } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
    }
    $after = Get-InputState
    if (($after.Same -band $add) -ne $add -or (($after.Same -bor $after.Other) -band $remove)) {
        throw '输入组件写入校验失败。'
    }
}

function Set-ResourceState($now, $target) {
    $bin = $streams[0]
    if ($target.Tail -eq 'Exact' -and $now.Tail -ne 'Exact') {
        if ($now.Tail -notin 'Empty','Partial') { throw '字库追加区域已被其他内容占用。' }
        $bin.Position = $fonts.Base
        $bin.Write($fonts.Tail,0,$fonts.Tail.Length)
        $bin.Flush($true)
        if ((Get-TailStatus) -ne 'Exact') { throw '字库写入失败。' }
    }
    Set-Blocks $now.Blocks $target
    foreach ($f in $streams[0..2]) { $f.Flush($true) }
    Set-FontRows $now.Rows $target.Rows
    if ($target.Tail -eq 'Empty' -and $now.Tail -ne 'Empty') {
        # Truncation requires an exact match with our own append, including alignment bytes.
        if ((Get-TailStatus) -notin 'Exact','Partial') { throw '字库后出现其他数据，已保留。' }
        $bin.SetLength($fonts.Base)
        $bin.Flush($true)
    }
    if ((Get-BlockFlags $false) -cne $target.Blocks -or (Get-FontFlags $false) -cne $target.Rows -or
        ($target.Blocks.Contains('2') -and (Get-MixedMask $target.Blocks) -cne $target.Mask) -or
        ($target.Tail -ne 'Keep' -and (Get-TailStatus) -ne $target.Tail)) { throw '汉化资源回读校验失败。' }
}
function Get-Current([bool]$newInstall, [bool]$recovering) {
    $rows = Get-FontFlags $recovering
    $tail = Get-TailStatus
    $blocks = Get-BlockFlags $newInstall
    return [pscustomobject]@{ Blocks=$blocks; Rows=$rows; Tail=$tail }
}
function Restore-Transaction($prior) {
    $p = $prior.Pending
    if (!$p) { throw '没有中断的操作可恢复。' }
    $now = Get-Current $false $true
    $files = Get-InputState
    if ($files.Other -band ($p.Add -bor $p.Remove)) { throw '中断后输入文件被其他程序修改，保留还原记录。' }
    if (($p.Tail -ne 'Keep') -and ($now.Tail -notin 'Empty','Partial','Exact')) {
        throw '中断后字库区域被其他程序修改，请保留还原记录。'
    }
    Set-ResourceState $now $p
    Set-InputFiles $p.Remove $p.Add
    if ($p.New) { Remove-Journal $prior }
    else { $prior.Pending = $null; Save-Journal $prior }
    Write-Host 'RECOVERY_SUCCESS：已恢复到上次操作前的状态。'
}
function Invoke-Change {
    $fresh = $null -eq $state
    if ($fresh) {
        $last = $map.resources | Where-Object { $_.archive -eq 0 -and $_.rowSize -eq 69 }
        $state = [pscustomobject]@{ Version=$version; Payload=$pin; Base=$streams[0].Length
            NewStore=![IO.Directory]::Exists($store); NewLicenses=![IO.Directory]::Exists([IO.Path]::Combine($root,'license'))
            Pad=[Convert]::ToBase64String((Read-At $streams[3] ($last.row+69) 3)); Owned=0; Pending=$null }
    }
    $fonts = New-FontPlan $state.Base $state.Pad
    if ($state.Pending) {
        if ($action -eq 'Check') { Write-Host 'CHECK_PENDING：请恢复上次中断的操作。'; return 3 }
        Confirm-Change '检测到中断操作，将先恢复操作前的状态。'
        Restore-Transaction $state
        if ($action -ne 'Recover') { Write-Host '请再次运行所需操作。' }
        return 0
    }
    if ($action -eq 'Recover') { Write-Host '目前没有中断的操作。'; return 0 }

    try { $now = Get-Current $fresh $false }
    catch {
        if ($legacyInstalled -and $fresh) {
            throw ('LEGACY_INSTALL：检测到旧汉化安装记录和非原版目标。请先用旧版 Uninstall.cmd 卸载。' + $_.Exception.Message)
        }
        throw
    }
    $files = Get-InputState
    $original = $now.Blocks -notmatch '[^0]' -and $now.Rows -eq '00'
    if ($fresh -and $legacyInstalled -and $original) {
        Write-Host '旧版记录仍在，但目标文件已恢复。保留旧记录，按当前资源处理。'
    }
    $translated = $now.Blocks -notmatch '[^1]' -and $now.Rows -eq '11' -and $now.Tail -in 'Exact','Shared'
    $inputReady = ($files.Same -band 5) -eq 5 -and $inputBuild
    if ($action -eq 'Check') {
        if (!$ready) { return 3 }
        if ($translated -and $inputReady -and !$fresh) {
            Write-Host 'CHECK_INSTALLED_OK：简中文本、界面、字库与起名组件完整。'; return 0
        }
        if ($original -and $fresh) {
            if (!$inputBuild -or ($files.Other -band 5)) { Write-Host 'INPUT_CONFLICT：请检查游戏版本或现有输入组件。'; return 3 }
            Write-Host 'CHECK_ORIGINAL_OK：汉化目标为原版，可以安装。'; return 0
        }
        Write-Host 'CHECK_MIXED：可用 Install.cmd 补齐或用 Uninstall.cmd 还原。'; return 3
    }

    $install = $action -eq 'Install'
    if (!$install -and $fresh) {
        if (!$original) { throw '没有可用的还原记录，未写入文件。' }
        Write-Host 'ALREADY_UNINSTALLED：未安装本版本，现有文件均已保留。'; return 0
    }
    $plan = New-InputPlan $files $install
    if ($install -and $translated -and !$plan.Add) { Write-Host 'ALREADY_INSTALLED：完整汉化已安装。'; return 0 }
    if ($fresh -and !$original) { throw '请先用旧版安装包卸载原有汉化。' }
    if ($install -and $now.Tail -notin 'Empty','Exact','Shared') {
        throw '字库目标区域发生冲突。请先运行 Uninstall.cmd 恢复索引并保留其他数据。'
    }
    $mode = if ($now.Tail -in 'Empty','Exact') { $now.Tail } else { 'Keep' }
    $pre = [pscustomobject]@{ New=$fresh; Blocks=$now.Blocks; Rows=$now.Rows; Tail=$mode; Mask=(Get-MixedMask $now.Blocks)
                             Add=$plan.Add; Remove=$plan.Remove }
    $target = [pscustomobject]@{ Blocks='0' * $map.blocks; Rows='00'; Tail='Empty' }
    if ($install) { $target.Blocks = '1' * $map.blocks; $target.Rows = '11'; $target.Tail = 'Exact' }
    if ($mode -eq 'Keep') {
        $target.Tail = 'Keep'
        if (!$install -and $now.Tail -ne 'Short') { Write-Host 'PRESERVED_TAIL：字库区或其后存在其他数据。只还原索引，保留该段。' }
    }
    $required = 2L * $backup.Length + 4194304L
    if ($install -and $now.Tail -eq 'Empty') { $required += $fonts.Tail.Length }
    if ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($root)).AvailableFreeSpace -lt $required) { throw '游戏磁盘剩余空间不足。' }
    if ($install) { Confirm-Change '将安装简中文本、界面、字库和中文起名组件。请将 Steam 游戏语言设为繁体中文。' }
    else { Confirm-Change '将还原汉化改动，保留其他资源及共享加载器。' }
    Assert-GameClosed
    if (!(Test-SteamReady)) { throw '请先完成 Steam 设置或更新。' }
    Assert-InputPlan $files $plan
    $state.Pending = $pre
    Save-Journal $state
    try {
        Set-ResourceState $now $target
        Set-InputFiles $plan.Add $plan.Remove
        if ($install) {
            if (((Get-InputState).Same -band 5) -ne 5) { throw '输入组件不完整。' }
            $state.Owned = $state.Owned -bor $plan.Add
            $state.Pending = $null
            Save-Journal $state
        } else { Remove-Journal $state }
    } catch {
        $reason = $_.Exception.Message
        try {
            $prior = Read-Journal
            if ($prior -and $prior.Pending) { Restore-Transaction $prior }
        } catch { throw "RECOVERY_REQUIRED：$reason 恢复未完成，请保留 $journal 。$($_.Exception.Message)" }
        throw "操作已取消。$reason"
    }
    if ($install) { Write-Host 'INSTALL_SUCCESS：简体中文汉化及起名组件安装完成。请保留游戏目录中的还原记录。' }
    else { Write-Host 'UNINSTALL_SUCCESS：汉化已卸载。' }
    return 0
}

function Start-Patch {
    Write-Host "P5S 简体中文补丁 v$version"
    if ($action -eq 'Credits') {
        Write-Host @"
P5S 简体中文补丁 v1.2.0 — 署名与使用说明



原作

Persona 5 Strikers 的原始游戏内容及相关商标归 ATLUS / SEGA、KOEI TECMO GAMES 等各自权利人所有。本补丁是玩家制作的非官方修改，与上述公司或 Nexus Mods 无隶属或背书关系。



汉化与界面适配

P5S 简中汉化项目：文本整理、用词修订、界面素材适配、字库处理、安装与游戏实测。

部分界面素材使用 GPT Image 生成后进行适配和核验；代码与文档制作使用 AI 工具。发布页应如实标注相应 AI 标签。



字体

当前 C 档主字库来源为 SimHei / 中易黑体。Mod 作者已确认持有将转换字库随本 Mod 公开分发的相应授权。

本包不含原始 SimHei.ttf。该授权声明不向玩家授予单独提取、修改用途或再次分发相关字体素材的权利；相关字体权利仍属于其原权利人。



开发工具参考

Cethleann（游戏资源格式研究）：https://github.com/neptuwunium/Cethleann

OpenCC（繁简转换）：https://github.com/BYVoid/OpenCC

Pillow、NumPy（离线图像处理及核验）。这些开发工具无需玩家另行安装。

安装器本身使用 Windows .NET Framework，仅执行本地文件校验、差分应用、备份和恢复，不连接互联网。



使用与再分发

玩家可免费安装本补丁以供个人游戏使用。完整游戏、存档和账号内容不随补丁提供。

未另外获得许可前，请勿将本包及其中素材重新上传至其他站点、用于收费包，或单独提取第三方素材再分发。希望制作兼容补丁或再发布时，请先联系 Mod 作者，并遵守相关第三方授权。

源码和制作记录由作者另行保留；第三方游戏素材或字体权利不因本补丁而转让。


输入支持组件采用 MinHook，自动加载采用 Ultimate ASI Loader，相关第三方许可随组件提供。
"@
        return 0
    }
    if ($action -notin 'Install','Uninstall','Recover','Check') { throw '无法识别操作。' }
    $map = Read-Package
    $root = [IO.Path]::GetFullPath((Find-Game)).TrimEnd('\','/')
    $exe = [IO.Path]::Combine($root,'game.exe')
    $store = [IO.Path]::Combine($root,$storeName)
    $journal = [IO.Path]::Combine($store,"restore-v$version.bin")
    if (![IO.File]::Exists($exe)) { throw '请选择包含 game.exe 的 P5S 目录。' }
    Write-Host "游戏目录  $root"
    $name = 'Local\P5S_SC_' + (Get-Digest ($utf8.GetBytes($root.ToUpperInvariant()))).Substring(0,24)
    $script:gate = [Threading.Mutex]::new($false,$name)
    try { $script:locked = $gate.WaitOne(0) } catch [Threading.AbandonedMutexException] { $script:locked = $true }
    if (!$locked) { throw '其他补丁操作正在运行。' }
    Assert-NoLink $exe
    Assert-NoLink $journal
    $legacyInstalled = $false
    $legacy = [IO.Path]::Combine($store,'state.json')
    if ([IO.File]::Exists($legacy)) {
        Assert-NoLink $legacy
        $old = [IO.File]::ReadAllText($legacy) | ConvertFrom-Json
        if ($old.ModId -ne 'p5s-simplified-chinese' -or $old.Status -notin 'Uninstalled','Recovered','Installed' -or $old.Transaction) {
            throw 'LEGACY_INSTALL：检测到旧版安装记录。请先用对应旧版的 Uninstall.cmd 卸载或恢复，再安装新版。'
        }
        $legacyInstalled = $old.Status -eq 'Installed'
    }
    $inputBuild = Test-InputBuild
    $ready = Test-SteamReady
    if ($action -ne 'Check') {
        if (!$ready) { throw 'Steam 状态未就绪，本次未写入。' }
        Assert-GameClosed
    }
    $backup = [byte[]]::new($map.backupBytes)
    $state = Read-Journal
    for ($i = 0; $i -lt $map.paths.Count; $i++) {
        $path = [IO.Path]::Combine($root,$map.paths[$i])
        Assert-NoLink $path
        if (![IO.File]::Exists($path)) { throw "缺少所需游戏文件。$path" }
        if ($i -eq 4 -or $action -eq 'Check') {
            $script:streams += [IO.File]::Open($path,'Open','Read','Read')
        } else {
            $script:streams += [IO.File]::Open($path,'Open','ReadWrite','None')
        }
    }
    Assert-ResourceHeaders
    return Invoke-Change
}
try { $code = Start-Patch }
catch [OperationCanceledException] { Write-Host '已取消。'; $code = 2 }
catch {
    Write-Host ('FAILED：' + $_.Exception.Message)
    Write-Host ('脚本行号 ' + $_.InvocationInfo.ScriptLineNumber)
    $code = 1
} finally {
    foreach ($stream in $streams) { $stream.Dispose() }
    if ($locked) { $gate.ReleaseMutex() }
    if ($gate) { $gate.Dispose() }
    $hasher.Dispose()
}
exit $code

