#Requires -Version 5.1

function Test-AgenceConfig {
    <#
    .SYNOPSIS
        Charge et valide le fichier de configuration JSON ainsi que les chemins requis.
    .PARAMETER ConfigPath
        Chemin vers le fichier config.json.
    .EXAMPLE
        $config = Test-AgenceConfig -ConfigPath ".\config.json"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path $_ -PathType Leaf })]
        [string]$ConfigPath
    )

    try {
        $rawContent = Get-Content -Path $ConfigPath -Raw -ErrorAction Stop
        $config = $rawContent | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Impossible de lire ou parser le JSON '$ConfigPath' : $($_.Exception.Message)"
    }

    $requiredKeys = @(
        'DomainControllerIP', 'DomainName', 'DomainDN', 'CredentialFile',
        'CsvEmployes', 'CsvServeurs', 'ReportDirectory', 'DiskWarningThresholdGB'
    )

    foreach ($key in $requiredKeys) {
        if (-not ($config.PSObject.Properties.Name -contains $key) -or [string]::IsNullOrWhiteSpace($config.$key)) {
            throw "Clé obligatoire manquante ou vide dans config.json : '$key'."
        }
    }

    foreach ($csvProp in @('CsvEmployes', 'CsvServeurs')) {
        $csvPath = $config.$csvProp
        if (-not (Test-Path -Path $csvPath -PathType Leaf)) {
            throw "Fichier CSV introuvable : '$csvPath'."
        }
        $rows = @(Import-Csv -Path $csvPath -ErrorAction Stop)
        if ($rows.Count -eq 0) {
            throw "Le fichier CSV '$csvPath' est vide."
        }
    }

    if (-not (Test-Path -Path $config.ReportDirectory -PathType Container)) {
        New-Item -Path $config.ReportDirectory -ItemType Directory -Force -ErrorAction Stop | Out-Null
        Write-Verbose "Dossier de rapports créé : $($config.ReportDirectory)"
    }

    return $config
}

function Get-AgenceCredential {
    <#
    .SYNOPSIS
        Charge les identifiants depuis un fichier XML chiffré (DPAPI) ou les demande.
    .PARAMETER CredentialFile
        Chemin vers le fichier XML créé via Export-Clixml.
    .PARAMETER DomainName
        Nom du domaine pour pré-remplir la fenêtre Get-Credential.
    .EXAMPLE
        $cred = Get-AgenceCredential -CredentialFile "C:\Temp\AdminCreds.xml" -DomainName "lab.local"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$CredentialFile,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName
    )

    if (Test-Path -Path $CredentialFile -PathType Leaf) {
        try {
            return Import-Clixml -Path $CredentialFile -ErrorAction Stop
        }
        catch {
            throw "Échec du déchiffrement de '$CredentialFile' : $($_.Exception.Message)"
        }
    }
    else {
        Write-Warning "Fichier '$CredentialFile' introuvable. Demande interactive requise."
        $cred = Get-Credential -UserName "$DomainName\Administrateur" -Message "Identifiants d'administration Active Directory"
        if (-not $cred) {
            throw "Authentification annulée par l'utilisateur."
        }

        $saveChoice = Read-Host "Sauvegarder ces identifiants dans '$CredentialFile' ? (O/N)"
        if ($saveChoice -match '^[oOyY]$') {
            $parentDir = Split-Path -Path $CredentialFile -Parent
            if (-not (Test-Path -Path $parentDir)) {
                New-Item -Path $parentDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
            }
            $cred | Export-Clixml -Path $CredentialFile -Force -ErrorAction Stop
        }
        return $cred
    }
}

function New-AgenceUsers {
    <#
    .SYNOPSIS
        Provisionne les OU et comptes utilisateurs Active Directory à partir d'un CSV.
    .PARAMETER CsvPath
        Chemin vers le fichier employes.csv.
    .PARAMETER DomainControllerIP
        Adresse IP ou FQDN du contrôleur de domaine.
    .PARAMETER DomainName
        Nom DNS du domaine (ex: lab.local).
    .PARAMETER DomainDN
        DistinguishedName de la racine du domaine (ex: DC=lab,DC=local).
    .PARAMETER Credential
        Objet PSCredential administrateur du domaine.
    .EXAMPLE
        New-AgenceUsers -CsvPath ".\Data\employes.csv" -DomainControllerIP "192.168.221.10" -DomainName "lab.local" -DomainDN "DC=lab,DC=local" -Credential $cred -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainControllerIP,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainDN,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential
    )

    $employes = Import-Csv -Path $CsvPath -ErrorAction Stop
    $requiredCols = @('Prenom', 'Nom', 'Departement', 'Titre')
    $actualCols = $employes[0].PSObject.Properties.Name

    foreach ($col in $requiredCols) {
        if ($actualCols -notcontains $col) {
            throw "Colonne obligatoire manquante dans '$CsvPath' : '$col'."
        }
    }

    $randomBytes = [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
    $tempPlainPwd = "Ag!${randomBytes}9#"
    $securePwd = ConvertTo-SecureString -String $tempPlainPwd -AsPlainText -Force

    foreach ($emp in $employes) {
        $prenom = $emp.Prenom.Trim()
        $nom = $emp.Nom.Trim()
        $dept = $emp.Departement.Trim()
        $titre = $emp.Titre.Trim()
        $ouPath = "OU=$dept,$DomainDN"
        $sam = ("$($prenom.Substring(0, 1))$nom").ToLower() -replace '\s', ''
        $displayName = "$prenom $nom"

        $ouExists = Get-ADOrganizationalUnit -Filter "Name -eq '$dept'" -SearchBase $DomainDN -Server $DomainControllerIP -Credential $Credential -ErrorAction SilentlyContinue
        if (-not $ouExists) {
            if ($PSCmdlet.ShouldProcess($ouPath, "Créer l'Unité Organisationnelle")) {
                try {
                    New-ADOrganizationalUnit -Name $dept -Path $DomainDN -ProtectedFromAccidentalDeletion $true -Server $DomainControllerIP -Credential $Credential -ErrorAction Stop
                    Write-Host "[AD] OU créée : $ouPath" -ForegroundColor Green
                }
                catch {
                    Write-Warning "[AD] Échec création OU '$ouPath' : $($_.Exception.Message)"
                    continue
                }
            }
        }
        else {
            Write-Verbose "[AD] L'OU '$ouPath' existe déjà (ignorée)."
        }

        $userExists = Get-ADUser -Filter "SamAccountName -eq '$sam'" -Server $DomainControllerIP -Credential $Credential -ErrorAction SilentlyContinue
        if (-not $userExists) {
            if ($PSCmdlet.ShouldProcess($sam, "Créer l'utilisateur AD dans $ouPath")) {
                try {
                    New-ADUser `
                        -Name $displayName `
                        -GivenName $prenom `
                        -Surname $nom `
                        -SamAccountName $sam `
                        -UserPrincipalName "$sam@$DomainName" `
                        -Title $titre `
                        -Department $dept `
                        -Path $ouPath `
                        -AccountPassword $securePwd `
                        -ChangePasswordAtLogon $true `
                        -Enabled $true `
                        -Server $DomainControllerIP `
                        -Credential $Credential `
                        -ErrorAction Stop
                    Write-Host "[AD] Utilisateur créé : $sam ($displayName)" -ForegroundColor Green
                }
                catch {
                    Write-Warning "[AD] Échec création utilisateur '$sam' : $($_.Exception.Message)"
                }
            }
        }
        else {
            Write-Host "[AD] L'utilisateur '$sam' existe déjà (ignoré)." -ForegroundColor Yellow
        }
    }
}

function Add-AgenceDnsRecords {
    <#
    .SYNOPSIS
        Ajoute de manière idempotente les enregistrements DNS de type A via CimSession.
    .PARAMETER CsvPath
        Chemin vers le fichier serveurs.csv.
    .PARAMETER ZoneName
        Nom de la zone DNS (ex: lab.local).
    .PARAMETER CimSession
        Session CIM ouverte vers le serveur DNS.
    .EXAMPLE
        Add-AgenceDnsRecords -CsvPath ".\Data\serveurs.csv" -ZoneName "lab.local" -CimSession $session -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ZoneName,

        [Parameter(Mandatory = $true)]
        [Microsoft.Management.Infrastructure.CimSession]$CimSession
    )

    $serveurs = Import-Csv -Path $CsvPath -ErrorAction Stop
    foreach ($srv in $serveurs) {
        $hostName = $srv.Nom.Trim()
        $ip = $srv.IP.Trim()

        $existing = Get-DnsServerResourceRecord -ZoneName $ZoneName -Name $hostName -RRType A -CimSession $CimSession -ErrorAction SilentlyContinue
        if ($existing) {
            Write-Host "[DNS] Enregistrement A '$hostName' existe déjà dans '$ZoneName' (ignoré)." -ForegroundColor Yellow
            continue
        }

        if ($PSCmdlet.ShouldProcess("$hostName.$ZoneName -> $ip", "Créer l'enregistrement DNS A")) {
            try {
                Add-DnsServerResourceRecordA -ZoneName $ZoneName -Name $hostName -IPv4Address $ip -CimSession $CimSession -ErrorAction Stop
                Write-Host "[DNS] Enregistrement A créé : $hostName.$ZoneName -> $ip" -ForegroundColor Green
            }
            catch {
                Write-Warning "[DNS] Échec création '$hostName' : $($_.Exception.Message)"
            }
        }
    }
}
function Invoke-AgenceAudit {
    <#
    .SYNOPSIS
        Effectue un audit réseau et système distant puis exporte un rapport CSV horodaté.
    .PARAMETER CsvPath
        Chemin vers serveurs.csv.
    .PARAMETER DomainControllerIP
        IP du contrôleur de domaine / serveur DNS.
    .PARAMETER DomainName
        Nom DNS du domaine.
    .PARAMETER ReportDirectory
        Dossier de sortie du rapport.
    .PARAMETER DiskWarningThresholdGB
        Seuil d'alerte pour l'espace disque libre sur C: en Go.
    .PARAMETER Credential
        Identifiants administrateur pour les connexions CIM distantes.
    .EXAMPLE
        Invoke-AgenceAudit -CsvPath ".\Data\serveurs.csv" -DomainControllerIP "192.168.221.10" -DomainName "lab.local" -ReportDirectory ".\Reports" -DiskWarningThresholdGB 15 -Credential $cred
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainControllerIP,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ReportDirectory,

        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 1000)]
        [int]$DiskWarningThresholdGB,

        [Parameter(Mandatory = $true)]
        [System.Management.Automation.PSCredential]$Credential
    )

    $serveurs = Import-Csv -Path $CsvPath -ErrorAction Stop
    $results = [System.Collections.Generic.List[PSCustomObject]]::new()

    foreach ($srv in $serveurs) {
        $name = $srv.Nom.Trim()
        $ip = $srv.IP.Trim()
        $fqdn = "$name.$DomainName"

        # 1. Résolution DNS ciblée
        $dnsOk = $false
        try {
            $null = Resolve-DnsName -Name $fqdn -Server $DomainControllerIP -Type A -ErrorAction Stop
            $dnsOk = $true
        } catch { $dnsOk = $false }

        # 2. Ping & Ports (WinRM 5985 / RDP 3389)
        $pingOk = Test-Connection -ComputerName $ip -Count 1 -Quiet
        $winrmOk = $false
	try {
    		$tcp = [System.Net.Sockets.TcpClient]::new()
    		$winrmOk = $tcp.ConnectAsync($ip, 5985).Wait(1000) -and $tcp.Connected
    		$tcp.Close()
	} catch { $winrmOk = $false }

	$rdpOk = $false
	try {
   		 $tcp = [System.Net.Sockets.TcpClient]::new()
    		$rdpOk = $tcp.ConnectAsync($ip, 3389).Wait(1000) -and 		$tcp.Connected
   	 $tcp.Close()
	} catch { $rdpOk = $false }
        # 3. Audit système distant si WinRM est ouvert
        $freeGB = 'N/A'
        $diskStatus = 'N/A'
        $svcDns = 'N/A'
        $svcNtds = 'N/A'

        if ($winrmOk) {
            $auditSession = $null
            try {
                $auditSession = New-CimSession -ComputerName $ip -Credential $Credential -ErrorAction Stop
                $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'" -CimSession $auditSession -ErrorAction Stop
                $freeGB = [math]::Round($disk.FreeSpace / 1GB, 2)
                $diskStatus = if ($freeGB -lt $DiskWarningThresholdGB) { 'ALERTE' } else { 'OK' }

                $dnsService = Get-CimInstance -ClassName Win32_Service -Filter "Name='DNS'" -CimSession $auditSession -ErrorAction SilentlyContinue
                $ntdsService = Get-CimInstance -ClassName Win32_Service -Filter "Name='NTDS'" -CimSession $auditSession -ErrorAction SilentlyContinue
                $svcDns = if ($dnsService) { $dnsService.State } else { 'Absent' }
                $svcNtds = if ($ntdsService) { $ntdsService.State } else { 'Absent' }
            }
            catch {
                $diskStatus = "ERREUR: $($_.Exception.Message)"
            }
            finally {
                if ($auditSession) {
                    Remove-CimSession -CimSession $auditSession -ErrorAction SilentlyContinue
                }
            }
        }

        $results.Add([PSCustomObject]@{
            Serveur        = $name
            IP             = $ip
            ResolutionDNS  = if ($dnsOk) { 'OK' } else { 'KO' }
            Ping           = if ($pingOk) { 'OK' } else { 'KO' }
            Port_WinRM5985 = if ($winrmOk) { 'OUVERT' } else { 'FERME' }
            Port_RDP3389   = if ($rdpOk) { 'OUVERT' } else { 'FERME' }
            DisqueC_Go     = $freeGB
            StatutDisque   = $diskStatus
            Service_DNS    = $svcDns
            Service_NTDS   = $svcNtds
        })
    }

    $timestamp = (Get-Date).ToString('yyyyMMdd_HHmm')
    $reportPath = Join-Path -Path $ReportDirectory -ChildPath "Audit_Agence_${timestamp}.csv"
    $results | Export-Csv -Path $reportPath -NoTypeInformation -Encoding UTF8 -Delimiter ';' -ErrorAction Stop
    Write-Host "[AUDIT] Rapport généré : $reportPath" -ForegroundColor Cyan

    return $results
}
Export-ModuleMember -Function Test-AgenceConfig, Get-AgenceCredential, New-AgenceUsers, Add-AgenceDnsRecords, Invoke-AgenceAudit