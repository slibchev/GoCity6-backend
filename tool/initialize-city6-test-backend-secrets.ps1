$ErrorActionPreference = 'Stop'

$secretDirectory = Join-Path $env:LOCALAPPDATA 'City6\secrets\city6_test_backend'
$secretPath = Join-Path $secretDirectory 'passenger_sms_e2e.xml'

if (Test-Path -LiteralPath $secretPath) {
    throw 'The protected test secret store already exists; refusing to overwrite it.'
}

if (-not (Test-Path -LiteralPath $secretDirectory)) {
    New-Item -ItemType Directory -Path $secretDirectory | Out-Null
}

# Restrict this dedicated directory to the current Windows user and SYSTEM.
$acl = Get-Acl -LiteralPath $secretDirectory
$acl.SetAccessRuleProtection($true, $false)
$userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
$userRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
    $userSid,
    'FullControl',
    'ContainerInherit,ObjectInherit',
    'None',
    'Allow'
)
$systemRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
    [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18'),
    'FullControl',
    'ContainerInherit,ObjectInherit',
    'None',
    'Allow'
)
$acl.SetAccessRule($userRule)
$acl.AddAccessRule($systemRule)
Set-Acl -LiteralPath $secretDirectory -AclObject $acl

$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$temporaryPath = Join-Path $secretDirectory ('.passenger_sms_e2e_' + [guid]::NewGuid().ToString('N') + '.xml')
$secretValues = @{}

try {
    foreach ($name in @(
        'CITY6_PHONE_RATE_LIMIT_SECRET',
        'CITY6_TEST_SMS_MOCK_SECRET',
        'CITY6_PASSENGER_REFRESH_SECRET',
        'CITY6_DRIVER_JWT_SECRET'
    )) {
        $bytes = New-Object byte[] 32
        $rng.GetBytes($bytes)
        $plain = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        [Array]::Clear($bytes, 0, $bytes.Length)
        $secretValues[$name] = ConvertTo-SecureString -String $plain -AsPlainText -Force
        $plain = $null
    }

    $secretValues | Export-Clixml -LiteralPath $temporaryPath
    Move-Item -LiteralPath $temporaryPath -Destination $secretPath
    Write-Host 'Created the DPAPI-protected Passenger SMS E2E test secret store.'
} finally {
    $rng.Dispose()
    if (Test-Path -LiteralPath $temporaryPath) {
        Remove-Item -LiteralPath $temporaryPath -Force
    }
    $secretValues.Clear()
}
