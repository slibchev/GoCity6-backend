param(
    [switch]$Apply,
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$credentialDirectory = Join-Path $env:LOCALAPPDATA 'City6\secrets\city6_test_driver_profiles'
$credentialPath = Join-Path $credentialDirectory 'driver_credentials.xml'
$runnerPasswordPath = Join-Path $env:LOCALAPPDATA 'City6\secrets\city6_test_runner.secret'
$expectedDrivers = @(
    @{ Id = 'driver-e2e-001'; Username = 'CITY6_E2E_DRIVER_1'; PasswordKey = 'driver_1_password' },
    @{ Id = 'driver-city6-test-2-48966f02-c34b-4c4c-9ca3-f0411d5ea457'; Username = 'CITY6_E2E_DRIVER_2'; PasswordKey = 'driver_2_password' }
)

function Assert-CredentialDirectoryAcl {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path | Out-Null
        $acl = Get-Acl -LiteralPath $Path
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
        Set-Acl -LiteralPath $Path -AclObject $acl
    }

    $acl = Get-Acl -LiteralPath $Path
    if (-not $acl.AreAccessRulesProtected) {
        throw 'The local credential directory ACL is not protected.'
    }
    $allowedSids = @(
        [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value,
        'S-1-5-18'
    )
    $allowRules = @($acl.Access | Where-Object { $_.AccessControlType -eq 'Allow' })
    foreach ($rule in $allowRules) {
        $sid = $rule.IdentityReference.Translate(
            [System.Security.Principal.SecurityIdentifier]
        ).Value
        if ($sid -notin $allowedSids) {
            throw 'The local credential directory ACL grants access to an unexpected identity.'
        }
    }
    foreach ($sid in $allowedSids) {
        if (-not ($allowRules | Where-Object {
            $_.IdentityReference.Translate(
                [System.Security.Principal.SecurityIdentifier]
            ).Value -eq $sid
        })) {
            throw 'The local credential directory ACL is missing a required identity.'
        }
    }
}

function Read-ProtectedCredentialBundle {
    if (-not (Test-Path -LiteralPath $credentialPath)) {
        return $null
    }

    Assert-CredentialDirectoryAcl -Path $credentialDirectory
    try {
        $bundle = Import-Clixml -LiteralPath $credentialPath
    } catch {
        throw 'The DPAPI Driver credential file is unreadable; refusing to replace it.'
    }
    if ($bundle.version -ne 1 -or
        $bundle.driver_1_id -ne $expectedDrivers[0].Id -or
        $bundle.driver_1_username -ne $expectedDrivers[0].Username -or
        $bundle.driver_2_id -ne $expectedDrivers[1].Id -or
        $bundle.driver_2_username -ne $expectedDrivers[1].Username -or
        $bundle.driver_1_password -isnot [System.Security.SecureString] -or
        $bundle.driver_2_password -isnot [System.Security.SecureString]) {
        throw 'The DPAPI Driver credential file has an incompatible format; refusing to replace it.'
    }

    return $bundle
}

function New-ProtectedCredentialBundle {
    if (Test-Path -LiteralPath $credentialPath) {
        throw 'The DPAPI Driver credential file appeared during initialization; refusing to overwrite it.'
    }
    Assert-CredentialDirectoryAcl -Path $credentialDirectory

    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $tempPath = Join-Path $credentialDirectory (
        '.driver_credentials_' + [guid]::NewGuid().ToString('N') + '.xml'
    )
    $bundle = $null
    $password1 = $null
    $password2 = $null
    $created = $false
    try {
        $bytes1 = New-Object byte[] 32
        $bytes2 = New-Object byte[] 32
        $rng.GetBytes($bytes1)
        $rng.GetBytes($bytes2)
        $password1 = [Convert]::ToBase64String($bytes1).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        $password2 = [Convert]::ToBase64String($bytes2).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        [Array]::Clear($bytes1, 0, $bytes1.Length)
        [Array]::Clear($bytes2, 0, $bytes2.Length)

        $bundle = [ordered]@{
            version = 1
            driver_1_id = $expectedDrivers[0].Id
            driver_1_username = $expectedDrivers[0].Username
            driver_1_password = ConvertTo-SecureString -String $password1 -AsPlainText -Force
            driver_2_id = $expectedDrivers[1].Id
            driver_2_username = $expectedDrivers[1].Username
            driver_2_password = ConvertTo-SecureString -String $password2 -AsPlainText -Force
        }
        $bundle | Export-Clixml -LiteralPath $tempPath
        [System.IO.File]::Move($tempPath, $credentialPath)
        $created = $true
    } finally {
        $rng.Dispose()
        if ($password1) { $password1 = $null }
        if ($password2) { $password2 = $null }
        if ($bundle) {
            if ($bundle.driver_1_password -is [System.Security.SecureString]) { $bundle.driver_1_password.Dispose() }
            if ($bundle.driver_2_password -is [System.Security.SecureString]) { $bundle.driver_2_password.Dispose() }
            $bundle.Clear()
        }
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force
        }
    }
    if (-not $created) {
        throw 'The DPAPI Driver credential file could not be created.'
    }
    return (Import-Clixml -LiteralPath $credentialPath)
}

function Invoke-DartSeeder {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$DatabasePassword,
        [AllowNull()][object]$Credentials
    )

    $dart = Get-Command dart -ErrorAction SilentlyContinue
    if (-not $dart) {
        throw 'The Dart SDK command is unavailable.'
    }
    $dartExecutable = $dart.Source
    if ($dartExecutable -match '(?i)\\dart\.bat$') {
        $dartExecutable = Join-Path (Split-Path -Parent $dartExecutable) `
            'cache\dart-sdk\bin\dart.exe'
    }
    if (-not (Test-Path -LiteralPath $dartExecutable)) {
        throw 'The Dart SDK executable could not be resolved.'
    }
    if (-not (Test-Path -LiteralPath $runnerPasswordPath)) {
        throw 'The protected city6_test_runner credential is missing.'
    }

    $env:CITY6_E2E_SEED_TEST_DB_PASSWORD = $DatabasePassword
    if ($Credentials) {
        $plain1 = [Net.NetworkCredential]::new('', $Credentials.driver_1_password).Password
        $plain2 = [Net.NetworkCredential]::new('', $Credentials.driver_2_password).Password
        if ($plain1.Length -lt 32 -or $plain2.Length -lt 32) {
            $plain1 = $null
            $plain2 = $null
            throw 'The protected Driver credential file contains a weak credential.'
        }
        $env:CITY6_E2E_DRIVER_1_PASSWORD = $plain1
        $env:CITY6_E2E_DRIVER_2_PASSWORD = $plain2
        $env:CITY6_E2E_SEED_CREDENTIAL_STORE_STATE = 'valid'
        $plain1 = $null
        $plain2 = $null
    } else {
        $env:CITY6_E2E_SEED_CREDENTIAL_STORE_STATE = 'missing'
        Remove-Item Env:CITY6_E2E_DRIVER_1_PASSWORD -ErrorAction SilentlyContinue
        Remove-Item Env:CITY6_E2E_DRIVER_2_PASSWORD -ErrorAction SilentlyContinue
    }

    Push-Location -LiteralPath $repoRoot
    try {
        & $dartExecutable run tool/seed_city6_e2e_drivers.dart @Arguments
        if ($LASTEXITCODE -ne 0) {
            throw 'The E2E Driver seeder refused the request or rolled back.'
        }
    } finally {
        Pop-Location
        foreach ($name in @(
            'CITY6_E2E_SEED_TEST_DB_PASSWORD',
            'CITY6_E2E_DRIVER_1_PASSWORD',
            'CITY6_E2E_DRIVER_2_PASSWORD',
            'CITY6_E2E_SEED_CREDENTIAL_STORE_STATE'
        )) {
            Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue
        }
    }
}

if ($SelfTest) {
    $tempBase = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') + '\'
    $tempRoot = Join-Path $env:TEMP (
        'city6_e2e_driver_seeder_selftest_' + [guid]::NewGuid().ToString('N')
    )
    $credentialDirectory = $tempRoot
    $credentialPath = Join-Path $credentialDirectory 'driver_credentials.xml'
    $probe1 = ConvertTo-SecureString -String ([guid]::NewGuid().ToString('N')) -AsPlainText -Force
    $probe2 = ConvertTo-SecureString -String ([guid]::NewGuid().ToString('N')) -AsPlainText -Force
    try {
        if ($null -ne (Read-ProtectedCredentialBundle)) {
            throw 'Missing credential store self-test failed.'
        }
        Assert-CredentialDirectoryAcl -Path $credentialDirectory

        [IO.File]::WriteAllText($credentialPath, 'invalid test fixture')
        $invalidFileHash = (Get-FileHash -LiteralPath $credentialPath -Algorithm SHA256).Hash
        $invalidRefused = $false
        try { $null = Read-ProtectedCredentialBundle } catch { $invalidRefused = $true }
        if (-not $invalidRefused -or
            -not (Test-Path -LiteralPath $credentialPath) -or
            (Get-FileHash -LiteralPath $credentialPath -Algorithm SHA256).Hash -ne $invalidFileHash) {
            throw 'Unreadable credential store self-test failed.'
        }

        $incompatible = [ordered]@{
            version = 99
            driver_1_id = $expectedDrivers[0].Id
            driver_1_username = $expectedDrivers[0].Username
            driver_1_password = $probe1
            driver_2_id = $expectedDrivers[1].Id
            driver_2_username = $expectedDrivers[1].Username
            driver_2_password = $probe2
        }
        $incompatible | Export-Clixml -LiteralPath $credentialPath -Force
        $incompatibleFileHash = (Get-FileHash -LiteralPath $credentialPath -Algorithm SHA256).Hash
        $incompatibleRefused = $false
        try { $null = Read-ProtectedCredentialBundle } catch { $incompatibleRefused = $true }
        if (-not $incompatibleRefused -or
            (Get-FileHash -LiteralPath $credentialPath -Algorithm SHA256).Hash -ne $incompatibleFileHash) {
            throw 'Incompatible credential store self-test failed.'
        }

        $valid = [ordered]@{
            version = 1
            driver_1_id = $expectedDrivers[0].Id
            driver_1_username = $expectedDrivers[0].Username
            driver_1_password = $probe1
            driver_2_id = $expectedDrivers[1].Id
            driver_2_username = $expectedDrivers[1].Username
            driver_2_password = $probe2
        }
        $valid | Export-Clixml -LiteralPath $credentialPath -Force
        $loaded = Read-ProtectedCredentialBundle
        if ($loaded.version -ne 1 -or
            $loaded.driver_1_id -ne $expectedDrivers[0].Id -or
            $loaded.driver_2_id -ne $expectedDrivers[1].Id -or
            $loaded.driver_1_password -isnot [System.Security.SecureString] -or
            $loaded.driver_2_password -isnot [System.Security.SecureString]) {
            throw 'Valid DPAPI credential store self-test failed.'
        }
        $loaded.driver_1_password.Dispose()
        $loaded.driver_2_password.Dispose()
        Write-Host 'Credential-store self-test PASS: missing, unreadable, incompatible, and valid DPAPI states.'
    } finally {
        $probe1.Dispose()
        $probe2.Dispose()
        if (Test-Path -LiteralPath $credentialPath) {
            Remove-Item -LiteralPath $credentialPath -Force
        }
        $resolvedTempRoot = [IO.Path]::GetFullPath((Resolve-Path -LiteralPath $tempRoot).Path)
        if (-not $resolvedTempRoot.StartsWith($tempBase, [StringComparison]::OrdinalIgnoreCase) -or
            (Split-Path -Leaf $resolvedTempRoot) -notmatch '^city6_e2e_driver_seeder_selftest_[0-9a-f]{32}$') {
            throw 'Refusing to remove a path outside the dedicated self-test temp directory.'
        }
        Remove-Item -LiteralPath $resolvedTempRoot -Recurse -Force
    }
    return
}

if (-not $env:LOCALAPPDATA) {
    throw 'LOCALAPPDATA is unavailable.'
}

$runnerPassword = $null
$credentialBundle = $null
try {
    $runnerPassword = [IO.File]::ReadAllText($runnerPasswordPath).Trim()
    if ([string]::IsNullOrWhiteSpace($runnerPassword)) {
        throw 'The protected test DB credential is empty.'
    }
    $credentialBundle = Read-ProtectedCredentialBundle

    # Always perform a physical-cluster and database dry-run before any apply.
    Invoke-DartSeeder -Arguments @('--dry-run') `
        -DatabasePassword $runnerPassword -Credentials $credentialBundle

    if ($Apply) {
        if (-not $credentialBundle) {
            # The dry-run has confirmed that no target DB records exist. If a
            # concurrent change races the later apply, the transaction rejects
            # the credential mismatch and rolls back; this file is retained so
            # nothing is silently regenerated on retry.
            $credentialBundle = New-ProtectedCredentialBundle
        }
        Invoke-DartSeeder -Arguments @('--apply') `
            -DatabasePassword $runnerPassword -Credentials $credentialBundle
    }
} finally {
    $runnerPassword = $null
    if ($credentialBundle) {
        if ($credentialBundle.driver_1_password -is [System.Security.SecureString]) { $credentialBundle.driver_1_password.Dispose() }
        if ($credentialBundle.driver_2_password -is [System.Security.SecureString]) { $credentialBundle.driver_2_password.Dispose() }
        $credentialBundle.Clear()
    }
}
