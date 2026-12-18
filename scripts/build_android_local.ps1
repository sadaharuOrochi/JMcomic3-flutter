[CmdletBinding()]
param(
    [ValidateSet('arm64-v8a', 'armeabi-v7a')]
    [string]$Abi = 'arm64-v8a',
    [switch]$NoDebugSign,
    [switch]$Obfuscate
)

# Local Android APK build for a checkout that only ships the prebuilt
# android/app/src/main/jniLibs/librust.so files and has no private Rust backend.
#
# It mirrors run_windows_local.ps1: use the repo toolchains instead of the
# machine PATH, and build a Java trust store from the Windows root CAs because
# some networks intercept TLS (the JDK cacerts then rejects Gradle/Maven).
$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$flutterBin = Join-Path $root '_flutter\flutter\bin'
$jdk = Join-Path $root 'toolchains\jdk-21'
$sdk = Join-Path $root 'toolchains\android-sdk'
$gradleHome = Join-Path $root '_cache\gradle'
$pubCache = Join-Path $root '_cache\pub-cache'
$appData = Join-Path $root '_cache\appdata'
$tempDir = Join-Path $root '_cache\tmp'

foreach ($p in @($gradleHome, $pubCache, $appData, $tempDir, (Join-Path $appData 'Local'), (Join-Path $appData 'Roaming'), (Join-Path $appData 'home'))) {
    New-Item -ItemType Directory -Force -Path $p | Out-Null
}

foreach ($p in @((Join-Path $flutterBin 'flutter.bat'), (Join-Path $jdk 'bin\java.exe'), $sdk)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "Missing toolchain: $p" }
}

$env:JAVA_HOME = $jdk
$env:ANDROID_HOME = $sdk
$env:ANDROID_SDK_ROOT = $sdk
$env:GRADLE_USER_HOME = $gradleHome
$env:PUB_CACHE = $pubCache
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
$env:LOCALAPPDATA = Join-Path $appData 'Local'
$env:APPDATA = Join-Path $appData 'Roaming'
$env:TEMP = $tempDir
$env:TMP = $tempDir

$trustStore = Join-Path $appData 'java-trust.p12'
if (-not (Test-Path -LiteralPath $trustStore)) {
    $keytool = Join-Path $jdk 'bin\keytool.exe'
    $certDir = Join-Path $tempDir 'win-ca'
    New-Item -ItemType Directory -Force -Path $certDir | Out-Null
    Remove-Item -LiteralPath $trustStore -ErrorAction SilentlyContinue
    $seen = @{}
    $i = 0
    foreach ($cert in @(Get-ChildItem Cert:\LocalMachine\Root, Cert:\CurrentUser\Root)) {
        if ($seen.ContainsKey($cert.Thumbprint)) { continue }
        $seen[$cert.Thumbprint] = $true
        $file = Join-Path $certDir "ca-$i.cer"
        [IO.File]::WriteAllBytes($file, $cert.RawData)
        $import = "-importcert -noprompt -alias ca$i -file `"$file`" -keystore `"$trustStore`" -storetype PKCS12 -storepass changeit"
        & cmd.exe /d /s /c "`"$keytool`" $import >nul 2>&1"
        $i++
    }
    if (-not (Test-Path -LiteralPath $trustStore)) { throw 'Could not build the Java trust store.' }
    Write-Host "Java trust store ready: $trustStore" -ForegroundColor DarkGray
}

$env:JAVA_TOOL_OPTIONS = (@(
        "-Djavax.net.ssl.trustStore=$trustStore"
        '-Djavax.net.ssl.trustStorePassword=changeit'
        '-Djavax.net.ssl.trustStoreType=PKCS12'
        "-Duser.home=$(Join-Path $appData 'home')"
    ) -join ' ')

$env:Path = "$jdk\bin;$flutterBin;$env:Path"

# -DebugSign needs a debug keystore; create the standard one when missing so a
# fresh checkout can still produce an installable test APK.
if (-not $NoDebugSign) {
    $debugKeystore = Join-Path $env:USERPROFILE '.android\debug.keystore'
    if (-not (Test-Path -LiteralPath $debugKeystore)) {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $debugKeystore) | Out-Null
        $generate = "-genkeypair -keystore `"$debugKeystore`" -storetype PKCS12 -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 -dname `"CN=Android Debug,O=Android,C=US`""
        & cmd.exe /d /s /c "`"$(Join-Path $jdk 'bin\keytool.exe')`" $generate >nul 2>&1"
        if (-not (Test-Path -LiteralPath $debugKeystore)) { throw 'Could not create the debug keystore.' }
    }
}

$buildParams = @{
    Abi       = $Abi
    ApkOnly   = $true
    NoPubGet  = $false
    DebugSign = (-not $NoDebugSign)
}
if ($Obfuscate) {
    $buildParams['Obfuscate'] = $true
} else {
    $buildParams['NoObfuscate'] = $true
}

& (Join-Path $PSScriptRoot 'build_android_release_split.ps1') @buildParams
if ($LASTEXITCODE -ne 0) { throw "Android build failed: $LASTEXITCODE" }

Get-ChildItem -LiteralPath (Join-Path $root 'build\app\outputs\flutter-apk') -Filter 'app-*-release.apk' |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1 |
    ForEach-Object { Write-Host "APK: $($_.FullName)" -ForegroundColor Green }
