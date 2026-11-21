param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$')]
    [string]$ChallengeId
)

$ErrorActionPreference = 'Stop'
$dartCommand = Get-Command dart -ErrorAction SilentlyContinue
if (-not $dartCommand) {
    throw 'The Dart SDK command is unavailable.'
}
$dartExecutable = $dartCommand.Source
if ($dartExecutable -match '(?i)\\dart\.bat$') {
    $dartExecutable = Join-Path (Split-Path -Parent $dartExecutable) 'cache\dart-sdk\bin\dart.exe'
}
if (-not (Test-Path -LiteralPath $dartExecutable)) {
    throw 'The Dart SDK executable could not be resolved.'
}
$secretDirectory = Join-Path $env:LOCALAPPDATA 'City6\secrets'
$runnerPasswordPath = Join-Path $secretDirectory 'city6_test_runner.secret'
$testSecretsPath = Join-Path $secretDirectory 'city6_test_backend\passenger_sms_e2e.xml'

if (-not (Test-Path -LiteralPath $runnerPasswordPath) -or
    -not (Test-Path -LiteralPath $testSecretsPath)) {
    throw 'The protected isolated test credential store is unavailable.'
}

$protected = Import-Clixml -LiteralPath $testSecretsPath
$mockSecure = $protected['CITY6_TEST_SMS_MOCK_SECRET']
if ($mockSecure -isnot [System.Security.SecureString]) {
    throw 'The test-only Mock SMS secret is unavailable.'
}
$mockSecret = [Net.NetworkCredential]::new('', $mockSecure).Password
if ($mockSecret.Length -lt 32) {
    throw 'The test-only Mock SMS secret does not meet the minimum length.'
}

$env:CITY6_DB_NAME = 'city6_test'
$env:CITY6_DB_PORT = '5433'
$env:CITY6_TEST_DB_PORT = '5433'
$env:CITY6_TEST_DB_USER = 'city6_test_runner'
$env:CITY6_TEST_DB_PASSWORD = [IO.File]::ReadAllText($runnerPasswordPath).Trim()
$env:CITY6_SMS_PROVIDER = 'mock'
$env:CITY6_TEST_SMS_MOCK_SECRET = $mockSecret
$mockSecret = $null

Push-Location (Join-Path $PSScriptRoot '..')
try {
    & $dartExecutable run tool/passenger_test_sms_code.dart $ChallengeId
    if ($LASTEXITCODE -ne 0) {
        throw 'The isolated Mock SMS helper failed its database or challenge checks.'
    }
} finally {
    Pop-Location
    foreach ($name in @(
        'CITY6_DB_NAME','CITY6_DB_PORT','CITY6_TEST_DB_PORT',
        'CITY6_TEST_DB_USER','CITY6_TEST_DB_PASSWORD',
        'CITY6_SMS_PROVIDER','CITY6_TEST_SMS_MOCK_SECRET'
    )) {
        Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue
    }
}
