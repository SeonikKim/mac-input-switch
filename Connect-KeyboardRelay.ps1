[CmdletBinding(DefaultParameterSetName = 'Relay')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Relay')]
    [ValidatePattern('^[A-Za-z0-9_][A-Za-z0-9_.-]*@[A-Za-z0-9][A-Za-z0-9.-]*$')]
    [string] $Mac,

    [Parameter(Mandatory = $true, ParameterSetName = 'Relay')]
    [string] $IdentityFile,

    [ValidateSet('first', 'second')]
    [string] $Slot = 'first',

    [ValidateNotNullOrEmpty()]
    [string] $MouseName = 'MX Master 4',

    [string] $LocalMouseName,

    [Parameter(ParameterSetName = 'Relay')]
    [Parameter(Mandatory = $true, ParameterSetName = 'Language')]
    [ValidateSet('en', 'ko')]
    [string] $Language,

    [Parameter(Mandatory = $true, ParameterSetName = 'Language')]
    [switch] $SetLanguage,

    [Parameter(ParameterSetName = 'Relay')]
    [switch] $InstallStartup,

    [Parameter(ParameterSetName = 'Relay')]
    [switch] $SwapLeftWinAlt,

    [Parameter(ParameterSetName = 'Relay')]
    [switch] $RunElevated
)

if ($RunElevated -and !$InstallStartup) {
    throw '-RunElevated requires -InstallStartup.'
}
if ($RunElevated) {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run the installer from an administrator Windows PowerShell.'
    }
}

$ErrorActionPreference = 'Stop'
$languagePath = Join-Path $env:LOCALAPPDATA 'MacInputSwitch/language'
$saveLanguage = [bool]$Language
if (-not $Language -and (Test-Path -LiteralPath $languagePath -PathType Leaf)) {
    $saved = ([IO.File]::ReadAllText($languagePath)).Trim()
    if ($saved -in 'en', 'ko') { $Language = $saved }
}
if (-not $Language -and -not [Console]::IsInputRedirected -and
    -not ([Environment]::GetCommandLineArgs() -match '^-(?:NonInteractive|NonI)$')) {
    try {
        $choice = Read-Host 'Choose language / 언어 선택 (1 English, 2 한국어) [1]'
        switch ($choice) {
            '' { $Language = 'en' }
            '1' { $Language = 'en' }
            '2' { $Language = 'ko' }
            default { throw 'Enter 1 or 2. / 1 또는 2를 입력하세요.' }
        }
        $saveLanguage = $true
    } catch [Management.Automation.Host.HostException] {
        # Hosts without a prompt use the locale below.
    }
}
if (-not $Language) {
    $Language = if ([Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -eq 'ko') { 'ko' } else { 'en' }
}
if ($saveLanguage) {
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $languagePath))
    [IO.File]::WriteAllText($languagePath, $Language)
}
if ($SetLanguage) {
    if ($Language -eq 'ko') { Write-Output '한국어로 저장했습니다.' } else { Write-Output 'English saved.' }
    return
}

function Remove-ProtectedRelayFiles([string] $Directory) {
    if (!$Directory) { return }
    $programFiles = [Environment]::GetFolderPath('ProgramFiles')
    if ((Split-Path -Parent $Directory) -ne $programFiles -or
        (Split-Path -Leaf $Directory) -notmatch '^MacInputSwitch-[0-9a-f]{32}$') { return }
    $item = Get-Item -LiteralPath $Directory -ErrorAction SilentlyContinue
    if (!$item -or !$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return }
    try {
        # The running relay holds this file open without delete sharing.
        [IO.File]::Delete((Join-Path $Directory 'known_hosts'))
    } catch [IO.IOException], [UnauthorizedAccessException] {
        return
    }
    foreach ($file in 'Connect-KeyboardRelay.ps1', 'AbkoKeyboard.dll', 'startup-owner') {
        Remove-Item -LiteralPath (Join-Path $Directory $file) -Force -ErrorAction SilentlyContinue
    }
    try { [IO.Directory]::Delete($Directory) } catch { Write-Warning "Could not remove the previous relay folder." }
}

function Test-StartupScriptPolicy([string] $PowerShell, [string] $ScriptPath) {
    $check = New-Object System.Diagnostics.ProcessStartInfo
    $check.FileName = $PowerShell
    $check.Arguments = '-NoLogo -NoProfile -NonInteractive -File "{0}" -?' -f $ScriptPath
    $check.UseShellExecute = $false
    $check.CreateNoWindow = $true
    $check.RedirectStandardOutput = $true
    $check.RedirectStandardError = $true
    $check.EnvironmentVariables.Remove('PSExecutionPolicyPreference')
    $child = [Diagnostics.Process]::Start($check)
    try {
        $null = $child.StandardOutput.ReadToEndAsync()
        $errors = $child.StandardError.ReadToEndAsync()
        if (!$child.WaitForExit(10000)) {
            $child.Kill()
            throw 'Timed out while checking PowerShell startup.'
        }
        if ($child.ExitCode -ne 0 -or $errors.Result) {
            throw ("Windows PowerShell could not load the relay in the sign-in task. " +
                "Check the execution policy for your account. " + $errors.Result.Trim())
        }
    } finally {
        $child.Dispose()
    }
}

function Clear-OldProtectedRelayFiles([string] $Owner, [string] $KeepDirectory) {
    try {
        $boot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
        $programFiles = [Environment]::GetFolderPath('ProgramFiles')
        foreach ($directory in (Get-ChildItem -LiteralPath $programFiles -Directory -Filter 'MacInputSwitch-*')) {
            if ($directory.FullName -eq $KeepDirectory -or $directory.CreationTime -ge $boot -or
                $directory.Name -notmatch '^MacInputSwitch-[0-9a-f]{32}$' -or
                ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
            $marker = Join-Path $directory.FullName 'startup-owner'
            if ((Test-Path -LiteralPath $marker -PathType Leaf) -and ([IO.File]::ReadAllText($marker) -eq $Owner)) {
                Remove-ProtectedRelayFiles $directory.FullName
            }
        }
    } catch { Write-Warning 'Could not check for previous protected relay folders.' }
}

function Get-ProtectedSshOptions([string] $Directory) {
    $knownHosts = Join-Path $Directory 'known_hosts'
    return ('-F none -o IdentityAgent=none -o GlobalKnownHostsFile=none ' +
        '-o "UserKnownHostsFile=\"{0}\"" ') -f $knownHosts
}

function Get-MouseModel([string] $Name) {
    $model = ($Name.Trim() -replace '^(Logitech|Logi) ', '').ToLowerInvariant()
    if ($model -eq 'mx master 4 b') { return 'mx master 4' }
    return $model
}

$model = Get-MouseModel $MouseName
if (-not $model -or [Text.Encoding]::UTF8.GetByteCount($model) -gt 240) {
    throw 'MouseName must contain a Bluetooth model name of up to 240 UTF-8 bytes.'
}
$localModel = $model
if ($LocalMouseName) { $localModel = Get-MouseModel $LocalMouseName }

$identity = (Resolve-Path -LiteralPath $IdentityFile).ProviderPath
if ($InstallStartup) {
    $identityAccount = [Security.Principal.WindowsIdentity]::GetCurrent()
    $user = $identityAccount.Name
    $startupOwner = "$($identityAccount.User.Value):${Slot}:locked-host-keys"
    $legacyName = if ($Slot -eq 'first') { 'MacInputSwitch Desktop Relay' } else { 'MacInputSwitch Second Relay' }
    $taskName = "$legacyName ($($identityAccount.User.Value))"
    $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if (!$existing) {
        $legacy = Get-ScheduledTask -TaskName $legacyName -ErrorAction SilentlyContinue
        if ($legacy) {
            $legacySid = $legacy.Principal.UserId
            if ($legacySid -notlike 'S-1-*') {
                try {
                    $legacySid = [Security.Principal.NTAccount]::new($legacySid).Translate(
                        [Security.Principal.SecurityIdentifier]
                    ).Value
                } catch { $legacySid = $null }
            }
            if ($legacySid -eq $identityAccount.User.Value) {
                $taskName = $legacyName
                $existing = $legacy
            }
        }
    }
    $relayArguments = @{
        Mac = $Mac
        IdentityFile = $identity
        Slot = $Slot
        MouseName = $MouseName
    }
    if ($LocalMouseName) { $relayArguments.LocalMouseName = $LocalMouseName }

    $scriptPath = $PSCommandPath
    $workingDirectory = $PSScriptRoot
    $level = 'Limited'
    if ($RunElevated) {
        $knownHosts = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ssh/known_hosts'
        if (!(Test-Path -LiteralPath $knownHosts -PathType Leaf)) {
            throw 'Verify the Mac SSH host key in the current account before installing startup.'
        }

        $programFiles = [Environment]::GetFolderPath('ProgramFiles')
        $directoryName = 'MacInputSwitch-' + [Guid]::NewGuid().ToString('N')
        $workingDirectory = Join-Path $programFiles $directoryName
        $security = [Security.AccessControl.DirectorySecurity]::new()
        $security.SetAccessRuleProtection($true, $false)
        foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
            $rule = [Security.AccessControl.FileSystemAccessRule]::new(
                [Security.Principal.SecurityIdentifier]::new($sid), 'FullControl',
                'ContainerInherit, ObjectInherit', 'None', 'Allow'
            )
            $security.AddAccessRule($rule)
        }
        $null = [IO.Directory]::CreateDirectory($workingDirectory, $security)
        try {
            [IO.File]::WriteAllText((Join-Path $workingDirectory 'startup-owner'), $startupOwner)
            $protectedKnownHosts = Join-Path $workingDirectory 'known_hosts'
            $sourceKeys = [IO.File]::OpenRead($knownHosts)
            try {
                $targetKeys = [IO.File]::Open($protectedKnownHosts, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
                try { $sourceKeys.CopyTo($targetKeys) } finally { $targetKeys.Dispose() }
            } finally {
                $sourceKeys.Dispose()
            }
            $probe = New-Object System.Diagnostics.ProcessStartInfo
            $probe.FileName = Join-Path ([Environment]::SystemDirectory) 'OpenSSH/ssh.exe'
            $probe.Arguments = (Get-ProtectedSshOptions $workingDirectory) +
                (('-T -i "{0}" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes ' +
                '-o ConnectTimeout=5 {1} /usr/bin/true') -f $identity, $Mac)
            $probe.UseShellExecute = $false
            $probe.CreateNoWindow = $true
            $probe.RedirectStandardError = $true
            $command = [Diagnostics.Process]::Start($probe)
            try {
                $errorText = $command.StandardError.ReadToEndAsync()
                if (!$command.WaitForExit(10000)) {
                    $command.Kill()
                    throw 'The SSH authentication check timed out.'
                }
                if ($command.ExitCode -ne 0) {
                    throw "Automatic SSH sign-in failed. $($errorText.Result.Trim())"
                }
            } finally {
                $command.Dispose()
            }
            $scriptPath = Join-Path $workingDirectory 'Connect-KeyboardRelay.ps1'
            Copy-Item -LiteralPath $PSCommandPath -Destination $scriptPath
            Add-Type -Path (Join-Path $PSScriptRoot 'AbkoKeyboard.cs') `
                -OutputAssembly (Join-Path $workingDirectory 'AbkoKeyboard.dll')
            $level = 'Highest'
        } catch {
            Remove-ProtectedRelayFiles $workingDirectory
            throw
        }
    }
    $script = "& '" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($scriptPath) + "'"
    foreach ($entry in $relayArguments.GetEnumerator()) {
        $script += " -" + $entry.Key + " '" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($entry.Value) + "'"
    }
    if ($SwapLeftWinAlt) { $script += ' -SwapLeftWinAlt' }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script))
    $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
    $arguments = "-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand $encoded"
    $action = New-ScheduledTaskAction -Execute $powershell -Argument $arguments -WorkingDirectory $workingDirectory
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel $level
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -RestartCount 10 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    try {
        Test-StartupScriptPolicy $powershell $scriptPath
        $null = Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal `
            -Settings $settings -Force
    } catch {
        if ($RunElevated) { Remove-ProtectedRelayFiles $workingDirectory }
        throw
    }
    if ($existing -and $existing.Principal.RunLevel -eq 'Highest' -and $existing.State -ne 'Running') {
        Remove-ProtectedRelayFiles $existing.Actions.WorkingDirectory
    }
    if (($RunElevated -or ($existing -and $existing.Principal.RunLevel -eq 'Highest')) -and
        (!$existing -or $existing.State -ne 'Running')) {
        Clear-OldProtectedRelayFiles $startupOwner $workingDirectory
    }
    if ($Language -eq 'ko') {
        Write-Output "$taskName 작업을 등록했습니다. 다음 Windows 로그인부터 중계를 실행합니다."
    } else {
        Write-Output "Registered the $taskName task. The relay will start at the next Windows sign-in."
    }
    return
}

$assembly = Join-Path $PSScriptRoot 'AbkoKeyboard.dll'
$protectedStartup = Test-Path -LiteralPath $assembly -PathType Leaf
if ($protectedStartup) {
    # Keep the verified keys available for all reconnects, even if the task was removed.
    $hostKeysLock = [IO.File]::OpenRead((Join-Path $PSScriptRoot 'known_hosts'))
    Add-Type -LiteralPath $assembly
} else {
    Add-Type -Path (Join-Path $PSScriptRoot 'AbkoKeyboard.cs')
}
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Devices.Bluetooth.BluetoothLEDevice, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]
$null = [Windows.Devices.Bluetooth.BluetoothDevice, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]
$null = [Windows.Devices.Enumeration.DeviceInformation, Windows.Devices.Enumeration, ContentType=WindowsRuntime]
$returnType = [Windows.Devices.Enumeration.DeviceInformationCollection, Windows.Devices.Enumeration, ContentType=WindowsRuntime]
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Count -eq 1
} | Select-Object -First 1
$asTask = $asTask.MakeGenericMethod($returnType)
$selector = [Windows.Devices.Bluetooth.BluetoothLEDevice]::GetDeviceSelectorFromConnectionStatus(
    [Windows.Devices.Bluetooth.BluetoothConnectionStatus]::Connected
)
$classicSelector = [Windows.Devices.Bluetooth.BluetoothDevice]::GetDeviceSelectorFromConnectionStatus(
    [Windows.Devices.Bluetooth.BluetoothConnectionStatus]::Connected
)

$hello = "HELLO $Slot"
if ($model -ne 'mx master 4') { $hello += ' ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($model)) }

function Get-MatchingMouseCount([string] $Filter) {
    $task = $asTask.Invoke($null, @([Windows.Devices.Enumeration.DeviceInformation]::FindAllAsync($Filter)))
    if (-not $task.Wait(850)) { throw 'Bluetooth query timed out' }
    return @($task.Result | Where-Object { (Get-MouseModel $_.Name) -eq $localModel }).Count
}

$start = New-Object System.Diagnostics.ProcessStartInfo
$start.FileName = Join-Path ([Environment]::SystemDirectory) 'OpenSSH/ssh.exe'
$sshOptions = ''
if ($protectedStartup) { $sshOptions = Get-ProtectedSshOptions $PSScriptRoot }
$start.Arguments = $sshOptions + (('-T -i "{0}" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes ' +
    '-o ConnectTimeout=3 -o ServerAliveInterval=2 -o ServerAliveCountMax=2 {1} ' +
    '/usr/bin/nc -U ~/Applications/MacInputSwitch/keyboard.sock') -f $identity, $Mac)
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardInput = $true
$start.RedirectStandardOutput = $true

while ($true) {
    $connection = [System.Diagnostics.Process]::Start($start)
    $keyboard = [AbkoKeyboard]::new([bool]$SwapLeftWinAlt)
    $reader = $keyboard.Start($connection.StandardOutput)
    try {
        $connection.StandardInput.NewLine = "`n"
        $connection.StandardInput.AutoFlush = $true
        $connection.StandardInput.WriteLine($hello)
        $previous = $null
        while (-not $connection.HasExited -and $reader.IsAlive) {
            try {
                $matches = Get-MatchingMouseCount $selector
                if ($matches -eq 0) { $matches = Get-MatchingMouseCount $classicSelector }
                $present = [int]($matches -eq 1)
            } catch {
                $present = 0
            }
            $connection.StandardInput.WriteLine("PRESENT $present")
            if ($previous -ne $present) {
                if ($Language -eq 'ko') {
                    $status = if ($present) { '연결됨' } else { '연결 해제됨' }
                    Write-Output "$Slot 윈도우 마우스 $status"
                } else {
                    $status = if ($present) { 'connected' } else { 'disconnected' }
                    Write-Output "Mouse on $Slot Windows PC is $status."
                }
                $previous = $present
            }
            Start-Sleep -Milliseconds 400
        }
    } catch [IO.IOException] {
        # SSH may exit while a heartbeat is in progress.
    } finally {
        if (-not $connection.HasExited) { $connection.Kill() }
        $null = $reader.Join(3000)
        $connection.Dispose()
    }
    Start-Sleep -Seconds 1
}
