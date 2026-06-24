# ===========================================================================
# Stage 2 - post-promotion configuration
#   Runs at startup (scheduled task) after the DC is online. Idempotent.
#   - Waits for AD DS to be available
#   - Creates a test OU and a test user
#   - GPO: auto-launch Notepad at user logon (all users)
#   - GPO: restrict C:\ for non-admin users (linked to the test OU)
#   - Scheduled task: daily reboot at 03:00
#   - Self-cleans the Stage 2 startup task
#
# Can also be run manually:  powershell -ExecutionPolicy Bypass -File configure-ad.ps1
# ===========================================================================

$ErrorActionPreference = "Stop"
$workDir = "C:\ad-lab"
Start-Transcript -Path "$workDir\stage2.log" -Append

try {
    $params           = Get-Content "$workDir\params.json" -Raw | ConvertFrom-Json
    $DomainName       = $params.DomainName
    $TestUserPassword = $params.TestUserPassword

    # --- Wait until AD DS is ready ------------------------------------------
    Import-Module ActiveDirectory -ErrorAction SilentlyContinue
    $domain = $null
    for ($i = 0; $i -lt 60; $i++) {
        try {
            $domain = Get-ADDomain -ErrorAction Stop
            break
        }
        catch {
            Start-Sleep -Seconds 15
            Import-Module ActiveDirectory -ErrorAction SilentlyContinue
        }
    }
    if (-not $domain) { throw "AD DS did not become available in time." }

    $domainDN = $domain.DistinguishedName   # e.g. DC=corp,DC=example,DC=com

    Import-Module GroupPolicy

    # --- Test OU ------------------------------------------------------------
    $ouName = "TestOU"
    $ouDN   = "OU=$ouName,$domainDN"
    if (-not (Get-ADOrganizationalUnit -Filter "Name -eq '$ouName'" -ErrorAction SilentlyContinue)) {
        New-ADOrganizationalUnit -Name $ouName -Path $domainDN -ProtectedFromAccidentalDeletion $false
    }

    # --- Test user ----------------------------------------------------------
    $userSam = "testuser"
    if (-not (Get-ADUser -Filter "SamAccountName -eq '$userSam'" -ErrorAction SilentlyContinue)) {
        New-ADUser `
            -Name "Test User" `
            -SamAccountName $userSam `
            -UserPrincipalName "$userSam@$DomainName" `
            -AccountPassword (ConvertTo-SecureString $TestUserPassword -AsPlainText -Force) `
            -Path $ouDN `
            -Enabled $true `
            -ChangePasswordAtLogon $false `
            -PasswordNeverExpires $true
    }

    # --- GPO 1: auto-launch Notepad at logon (computer policy = all users) ---
    # Implements "Run these programs at user logon" via its registry backing.
    $gpo1Name = "Auto-Launch Notepad"
    if (-not (Get-GPO -Name $gpo1Name -ErrorAction SilentlyContinue)) {
        New-GPO -Name $gpo1Name | Out-Null
    }
    Set-GPRegistryValue -Name $gpo1Name `
        -Key "HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run" `
        -ValueName "1" -Type String -Value "notepad.exe" | Out-Null

    $linkedAtDomain = @((Get-GPInheritance -Target $domainDN).GpoLinks.DisplayName)
    if ($linkedAtDomain -notcontains $gpo1Name) {
        New-GPLink -Name $gpo1Name -Target $domainDN -LinkEnabled Yes -ErrorAction SilentlyContinue | Out-Null
    }

    # --- GPO 2: restrict C:\ for non-admins (linked to TestOU) --------------
    # NoViewOnDrive (prevent access) + NoDrives (hide). Bitmask: A=1 B=2 C=4...
    $gpo2Name = "Restrict C Drive"
    if (-not (Get-GPO -Name $gpo2Name -ErrorAction SilentlyContinue)) {
        New-GPO -Name $gpo2Name | Out-Null
    }
    Set-GPRegistryValue -Name $gpo2Name `
        -Key "HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer" `
        -ValueName "NoViewOnDrive" -Type DWord -Value 4 | Out-Null
    Set-GPRegistryValue -Name $gpo2Name `
        -Key "HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer" `
        -ValueName "NoDrives" -Type DWord -Value 4 | Out-Null

    $linkedAtOu = @((Get-GPInheritance -Target $ouDN).GpoLinks.DisplayName)
    if ($linkedAtOu -notcontains $gpo2Name) {
        New-GPLink -Name $gpo2Name -Target $ouDN -LinkEnabled Yes -ErrorAction SilentlyContinue | Out-Null
    }

    # --- Scheduled task: daily reboot at 03:00 ------------------------------
    $rebootTask = "Daily Reboot"
    if (Get-ScheduledTask -TaskName $rebootTask -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $rebootTask -Confirm:$false
    }
    $rebootAction    = New-ScheduledTaskAction -Execute "shutdown.exe" -Argument "/r /t 60 /f /c `"Scheduled daily reboot`""
    $rebootTrigger   = New-ScheduledTaskTrigger -Daily -At 3:00am
    $rebootPrincipal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $rebootTask -Action $rebootAction -Trigger $rebootTrigger `
        -Principal $rebootPrincipal -Description "Reboots the server once daily at 03:00" | Out-Null

    # --- Apply policies now -------------------------------------------------
    gpupdate /force | Out-Null

    # --- Self-clean: remove the Stage 2 startup task ------------------------
    Unregister-ScheduledTask -TaskName "ADLab-Stage2" -Confirm:$false -ErrorAction SilentlyContinue

    "Stage 2 completed at $(Get-Date -Format o)" | Set-Content "$workDir\stage2-complete.marker"
}
catch {
    Write-Error $_
    throw
}
finally {
    Stop-Transcript
}
