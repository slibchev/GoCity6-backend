$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$dataDirectory = Join-Path $env:LOCALAPPDATA 'City6\postgresql\city6_test_5433_completed_20261112\data'
$testSecretsPath = Join-Path $env:LOCALAPPDATA 'City6\secrets\city6_test_backend\passenger_sms_e2e.xml'
$runnerPasswordPath = Join-Path $env:LOCALAPPDATA 'City6\secrets\city6_test_runner.secret'
$postgresBin = Join-Path $env:ProgramFiles 'PostgreSQL\18\bin'
$pgControlData = Join-Path $postgresBin 'pg_controldata.exe'
$pgCtl = Join-Path $postgresBin 'pg_ctl.exe'
$pgIsReady = Join-Path $postgresBin 'pg_isready.exe'
$psql = Join-Path $postgresBin 'psql.exe'
$dartCommand = Get-Command dart -ErrorAction SilentlyContinue
if (-not $dartCommand) {
    throw 'The Dart SDK command is unavailable.'
}
$dartExecutable = $dartCommand.Source
if ($dartExecutable -match '(?i)\\dart\.bat$') {
    $dartBin = Split-Path -Parent $dartExecutable
    $dartExecutable = Join-Path $dartBin 'cache\dart-sdk\bin\dart.exe'
}
if (-not (Test-Path -LiteralPath $dartExecutable)) {
    throw 'The Dart SDK executable could not be resolved.'
}

function Stop-SafeStart([string]$Message) {
    throw $Message
}

if (-not (Test-Path -LiteralPath $dataDirectory)) {
    Stop-SafeStart 'The original isolated city6_test data directory is missing.'
}
if (-not (Test-Path -LiteralPath $testSecretsPath)) {
    Stop-SafeStart 'The protected test-only secret store is missing; initialize it first.'
}
if (-not (Test-Path -LiteralPath $runnerPasswordPath)) {
    Stop-SafeStart 'The protected city6_test_runner credential is missing.'
}
foreach ($binary in @($pgControlData, $pgCtl, $pgIsReady, $psql)) {
    if (-not (Test-Path -LiteralPath $binary)) {
        Stop-SafeStart 'A required PostgreSQL 18 client binary is missing.'
    }
}

$systemIdentifier = (& $pgControlData $dataDirectory | Select-String 'Database system identifier').Line
if ($systemIdentifier -notmatch '7707046228970630676') {
    Stop-SafeStart 'The PostgreSQL system identifier does not match the approved test cluster.'
}

$status = (& $pgCtl status -D $dataDirectory 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $status -notmatch 'server is running') {
    Stop-SafeStart 'The original isolated PostgreSQL cluster is not running; start it separately before this script.'
}

$postmasterPidPath = Join-Path $dataDirectory 'postmaster.pid'
if (-not (Test-Path -LiteralPath $postmasterPidPath)) {
    Stop-SafeStart 'The isolated PostgreSQL postmaster identity file is missing.'
}
$postmaster = Get-Content -LiteralPath $postmasterPidPath
$pgListeners = @(Get-NetTCPConnection -State Listen -LocalPort 5433 -ErrorAction SilentlyContinue)
if ($pgListeners.Count -ne 1 -or
    $pgListeners[0].LocalAddress -ne '127.0.0.1' -or
    [string]$pgListeners[0].OwningProcess -ne $postmaster[0]) {
    Stop-SafeStart 'Port 5433 is not exclusively served by the approved loopback test cluster.'
}
$pgProcess = Get-CimInstance Win32_Process -Filter "ProcessId=$($postmaster[0])" -ErrorAction SilentlyContinue
$normalizedDataDirectory = $dataDirectory.Replace('\', '/')
if (-not $pgProcess -or
    $pgProcess.Name -ne 'postgres.exe' -or
    $pgProcess.CommandLine -notmatch [regex]::Escape($normalizedDataDirectory) -or
    $pgProcess.CommandLine -notmatch '127\.0\.0\.1' -or
    $pgProcess.CommandLine -notmatch '-p 5433') {
    Stop-SafeStart 'The port 5433 process does not match the approved PostgreSQL data directory.'
}
$ready = & $pgIsReady -h 127.0.0.1 -p 5433 2>&1
if ($LASTEXITCODE -ne 0) {
    Stop-SafeStart 'The isolated PostgreSQL cluster is not accepting connections.'
}

$runnerPassword = [IO.File]::ReadAllText($runnerPasswordPath).Trim()
if ([string]::IsNullOrWhiteSpace($runnerPassword)) {
    Stop-SafeStart 'The isolated PostgreSQL runner credential is empty.'
}
$env:PGPASSWORD = $runnerPassword
$identitySql = @'
SELECT concat_ws('|', current_database(), current_user,
  host(inet_server_addr()), inet_server_port()::text,
  (to_regclass('public.passenger_sms_verification_challenges') IS NOT NULL)::text,
  (to_regclass('public.passenger_sms_rate_limit_buckets') IS NOT NULL)::text,
  (to_regclass('public.passenger_phone_verification_audit') IS NOT NULL)::text,
  (to_regclass('public.passenger_sessions') IS NOT NULL)::text,
  (to_regclass('public.passenger_refresh_token_history') IS NOT NULL)::text,
  (to_regclass('public.passenger_activity_events') IS NOT NULL)::text,
  (to_regclass('public.passenger_lifecycle_events') IS NOT NULL)::text,
  (SELECT count(*) = 3 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='passengers'
      AND column_name IN ('last_meaningful_activity_at','deactivation_reason','deactivated_at'))::text);
'@
try {
    $identity = & $psql -X -w -h 127.0.0.1 -p 5433 -U city6_test_runner -d city6_test -A -t -v ON_ERROR_STOP=1 -c $identitySql
    if ($LASTEXITCODE -ne 0 -or $identity.Trim() -ne 'city6_test|city6_test_runner|127.0.0.1|5433|true|true|true|true|true|true|true|true') {
        Stop-SafeStart 'Database identity or required SMS/session migration objects did not match the test-only contract.'
    }
} finally {
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    $runnerPassword = $null
}

$backendListeners = @(Get-NetTCPConnection -State Listen -LocalPort 8082 -ErrorAction SilentlyContinue)
if ($backendListeners.Count -ne 0) {
    Stop-SafeStart 'Port 8082 is already occupied; refusing to start another Backend.'
}

try {
    $protected = Import-Clixml -LiteralPath $testSecretsPath
} catch {
    Stop-SafeStart 'The protected test-only secret store could not be decrypted for this Windows user.'
}
foreach ($name in @(
    'CITY6_PHONE_RATE_LIMIT_SECRET',
    'CITY6_TEST_SMS_MOCK_SECRET',
    'CITY6_PASSENGER_REFRESH_SECRET',
    'CITY6_DRIVER_JWT_SECRET',
    'CITY6_GOOGLE_MAPS_API_KEY'
)) {
    if (-not $protected.ContainsKey($name) -or
        $protected[$name] -isnot [System.Security.SecureString]) {
        Stop-SafeStart 'The test-only secret store is missing a required protected value.'
    }
    $value = [Net.NetworkCredential]::new('', $protected[$name]).Password
    if ($name -eq 'CITY6_GOOGLE_MAPS_API_KEY') {
        if ($value.Length -lt 20 -or
            $value.Length -gt 512 -or
            $value -eq 'TEST_ONLY_DISABLED_NO_GOOGLE_REQUESTS' -or
            $value -notmatch '^[!-~]+$') {
            Stop-SafeStart 'The protected test-only Google Maps API key is invalid.'
        }
        Set-Item -Path 'Env:GOOGLE_MAPS_API_KEY' -Value $value | Out-Null
        $value = $null
        continue
    }
    if ($value.Length -lt 32) {
        Stop-SafeStart 'A test-only secret does not meet the Backend minimum length.'
    }
    Set-Item -Path "Env:$name" -Value $value | Out-Null
    $value = $null
}

# Pin every storage/provider setting to the isolated test environment.
$env:CITY6_RIDE_STORAGE = 'postgres'
$env:CITY6_DB_NAME = 'city6_test'
$env:CITY6_DB_PORT = '5433'
$env:CITY6_DB_USER = 'city6_test_runner'
$env:CITY6_TEST_DB_PORT = '5433'
$env:CITY6_DB_PASSWORD = [IO.File]::ReadAllText($runnerPasswordPath).Trim()
$env:CITY6_SMS_PROVIDER = 'mock'
$env:PORT = '8082'
$env:CITY6_BIND_ADDRESS = '127.0.0.1'
foreach ($name in @('TWILIO_API_KEY_SID','TWILIO_API_KEY_SECRET','TWILIO_VERIFY_SERVICE_SID')) {
    Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue
}

Set-Location -LiteralPath $repoRoot
Write-Host 'Verified isolated city6_test:5433, migrations 027/028, Mock-only SMS, and loopback port 8082.'
Write-Host 'Starting test Backend. Keep this PowerShell window open; press Ctrl+C here to stop it normally.'
& $dartExecutable run bin/server.dart
if ($LASTEXITCODE -ne 0) {
    throw 'The isolated test Backend exited with an error.'
}
