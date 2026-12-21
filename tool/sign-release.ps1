# Sign a compiled unsigned APK without placing a keystore or plaintext password in the project.
param(
    [Parameter(Mandatory)][string]$JavaHome,
    [Parameter(Mandatory)][string]$BuildTools,
    [switch]$Initialize
)
$ErrorActionPreference = 'Stop'
$identity = 'app.peachcine.android'
$dir = Join-Path $env:LOCALAPPDATA "$identity\signing"
$key = Join-Path $dir "$identity-release.jks"
$protected = Join-Path $dir "$identity-release.dpapi"
$root = Split-Path -Parent $PSScriptRoot
$apk = Join-Path $root 'build\app\outputs\flutter-apk\app-release.apk'
$releaseDir = Join-Path $root 'release'
$target = Join-Path $releaseDir "$identity-signed.apk"
$java = Join-Path $JavaHome 'bin\java.exe'
$keytool = Join-Path $JavaHome 'bin\keytool.exe'
$signer = Join-Path $BuildTools 'lib\apksigner.jar'
foreach ($file in @($java,$keytool,$signer,$apk)) {
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing $file" }
}
if (Test-Path -LiteralPath (Join-Path $root "android\$identity-signing.properties")) {
    throw 'This project already uses Gradle signing. Do not replace its identity.'
}
$ErrorActionPreference = 'Continue'
& $java --enable-native-access=ALL-UNNAMED -jar $signer verify $apk 2>&1 | Out-Null
$ErrorActionPreference = 'Stop'
if ($LASTEXITCODE -eq 0) { throw 'Input is already signed.' }
try {
    if ($Initialize) {
        if ((Test-Path -LiteralPath $key) -or (Test-Path -LiteralPath $protected)) {
            throw 'Signing identity exists. Run without -Initialize.'
        }
        [void][IO.Directory]::CreateDirectory($dir)
        $random = [byte[]]::new(32)
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        $rng.GetBytes($random)
        $rng.Dispose()
        $secret = ConvertTo-SecureString -AsPlainText -Force -String ([Convert]::ToBase64String($random))
        $secret | ConvertFrom-SecureString | Set-Content -LiteralPath $protected -Encoding ascii -NoNewline
    }
    $secret = Get-Content -LiteralPath $protected -Raw | ConvertTo-SecureString
    $env:PEACHCINE_STORE_PASS = [Net.NetworkCredential]::new('', $secret).Password
    if ($Initialize) {
        & $keytool -genkeypair -storetype PKCS12 -keystore $key -storepass:env PEACHCINE_STORE_PASS -alias $identity -keyalg RSA -keysize 3072 -validity 10000 -dname "CN=$identity"
        if ($LASTEXITCODE) { throw 'Key generation failed.' }
    }
    [void][IO.Directory]::CreateDirectory($releaseDir)
    & $java --enable-native-access=ALL-UNNAMED -jar $signer sign --ks $key --ks-key-alias $identity --ks-pass env:PEACHCINE_STORE_PASS --v4-signing-enabled false --out $target $apk
    if ($LASTEXITCODE) { throw 'Signing failed.' }
    & $java --enable-native-access=ALL-UNNAMED -jar $signer verify --print-certs $target
    if ($LASTEXITCODE) { throw 'Signature verification failed.' }
    Get-FileHash -LiteralPath $target -Algorithm SHA256
} finally {
    $env:PEACHCINE_STORE_PASS = $null
}
