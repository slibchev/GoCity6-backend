param([switch]$SelfTest)

$ErrorActionPreference = 'Stop'

$expectedDrivers = @(
    @{
        Id = 'driver-e2e-001'
        Username = 'CITY6_E2E_DRIVER_1'
        CredentialName = 'driver_1_password'
    },
    @{
        Id = 'driver-city6-test-2-48966f02-c34b-4c4c-9ca3-f0411d5ea457'
        Username = 'CITY6_E2E_DRIVER_2'
        CredentialName = 'driver_2_password'
    }
)

function Assert-PrivateCredentialAcl {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][bool]$IsDirectory
    )

    $acl = Get-Acl -LiteralPath $Path
    if ($IsDirectory -and -not $acl.AreAccessRulesProtected) {
        throw 'Credential directory ACL is not protected.'
    }

    $allowedSids = @(
        [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value,
        'S-1-5-18'
    )
    $allowRules = @($acl.Access | Where-Object {
        $_.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow
    })
    foreach ($rule in $allowRules) {
        $sid = $rule.IdentityReference.Translate(
            [System.Security.Principal.SecurityIdentifier]
        ).Value
        if ($sid -notin $allowedSids) {
            throw 'Credential ACL grants access to an unexpected identity.'
        }
    }
    foreach ($sid in $allowedSids) {
        if (-not ($allowRules | Where-Object {
            $_.IdentityReference.Translate(
                [System.Security.Principal.SecurityIdentifier]
            ).Value -eq $sid
        })) {
            throw 'Credential ACL is missing a required identity.'
        }
    }
}

function Get-CredentialValue {
    param(
        [Parameter(Mandatory = $true)][object]$Bundle,
        [Parameter(Mandatory = $true)][string]$Name
    )

    if ($Bundle -is [System.Collections.IDictionary]) {
        if (-not $Bundle.Contains($Name)) {
            throw 'Credential file has an invalid format.'
        }
        return $Bundle[$Name]
    }

    $property = $Bundle.PSObject.Properties[$Name]
    if ($null -eq $property) {
        throw 'Credential file has an invalid format.'
    }
    return $property.Value
}

function Dispose-ImportedCredentialSecrets {
    param([Parameter(Mandatory = $true)][object]$Bundle)

    foreach ($driver in $expectedDrivers) {
        try {
            $candidate = Get-CredentialValue -Bundle $Bundle -Name $driver.CredentialName
            if ($candidate -is [System.Security.SecureString]) { $candidate.Dispose() }
        } catch {
            # Never expose malformed credential data through diagnostics.
        }
    }
}

function Get-City6CredentialBundle {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return $null
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'Credential path is not a regular file.'
    }

    $file = Get-Item -LiteralPath $Path -Force
    if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or
        $file.Length -le 0 -or $file.Length -gt 16384) {
        throw 'Credential file is not an accepted protected file.'
    }

    $directoryPath = Split-Path -Parent $Path
    $directory = Get-Item -LiteralPath $directoryPath -Force
    if (($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'Credential directory is not an accepted local directory.'
    }
    Assert-PrivateCredentialAcl -Path $directoryPath -IsDirectory $true
    Assert-PrivateCredentialAcl -Path $Path -IsDirectory $false

    try {
        $imported = Import-Clixml -LiteralPath $Path
    } catch {
        throw 'Credential file could not be decrypted for this Windows user.'
    }

    $expectedNames = @(
        'version',
        'driver_1_id',
        'driver_1_username',
        'driver_1_password',
        'driver_2_id',
        'driver_2_username',
        'driver_2_password'
    )
    if ($imported -is [System.Collections.IDictionary]) {
        $actualNames = @($imported.Keys | ForEach-Object { [string]$_ })
    } else {
        $actualNames = @($imported.PSObject.Properties.Name)
    }
    if ($actualNames.Count -ne $expectedNames.Count -or
        (Compare-Object ($actualNames | Sort-Object) ($expectedNames | Sort-Object))) {
        Dispose-ImportedCredentialSecrets -Bundle $imported
        throw 'Credential file has an invalid format.'
    }

    $passwords = @()
    try {
        for ($index = 0; $index -lt $expectedDrivers.Count; $index++) {
            $driver = $expectedDrivers[$index]
            $idName = "driver_$($index + 1)_id"
            $usernameName = "driver_$($index + 1)_username"
            $password = Get-CredentialValue -Bundle $imported -Name $driver.CredentialName
            if ((Get-CredentialValue -Bundle $imported -Name 'version') -ne 1 -or
                (Get-CredentialValue -Bundle $imported -Name $idName) -cne $driver.Id -or
                (Get-CredentialValue -Bundle $imported -Name $usernameName) -cne $driver.Username -or
                $password -isnot [System.Security.SecureString] -or
                $password.Length -lt 32) {
                throw 'Credential file has an invalid format.'
            }
            $passwords += $password
        }
    } catch {
        Dispose-ImportedCredentialSecrets -Bundle $imported
        throw 'Credential file is invalid or unavailable to this Windows user.'
    }

    return [pscustomobject]@{
        Driver1Password = $passwords[0]
        Driver2Password = $passwords[1]
    }
}

function Convert-SecureStringForLocalDisplay {
    param([Parameter(Mandatory = $true)][Security.SecureString]$Value)

    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Initialize-SelfTestDirectory {
    param([Parameter(Mandatory = $true)][string]$Path)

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

function Invoke-CredentialHelperSelfTest {
    if (-not $env:TEMP) { throw 'Temporary test directory is unavailable.' }
    $tempBase = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') + '\'
    $tempRoot = Join-Path $env:TEMP (
        'city6_driver_credentials_selftest_' + [guid]::NewGuid().ToString('N')
    )
    $path = Join-Path $tempRoot 'driver_credentials.xml'
    $canary = 'LOCAL-SELFTEST-' + [guid]::NewGuid().ToString('N')
    $secure1 = ConvertTo-SecureString -String $canary -AsPlainText -Force
    $secure2 = ConvertTo-SecureString -String ($canary + '-SECOND') -AsPlainText -Force
    $bundle = $null
    New-Item -ItemType Directory -Path $tempRoot | Out-Null
    try {
        Initialize-SelfTestDirectory -Path $tempRoot

        if ($null -ne (Get-City6CredentialBundle -Path $path)) {
            throw 'Missing-file check failed.'
        }

        [IO.File]::WriteAllText($path, 'not a credential file')
        $wrongFileHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $wrongFileRefused = $false
        try { $null = Get-City6CredentialBundle -Path $path } catch { $wrongFileRefused = $true }
        if (-not $wrongFileRefused -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $wrongFileHash) {
            throw 'Wrong-file check failed.'
        }

        $invalid = [ordered]@{
            version = 99
            driver_1_id = $expectedDrivers[0].Id
            driver_1_username = $expectedDrivers[0].Username
            driver_1_password = $secure1
            driver_2_id = $expectedDrivers[1].Id
            driver_2_username = $expectedDrivers[1].Username
            driver_2_password = $secure2
        }
        $invalid | Export-Clixml -LiteralPath $path -Force
        $invalidHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $invalidRefused = $false
        try {
            $null = Get-City6CredentialBundle -Path $path
        } catch {
            $invalidRefused = $_.Exception.Message -eq 'Credential file is invalid or unavailable to this Windows user.'
        }
        if (-not $invalidRefused -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $invalidHash) {
            throw 'Invalid-format check failed.'
        }

        $wrongIdentity = [ordered]@{
            version = 1
            driver_1_id = 'unexpected-driver-id'
            driver_1_username = $expectedDrivers[0].Username
            driver_1_password = $secure1
            driver_2_id = $expectedDrivers[1].Id
            driver_2_username = $expectedDrivers[1].Username
            driver_2_password = $secure2
        }
        $wrongIdentity | Export-Clixml -LiteralPath $path -Force
        $wrongIdentityRefused = $false
        try {
            $null = Get-City6CredentialBundle -Path $path
        } catch {
            $wrongIdentityRefused = $_.Exception.Message -eq 'Credential file is invalid or unavailable to this Windows user.'
        }
        if (-not $wrongIdentityRefused) { throw 'Driver identity validation check failed.' }

        $valid = [ordered]@{
            version = 1
            driver_1_id = $expectedDrivers[0].Id
            driver_1_username = $expectedDrivers[0].Username
            driver_1_password = $secure1
            driver_2_id = $expectedDrivers[1].Id
            driver_2_username = $expectedDrivers[1].Username
            driver_2_password = $secure2
        }
        $valid | Export-Clixml -LiteralPath $path -Force
        $validHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $validOutput = @(& {
            $loaded = Get-City6CredentialBundle -Path $path
            if ($loaded.Driver1Password -isnot [System.Security.SecureString] -or
                $loaded.Driver2Password -isnot [System.Security.SecureString]) {
                throw 'Valid DPAPI credential check failed.'
            }
            $loaded.Driver1Password.Dispose()
            $loaded.Driver2Password.Dispose()
        } 2>&1)
        if (($validOutput -join "`n").Contains($canary) -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $validHash) {
            throw 'Valid-file read or no-secret-output check failed.'
        }

        [xml]$xml = [IO.File]::ReadAllText($path)
        $secureNodes = $xml.SelectNodes("//*[local-name()='SS']")
        if ($secureNodes.Count -ne 2) { throw 'DPAPI fixture format check failed.' }
        $secureNodes[0].InnerText = 'not-a-dpapi-value'
        $xml.Save($path)
        $failedDecryptHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $failedDecryptRefused = $false
        try {
            $null = Get-City6CredentialBundle -Path $path
        } catch {
            $failedDecryptRefused = $_.Exception.Message -eq 'Credential file could not be decrypted for this Windows user.'
        }
        if (-not $failedDecryptRefused -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $failedDecryptHash) {
            throw 'DPAPI-decryption-failure check failed.'
        }

        Write-Output 'Credential helper self-test PASS: missing, wrong file, invalid format, identity mismatch, DPAPI failure, and no file changes.'
    } finally {
        if ($bundle) {
            if ($bundle.Driver1Password -is [System.Security.SecureString]) { $bundle.Driver1Password.Dispose() }
            if ($bundle.Driver2Password -is [System.Security.SecureString]) { $bundle.Driver2Password.Dispose() }
        }
        $secure1.Dispose()
        $secure2.Dispose()
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        $resolvedTempRoot = [IO.Path]::GetFullPath((Resolve-Path -LiteralPath $tempRoot).Path)
        if (-not $resolvedTempRoot.StartsWith($tempBase, [StringComparison]::OrdinalIgnoreCase) -or
            (Split-Path -Leaf $resolvedTempRoot) -notmatch '^city6_driver_credentials_selftest_[0-9a-f]{32}$') {
            throw 'Refusing to clean a path outside the isolated self-test directory.'
        }
        Remove-Item -LiteralPath $resolvedTempRoot -Recurse -Force
    }
}

if ($SelfTest) {
    Invoke-CredentialHelperSelfTest
    exit 0
}

if (-not [Environment]::UserInteractive -or
    [Threading.Thread]::CurrentThread.GetApartmentState() -ne [Threading.ApartmentState]::STA) {
    exit 1
}
if (-not $env:LOCALAPPDATA) {
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show(
        'Credentials could not be opened in this Windows user context.',
        'City6 E2E Driver credentials',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    )
    exit 1
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$credentials = $null
$boxes = @()
try {
    $windowsLocalAppData = [IO.Path]::GetFullPath(
        [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    ).TrimEnd('\')
    $configuredLocalAppData = [IO.Path]::GetFullPath($env:LOCALAPPDATA).TrimEnd('\')
    if (-not [string]::Equals(
        $windowsLocalAppData,
        $configuredLocalAppData,
        [StringComparison]::OrdinalIgnoreCase
    )) {
        throw 'Credential location does not match the current Windows profile.'
    }

    $credentialDirectory = Join-Path $windowsLocalAppData 'City6\secrets\city6_test_driver_profiles'
    $credentialPath = Join-Path $credentialDirectory 'driver_credentials.xml'
    if (-not (Test-Path -LiteralPath $credentialPath)) {
        [void][System.Windows.Forms.MessageBox]::Show(
            'E2E Driver credentials have not been created yet.',
            'City6 E2E Driver credentials',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        )
        exit 0
    }

    $resolvedCredentialPath = [IO.Path]::GetFullPath($credentialPath)
    $expectedCredentialPath = [IO.Path]::GetFullPath((Join-Path $windowsLocalAppData 'City6\secrets\city6_test_driver_profiles\driver_credentials.xml'))
    if (-not [string]::Equals(
        $resolvedCredentialPath,
        $expectedCredentialPath,
        [StringComparison]::OrdinalIgnoreCase
    )) {
        throw 'Credential path is not approved.'
    }
    $credentials = Get-City6CredentialBundle -Path $expectedCredentialPath
    if ($null -eq $credentials) { throw 'Credential file disappeared.' }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'City6 E2E Driver credentials'
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.MinimizeBox = $true
    $form.ClientSize = [System.Drawing.Size]::new(620, 225)

    $header = New-Object System.Windows.Forms.Label
    $header.Text = 'Select Reveal only when you are ready to read the password.'
    $header.Location = [System.Drawing.Point]::new(18, 16)
    $header.Size = [System.Drawing.Size]::new(580, 24)
    $form.Controls.Add($header)

    for ($index = 0; $index -lt $expectedDrivers.Count; $index++) {
        $driver = $expectedDrivers[$index]
        $password = if ($index -eq 0) { $credentials.Driver1Password } else { $credentials.Driver2Password }
        $top = 64 + ($index * 62)

        $usernameLabel = New-Object System.Windows.Forms.Label
        $usernameLabel.Text = $driver.Username
        $usernameLabel.Location = [System.Drawing.Point]::new(18, $top + 4)
        $usernameLabel.Size = [System.Drawing.Size]::new(205, 24)
        $form.Controls.Add($usernameLabel)

        $passwordBox = New-Object System.Windows.Forms.TextBox
        $passwordBox.Location = [System.Drawing.Point]::new(230, $top)
        $passwordBox.Size = [System.Drawing.Size]::new(285, 28)
        $passwordBox.ReadOnly = $true
        $passwordBox.UseSystemPasswordChar = $true
        $passwordBox.ShortcutsEnabled = $false
        $passwordBox.ContextMenuStrip = New-Object System.Windows.Forms.ContextMenuStrip
        $form.Controls.Add($passwordBox)
        $boxes += $passwordBox

        $revealButton = New-Object System.Windows.Forms.Button
        $revealButton.Text = 'Reveal'
        $revealButton.Location = [System.Drawing.Point]::new(525, $top - 1)
        $revealButton.Size = [System.Drawing.Size]::new(78, 30)
        $form.Controls.Add($revealButton)

        $boxForClick = $passwordBox
        $buttonForClick = $revealButton
        $secureForClick = $password
        $buttonForClick.Add_Click({
            if ($buttonForClick.Text -eq 'Reveal') {
                $plain = $null
                try {
                    $plain = Convert-SecureStringForLocalDisplay -Value $secureForClick
                    $boxForClick.UseSystemPasswordChar = $false
                    $boxForClick.Text = $plain
                    $buttonForClick.Text = 'Hide'
                } catch {
                    $boxForClick.Clear()
                    $boxForClick.UseSystemPasswordChar = $true
                    $buttonForClick.Text = 'Reveal'
                    [void][System.Windows.Forms.MessageBox]::Show(
                        'The password could not be revealed for this Windows user.',
                        'City6 E2E Driver credentials',
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error
                    )
                } finally {
                    $plain = $null
                }
            } else {
                $boxForClick.Clear()
                $boxForClick.UseSystemPasswordChar = $true
                $buttonForClick.Text = 'Reveal'
            }
        }.GetNewClosure())
    }

    [void]$form.ShowDialog()
} catch {
    [void][System.Windows.Forms.MessageBox]::Show(
        'Credentials are invalid or unavailable to this Windows user. The file was not changed.',
        'City6 E2E Driver credentials',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    )
    exit 1
} finally {
    foreach ($box in $boxes) { $box.Clear() }
    if ($form) { $form.Dispose() }
    if ($credentials) {
        if ($credentials.Driver1Password -is [System.Security.SecureString]) { $credentials.Driver1Password.Dispose() }
        if ($credentials.Driver2Password -is [System.Security.SecureString]) { $credentials.Driver2Password.Dispose() }
    }
}
