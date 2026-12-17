[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'config.json')
)

Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'Modules\AgenceTools.psm1') -Force

$cimSession = $null

try {
    Write-Host '=== MISSION 1 : Validation de la configuration et connectivité ===' -ForegroundColor Cyan
    $config = Test-AgenceConfig -ConfigPath $ConfigPath
    $cred = Get-AgenceCredential -CredentialFile $config.CredentialFile -DomainName $config.DomainName

    $null = Get-ADDomain -Server $config.DomainControllerIP -Credential $cred -ErrorAction Stop
    Write-Host "[OK] Connexion Active Directory validée ($($config.DomainName))." -ForegroundColor Green

    $cimSession = New-CimSession -ComputerName $config.DomainControllerIP -Credential $cred -ErrorAction Stop
    Write-Host "[OK] CimSession ouverte vers $($config.DomainControllerIP)." -ForegroundColor Green

    Write-Host "`n=== MISSION 2 : Provisionnement AD et DNS ===" -ForegroundColor Cyan
    New-AgenceUsers `
        -CsvPath $config.CsvEmployes `
        -DomainControllerIP $config.DomainControllerIP `
        -DomainName $config.DomainName `
        -DomainDN $config.DomainDN `
        -Credential $cred `
        -WhatIf:$WhatIfPreference

    Add-AgenceDnsRecords `
        -CsvPath $config.CsvServeurs `
        -ZoneName $config.DomainName `
        -CimSession $cimSession `
        -WhatIf:$WhatIfPreference

    Write-Host "`n=== MISSION 3 : Supervision réseau et audit système ===" -ForegroundColor Cyan
    $audit = Invoke-AgenceAudit `
        -CsvPath $config.CsvServeurs `
        -DomainControllerIP $config.DomainControllerIP `
        -DomainName $config.DomainName `
        -ReportDirectory $config.ReportDirectory `
        -DiskWarningThresholdGB $config.DiskWarningThresholdGB `
        -Credential $cred

    $audit | Format-Table -AutoSize
}
catch {
    Write-Error "Arrêt critique du script : $($_.Exception.Message)"
    exit 1
}
finally {
    if ($cimSession) {
        Remove-CimSession -CimSession $cimSession -ErrorAction SilentlyContinue
        Write-Verbose 'CimSession fermée proprement.'
    }
}