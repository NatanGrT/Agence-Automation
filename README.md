\# Agence-Automation



Outil d'automatisation PowerShell pour le provisionnement Active Directory / DNS et l'audit d'infrastructure.



\## Structure du projet



\- `Main.ps1` : orchestrateur principal (supporte `-WhatIf`, gestion `try/catch/finally` et code de retour).

\- `Modules\\AgenceTools.psm1` : module regroupant les fonctions métier (`Test-AgenceConfig`, `Get-AgenceCredential`, `New-AgenceUsers`, `Add-AgenceDnsRecords`, `Invoke-AgenceAudit`).

\- `config.json` : paramètres d'environnement (IP du DC, domaine, seuils, chemins CSV).

\- `Data\\` : fichiers sources `employes.csv` et `serveurs.csv`.

\- `Reports\\` : rapports d'audit CSV horodatés.



\## Utilisation



```powershell

\# Simulation sans modification

.\\Main.ps1 -WhatIf



\# Exécution réelle

.\\Main.ps1

