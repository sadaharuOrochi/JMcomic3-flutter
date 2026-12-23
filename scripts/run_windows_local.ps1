[CmdletBinding()]
param(
    [switch]$NoRun,
    [string]$ReleaseZip = ''
)

# 本地 Windows 桌面运行脚本（不需要私有 Rust 后端仓库）。
# 思路：本机只编译 Dart 侧，产出 data\app.so 与 data\flutter_assets；
# 运行时使用官方 v1.8.26+155 Windows 发行包里的 jmcomic3.exe，
# 它自带与 ci/backend.commit.txt 一致的 Rust 后端，只需替换 Dart 快照即可。
$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$flutter = Join-Path $root '_flutter\flutter\bin\flutter.bat'
$vsRoot = Join-Path $root 'toolchains\vs2022'
$vsDevCmd = Join-Path $vsRoot 'Common7\Tools\VsDevCmd.bat'
$stubDir = Join-Path $root '_cache\stub_rust'
$rustLib = Join-Path $root 'windows\rust.lib'
$releaseDir = Join-Path $root '_cache\release-windows'
$outDir = Join-Path $root 'dist\windows-local'
$releaseUrl = 'https://github.com/MrYu-G/JMcomic3-flutter/releases/download/v1.8.26%2B155/Jmcomic3-windows-x64-v1.8.26+155.zip'

if (-not (Test-Path -LiteralPath $flutter -PathType Leaf)) {
    throw "Flutter SDK 未就绪：$flutter"
}

$env:PUB_CACHE = Join-Path $root '_cache\pub-cache'

& $flutter pub get --enforce-lockfile
if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed: $LASTEXITCODE" }

# 没有开启 Windows 开发者模式时 flutter 无法创建插件软链接，这里用目录联接（junction）代替。
$links = Join-Path $root 'windows\flutter\ephemeral\.plugin_symlinks'
New-Item -ItemType Directory -Force -Path $links | Out-Null
$depsFile = Join-Path $root '.flutter-plugins-dependencies'
if (Test-Path -LiteralPath $depsFile -PathType Leaf) {
    $deps = Get-Content -LiteralPath $depsFile -Raw | ConvertFrom-Json
    foreach ($plugin in $deps.plugins.windows) {
        $link = Join-Path $links $plugin.name
        $target = $plugin.path.TrimEnd('\')
        if (-not (Test-Path -LiteralPath $link)) {
            & cmd /c mklink /J "$link" "$target" | Out-Null
        }
    }
}

# 占位 rust.lib：只提供 init_ffi / invoke_ffi / free_str_ffi 三个符号，让本机构建能链接通过。
# 它不会用于最终运行（运行时用的是发行包自带的 exe）。
if (-not (Test-Path -LiteralPath $rustLib -PathType Leaf)) {
    New-Item -ItemType Directory -Force -Path $stubDir | Out-Null
    @'
#include <stdlib.h>
extern "C" {
void init_ffi(const char* path) { (void)path; }
char* invoke_ffi(const char* params) {
  (void)params;
  const char* s = "{\"error_message\":\"\",\"response_data\":null}";
  unsigned long long n = 0;
  while (s[n]) n++;
  char* out = (char*)malloc(n + 1);
  if (out) { for (unsigned long long i = 0; i <= n; i++) out[i] = s[i]; }
  return out;
}
void free_str_ffi(char* ptr) { free(ptr); }
}
'@ | Set-Content -LiteralPath (Join-Path $stubDir 'stub.cpp') -Encoding ASCII
    $cmd = "`"$vsDevCmd`" -arch=x64 -host_arch=x64 >nul && cl /nologo /O2 /MT /c /Fo`"$stubDir\stub.obj`" `"$stubDir\stub.cpp`" && lib /nologo /out:`"$rustLib`" `"$stubDir\stub.obj`""
    & cmd.exe /d /s /c "`"$cmd`""
    if (-not (Test-Path -LiteralPath $rustLib -PathType Leaf)) { throw '占位 windows/rust.lib 生成失败' }
}

& $flutter build windows --release --no-pub
if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed: $LASTEXITCODE" }

$builtData = Join-Path $root 'build\windows\x64\runner\Release\data'
if (-not (Test-Path -LiteralPath (Join-Path $builtData 'app.so') -PathType Leaf)) {
    throw "未找到构建产物：$builtData\app.so"
}

# 运行时外壳：官方发行包（含 Rust 后端 exe、flutter_windows.dll 与插件 DLL）
if (-not (Test-Path -LiteralPath (Join-Path $releaseDir 'jmcomic3.exe') -PathType Leaf)) {
    $zip = if ($ReleaseZip) { $ReleaseZip } else { Join-Path $root '_cache\Jmcomic3-windows-x64-release.zip' }
    if (-not (Test-Path -LiteralPath $zip -PathType Leaf)) {
        & curl.exe -L --fail -m 900 -o $zip $releaseUrl
        if ($LASTEXITCODE -ne 0) { throw '下载发行包失败，可用 -ReleaseZip 指定本地 zip' }
    }
    Expand-Archive -LiteralPath $zip -DestinationPath $releaseDir -Force
}

New-Item -ItemType Directory -Force -Path $outDir | Out-Null
Copy-Item -Path (Join-Path $releaseDir '*') -Destination $outDir -Recurse -Force
Remove-Item -LiteralPath (Join-Path $outDir 'data') -Recurse -Force -ErrorAction SilentlyContinue
Copy-Item -LiteralPath $builtData -Destination (Join-Path $outDir 'data') -Recurse -Force

# 新插件（sqlite3_flutter_libs）的原生 DLL 在构建输出根目录，需要跟到发行外壳旁边。
$builtRelease = Split-Path -Parent $builtData
Get-ChildItem -LiteralPath $builtRelease -Filter 'sqlite3*.dll' -File -ErrorAction SilentlyContinue |
    ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $outDir -Force }

$exe = Join-Path $outDir 'jmcomic3.exe'
Write-Host "本地桌面版已更新：$exe" -ForegroundColor Green
if (-not $NoRun) {
    Start-Process -FilePath $exe -WorkingDirectory $outDir
    Write-Host '已启动 JMcomic3。'
}
