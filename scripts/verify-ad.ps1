# Verifies the Domain Controller finished configuring. Used by CI via
# `az vm run-command`, and runnable manually on the box. Prints one line
# "VERIFY_RESULT=PASS" or "VERIFY_RESULT=FAIL:<failed checks>" that CI greps for.

$ErrorActionPreference = "SilentlyContinue"

$checks = [ordered]@{
    "DomainController" = [bool](Get-ADDomain)
    "TestOU"           = [bool](Get-ADOrganizationalUnit -Filter "Name -eq 'TestOU'")
    "TestUser"         = [bool](Get-ADUser -Filter "SamAccountName -eq 'testuser'")
    "GPO_Notepad"      = [bool](Get-GPO -Name "Auto-Launch Notepad")
    "GPO_RestrictC"    = [bool](Get-GPO -Name "Restrict C Drive")
    "DailyRebootTask"  = [bool](Get-ScheduledTask -TaskName "Daily Reboot")
    "Stage2Marker"     = (Test-Path "C:\ad-lab\stage2-complete.marker")
}

foreach ($c in $checks.GetEnumerator()) {
    Write-Output ("{0,-18} {1}" -f $c.Key, $c.Value)
}

$failed = @($checks.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
if ($failed.Count -eq 0) {
    Write-Output "VERIFY_RESULT=PASS"
}
else {
    Write-Output ("VERIFY_RESULT=FAIL:" + ($failed -join ","))
}
