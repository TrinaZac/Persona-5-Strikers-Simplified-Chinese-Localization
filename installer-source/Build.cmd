@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "P5S_BUILD=%~f0"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "$s=[IO.File]::ReadAllText($env:P5S_BUILD,[Text.Encoding]::UTF8); . ([scriptblock]::Create($s.Substring($s.LastIndexOf(':SOURCE')+7)))"
exit /b %ERRORLEVEL%
:SOURCE
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$root = [IO.Path]::GetDirectoryName($env:P5S_BUILD)
$utf8 = [Text.UTF8Encoding]::new($false)
$lf = [string][char]10
$crlf = [Environment]::NewLine
function Read-Source([string]$rel) {
    return [IO.File]::ReadAllText([IO.Path]::Combine($root,$rel),$utf8).Replace($crlf,$lf)
}
function Verify-Input([byte[]]$bytes, [string]$sha, [string]$name) {
    $h = [Security.Cryptography.SHA256]::Create()
    try {
        if ([BitConverter]::ToString($h.ComputeHash($bytes)).Replace('-','') -ne $sha) { throw "SHA-256 mismatch: $name" }
    } finally { $h.Dispose() }
}
$review = (Read-Source 'review/release-file-hashes.json') | ConvertFrom-Json
$archive = [IO.Path]::Combine([IO.Path]::GetDirectoryName($root),$review.zip)
$source = Read-Source 'src/patch.ps1'
$template = Read-Source 'src/launcher.cmd.in'
$credits = (Read-Source 'src/Credits.txt').Trim()
$data = 'P5S-Simplified-Chinese.p5sc'
$pin = $review.files.$data.sha256
$files = @{}
foreach ($action in 'Install','Uninstall') {
    $text = $template.Replace('@@RUNTIME@@',$source).Replace('@@ACTION@@',$action)
    $text = $text.Replace('@@VERSION@@',$review.version).Replace('@@DATA@@',$data).Replace('@@PIN@@',$pin).Replace('@@CREDITS@@',$credits)
    $name = $action + '.cmd'
    $files[$name] = $utf8.GetBytes($text.Replace($lf,$crlf))
    Verify-Input $files[$name] $review.files.$name.sha256 $name
}
if ([IO.File]::Exists($archive)) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    Verify-Input ([IO.File]::ReadAllBytes($archive)) $review.sha256 $review.zip
    $z = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $entry = $z.GetEntry('P5S-Simplified-Chinese-v'+$review.version+'/'+$data)
        if (!$entry -or $entry.Length -ne $review.files.$data.bytes) { throw 'Missing localization payload' }
        $br = [IO.BinaryReader]::new($entry.Open())
        try { $files[$data] = $br.ReadBytes([int]$entry.Length) } finally { $br.Dispose() }
        Verify-Input $files[$data] $pin $data
    } finally { $z.Dispose() }
} else { Write-Host 'Building scripts only. Place the published ZIP in the repository root to include the data.' }
$out = [IO.Path]::Combine($root,'build')
[void][IO.Directory]::CreateDirectory($out)
if ([IO.File]::GetAttributes($out) -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked output directory' }
foreach ($name in $files.Keys) {
    $path = [IO.Path]::Combine($out,$name)
    if ([IO.File]::Exists($path) -and ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint)) { throw 'Linked output file' }
    [IO.File]::WriteAllBytes($path,$files[$name])
    Verify-Input ([IO.File]::ReadAllBytes($path)) $review.files.$name.sha256 $name
    Write-Host "Verified $name"
}
Write-Host "Build complete: $out"
exit 0
