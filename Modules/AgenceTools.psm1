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

Export-ModuleMember -Function Test-AgenceConfig, Get-AgenceCredential
