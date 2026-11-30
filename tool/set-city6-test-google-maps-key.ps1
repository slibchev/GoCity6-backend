$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT') {
    throw 'This protected credential helper is Windows-only.'
}
if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
    throw 'The current Windows user profile could not be resolved.'
}

$secretDirectory = Join-Path $env:LOCALAPPDATA 'City6\secrets\city6_test_backend'
$secretPath = Join-Path $secretDirectory 'passenger_sms_e2e.xml'
$currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$systemSid = 'S-1-5-18'
$expectedNames = @(
    'CITY6_PHONE_RATE_LIMIT_SECRET',
    'CITY6_TEST_SMS_MOCK_SECRET',
    'CITY6_PASSENGER_REFRESH_SECRET',
    'CITY6_DRIVER_JWT_SECRET'
)
$googleName = 'CITY6_GOOGLE_MAPS_API_KEY'
$temporaryPath = $null
$backupPath = $null
$failedStorePath = $null
$store = $null
$verifiedStore = $null
$backupStore = $null
$googleKey = $null
$replaced = $false
$script:safeFailureMessage = $null

function Stop-SafeKeySetup([string]$Message) {
    $script:safeFailureMessage = $Message
    throw [System.InvalidOperationException]::new('SAFE_KEY_SETUP_FAILURE')
}

function Assert-RestrictedAcl([string]$Path, [bool]$IsDirectory) {
    $item = Get-Item -LiteralPath $Path -Force
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        Stop-SafeKeySetup 'The protected test secret path cannot be a reparse point.'
    }

    $acl = Get-Acl -LiteralPath $Path
    if ($IsDirectory -and -not $acl.AreAccessRulesProtected) {
        Stop-SafeKeySetup 'The protected test secret directory has unexpected inherited permissions.'
    }

    $rules = $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])
    $seen = @{}
    foreach ($rule in $rules) {
        $sid = $rule.IdentityReference.Value
        if (($sid -ne $currentSid -and $sid -ne $systemSid) -or
            $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
            ([int]$rule.FileSystemRights -band [int][System.Security.AccessControl.FileSystemRights]::FullControl) -ne
                [int][System.Security.AccessControl.FileSystemRights]::FullControl) {
            Stop-SafeKeySetup 'The protected test secret path ACL is broader than the approved user and SYSTEM.'
        }
        $seen[$sid] = $true
    }

    if (-not $seen.ContainsKey($currentSid) -or -not $seen.ContainsKey($systemSid)) {
        Stop-SafeKeySetup 'The protected test secret path ACL is missing an approved identity.'
    }
}

function Assert-StoreShape($Candidate, [bool]$RequireGoogleKey) {
    if ($Candidate -isnot [System.Collections.IDictionary]) {
        Stop-SafeKeySetup 'The protected test secret store has an unsupported format.'
    }

    $expected = @($expectedNames)
    if ($RequireGoogleKey -or $Candidate.Contains($googleName)) {
        $expected += $googleName
    }
    if ($Candidate.Count -ne $expected.Count) {
        Stop-SafeKeySetup 'The protected test secret store has an unexpected set of fields.'
    }
    foreach ($name in $expected) {
        if (-not $Candidate.Contains($name) -or
            $Candidate[$name] -isnot [System.Security.SecureString]) {
            Stop-SafeKeySetup 'The protected test secret store is missing a valid protected field.'
        }
        if ($name -eq $googleName) {
            if ($Candidate[$name].Length -lt 20 -or $Candidate[$name].Length -gt 512) {
                Stop-SafeKeySetup 'The protected Google Maps API key has an invalid length.'
            }
        } elseif ($Candidate[$name].Length -lt 32) {
            Stop-SafeKeySetup 'A required test-only secret does not meet the Backend minimum length.'
        }
    }
}

function Test-PrintableApiKey([System.Security.SecureString]$Value) {
    if ($Value.Length -lt 20 -or $Value.Length -gt 512) {
        return $false
    }

    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
        $placeholder = 'TEST_ONLY_DISABLED_NO_GOOGLE_REQUESTS'
        $isPlaceholder = $Value.Length -eq $placeholder.Length
        for ($index = 0; $index -lt $Value.Length; $index++) {
            $character = [Runtime.InteropServices.Marshal]::ReadInt16($pointer, $index * 2)
            if ($character -lt 33 -or $character -gt 126) {
                return $false
            }
            if ($isPlaceholder) {
                $expectedCode = [int][char]($placeholder[$index])
                if ($character -ne $expectedCode) {
                    $isPlaceholder = $false
                }
            }
        }
        return -not $isPlaceholder
    } finally {
        if ($pointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
        }
    }
}

try {
    if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA) -or
        -not (Test-Path -LiteralPath $secretDirectory -PathType Container) -or
        -not (Test-Path -LiteralPath $secretPath -PathType Leaf)) {
        Stop-SafeKeySetup 'The existing protected E2E secret store was not found; initialize it first.'
    }

    Assert-RestrictedAcl -Path $secretDirectory -IsDirectory $true
    Assert-RestrictedAcl -Path $secretPath -IsDirectory $false
    $existingFile = Get-Item -LiteralPath $secretPath -Force
    if ($existingFile.Length -le 0 -or $existingFile.Length -gt 65536) {
        Stop-SafeKeySetup 'The protected test secret store has an invalid file size.'
    }

    try {
        $store = Import-Clixml -LiteralPath $secretPath
    } catch {
        Stop-SafeKeySetup 'The protected test secret store could not be opened for this Windows user.'
    }
    Assert-StoreShape -Candidate $store -RequireGoogleKey $false

    $googleKey = Read-Host 'Enter the Google Maps server API key (input is hidden)' -AsSecureString
    if ($googleKey -isnot [System.Security.SecureString] -or -not (Test-PrintableApiKey -Value $googleKey)) {
        Stop-SafeKeySetup 'The entered Google Maps API key did not meet the local validation rules.'
    }
    if ($store.Contains($googleName)) {
        $store[$googleName].Dispose()
    }
    $store[$googleName] = $googleKey
    $googleKey = $null

    $temporaryPath = Join-Path $secretDirectory ('.passenger_sms_e2e_' + [guid]::NewGuid().ToString('N') + '.tmp.xml')
    $backupPath = Join-Path $secretDirectory ('passenger_sms_e2e_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '_' + [guid]::NewGuid().ToString('N') + '.backup.xml')
    if ((Test-Path -LiteralPath $temporaryPath) -or (Test-Path -LiteralPath $backupPath)) {
        Stop-SafeKeySetup 'A protected temporary or backup path already exists.'
    }

    $store | Export-Clixml -LiteralPath $temporaryPath
    Assert-RestrictedAcl -Path $temporaryPath -IsDirectory $false
    $verifiedStore = Import-Clixml -LiteralPath $temporaryPath
    Assert-StoreShape -Candidate $verifiedStore -RequireGoogleKey $true
    foreach ($entry in $verifiedStore.Values) {
        if ($entry -is [System.Security.SecureString]) { $entry.Dispose() }
    }
    $verifiedStore.Clear()
    $verifiedStore = $null

    [IO.File]::Replace($temporaryPath, $secretPath, $backupPath, $true)
    $replaced = $true
    Assert-RestrictedAcl -Path $backupPath -IsDirectory $false
    $backupStore = Import-Clixml -LiteralPath $backupPath
    Assert-StoreShape -Candidate $backupStore -RequireGoogleKey $false
    foreach ($entry in $backupStore.Values) {
        if ($entry -is [System.Security.SecureString]) { $entry.Dispose() }
    }
    $backupStore.Clear()
    $backupStore = $null
    $verifiedStore = Import-Clixml -LiteralPath $secretPath
    Assert-StoreShape -Candidate $verifiedStore -RequireGoogleKey $true
    $replaced = $false

    Write-Host 'The Google Maps API key was saved in the existing DPAPI-protected test secret store.'
    Write-Host ('Protected pre-update backup: ' + $backupPath)
} catch {
    if ($replaced -and $backupPath -and (Test-Path -LiteralPath $backupPath) -and
        (Test-Path -LiteralPath $secretPath)) {
        try {
            $failedStorePath = Join-Path $secretDirectory ('passenger_sms_e2e_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '_' + [guid]::NewGuid().ToString('N') + '.failed.xml')
            [IO.File]::Replace($backupPath, $secretPath, $failedStorePath, $true)
            $script:safeFailureMessage = 'Verification failed after update; the previous protected store was restored.'
        } catch {
            $script:safeFailureMessage = 'Verification failed; the protected pre-update backup remains available for recovery.'
        }
    }
    if ($script:safeFailureMessage) {
        Write-Error -Message $script:safeFailureMessage -ErrorAction Continue
    } else {
        Write-Error -Message 'The protected Google Maps key update stopped safely; no secret values were displayed.' -ErrorAction Continue
    }
    exit 1
} finally {
    foreach ($candidate in @($googleKey, $store, $verifiedStore, $backupStore)) {
        if ($candidate -is [System.Collections.IDictionary]) {
            foreach ($entry in $candidate.Values) {
                if ($entry -is [System.Security.SecureString]) { $entry.Dispose() }
            }
            $candidate.Clear()
        } elseif ($candidate -is [System.Security.SecureString]) {
            $candidate.Dispose()
        }
    }
    if ($temporaryPath -and (Test-Path -LiteralPath $temporaryPath)) {
        Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
    }
}
