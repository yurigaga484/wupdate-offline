Set-StrictMode -Version Latest

function ConvertTo-WuoOsProfile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$OperatingSystem
    )

    $caption = [string]$OperatingSystem.Caption
    $architecture = if ($OperatingSystem.OSArchitecture -match '64') { 'x64' } else { 'x86' }

    [pscustomobject]@{
        Caption      = $caption
        Version      = [string]$OperatingSystem.Version
        BuildNumber  = [string]$OperatingSystem.BuildNumber
        Architecture = $architecture
        Product      = if ($caption -match 'Windows Server') { 'Windows Server' } elseif ($caption -match 'Windows 11') { 'Windows 11' } else { 'Windows 10' }
    }
}

function Invoke-WuoOfflineScan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]]$ComputerName,

        [Parameter(Mandatory)]
        [string]$OutputPath,

        [pscredential]$Credential,

        [string]$WsusScanCabPath
    )

    $scanStarted = Get-Date
    $results = foreach ($computer in $ComputerName) {
        $invokeParams = @{
            ComputerName = $computer
            ScriptBlock = {
                param([string]$RemoteCabPath)

                $os = Get-CimInstance -ClassName Win32_OperatingSystem
                $hotfixes = Get-HotFix | Select-Object -Property HotFixID, Description, InstalledOn, InstalledBy
                $missingUpdates = @()

                if ($RemoteCabPath) {
                    $session = New-Object -ComObject 'Microsoft.Update.Session'
                    $serviceManager = New-Object -ComObject 'Microsoft.Update.ServiceManager'
                    $service = $serviceManager.AddScanPackageService('WUpdate Offline Scan', $RemoteCabPath, 1)
                    $searcher = $session.CreateUpdateSearcher()
                    $searcher.ServerSelection = 3
                    $searcher.ServiceID = $service.ServiceID
                    $searchResult = $searcher.Search("IsInstalled=0 and Type='Software'")

                    $missingUpdates = for ($index = 0; $index -lt $searchResult.Updates.Count; $index++) {
                        $update = $searchResult.Updates.Item($index)
                        $downloadUrls = @()
                        for ($contentIndex = 0; $contentIndex -lt $update.DownloadContents.Count; $contentIndex++) {
                            $content = $update.DownloadContents.Item($contentIndex)
                            if ($content.DownloadUrl) {
                                $downloadUrls += [string]$content.DownloadUrl
                            }
                        }

                        [pscustomobject]@{
                            UpdateId = [string]$update.Identity.UpdateID
                            RevisionNumber = [int]$update.Identity.RevisionNumber
                            Title = [string]$update.Title
                            KbArticleIds = @($update.KBArticleIDs | ForEach-Object { "KB$_" })
                            MsrcSeverity = [string]$update.MsrcSeverity
                            RebootRequired = [bool]$update.RebootRequired
                            DownloadUrls = @($downloadUrls)
                        }
                    }

                    $serviceManager.RemoveService($service.ServiceID)
                }

                [pscustomobject]@{
                    ComputerName = $env:COMPUTERNAME
                    OperatingSystem = $os | Select-Object -Property Caption, Version, BuildNumber, OSArchitecture
                    InstalledUpdates = @($hotfixes)
                    MissingUpdates = @($missingUpdates)
                    ScannedAt = (Get-Date).ToUniversalTime().ToString('o')
                }
            }
            ArgumentList = @($null)
            ErrorAction = 'Stop'
        }

        if ($WsusScanCabPath) {
            $remoteCabPath = "\\$computer\C$\ProgramData\WUpdateOffline\wsusscn2.cab"
            New-Item -ItemType Directory -Path (Split-Path -Path $remoteCabPath -Parent) -Force | Out-Null
            Copy-Item -Path $WsusScanCabPath -Destination $remoteCabPath -Force
            $invokeParams.ArgumentList = @('C:\ProgramData\WUpdateOffline\wsusscn2.cab')
        }

        if ($Credential) {
            $invokeParams.Credential = $Credential
        }

        $remoteResult = Invoke-Command @invokeParams
        $profile = ConvertTo-WuoOsProfile -OperatingSystem $remoteResult.OperatingSystem

        [pscustomobject]@{
            ComputerName = $computer
            OperatingSystem = $profile
            InstalledKb = @($remoteResult.InstalledUpdates | ForEach-Object { [string]$_.HotFixID } | Where-Object { $_ })
            InstalledUpdates = @($remoteResult.InstalledUpdates)
            MissingUpdates = @($remoteResult.MissingUpdates)
            ScannedAt = $remoteResult.ScannedAt
        }
    }

    $document = [pscustomobject]@{
        schemaVersion = '1.0'
        scanStartedAt = $scanStarted.ToUniversalTime().ToString('o')
        scanFinishedAt = (Get-Date).ToUniversalTime().ToString('o')
        computers = @($results)
    }

    $parent = Split-Path -Path $OutputPath -Parent
    if ($parent -and -not (Test-Path -Path $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $document | ConvertTo-Json -Depth 8 | Set-Content -Path $OutputPath -Encoding UTF8
    $document
}

function Test-WuoUpdateApplies {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Computer,

        [Parameter(Mandatory)]
        [object]$Update
    )

    $installed = @($Computer.InstalledKb | ForEach-Object { [string]$_ })
    if ($installed -contains [string]$Update.kb) {
        return $false
    }

    $product = [string]$Computer.OperatingSystem.Product
    if ($Update.products -and @($Update.products) -notcontains $product) {
        return $false
    }

    $architecture = [string]$Computer.OperatingSystem.Architecture
    if ($Update.architectures -and @($Update.architectures) -notcontains $architecture) {
        return $false
    }

    $build = [int]$Computer.OperatingSystem.BuildNumber
    if ($Update.osBuildMin -and $build -lt [int]$Update.osBuildMin) {
        return $false
    }

    if ($Update.osBuildMax -and $build -gt [int]$Update.osBuildMax) {
        return $false
    }

    $true
}

function New-WuoDownloadManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ScanResultPath,

        [string]$UpdateDatabasePath,

        [Parameter(Mandatory)]
        [string]$OutputPath
    )

    $scan = Get-Content -Path $ScanResultPath -Raw | ConvertFrom-Json
    $database = $null
    if ($UpdateDatabasePath) {
        $database = Get-Content -Path $UpdateDatabasePath -Raw | ConvertFrom-Json
    }

    $items = foreach ($computer in @($scan.computers)) {
        if ($database) {
            foreach ($update in @($database.updates)) {
                if (Test-WuoUpdateApplies -Computer $computer -Update $update) {
                    [pscustomobject]@{
                        computerName = $computer.ComputerName
                        kb = $update.kb
                        title = $update.title
                        url = $update.url
                        sha256 = $update.sha256
                        fileName = $update.fileName
                        product = $computer.OperatingSystem.Product
                        buildNumber = $computer.OperatingSystem.BuildNumber
                    }
                }
            }
        }
        else {
            foreach ($update in @($computer.MissingUpdates)) {
                $kb = @($update.KbArticleIds | Select-Object -First 1)
                $downloadUrls = @($update.DownloadUrls)
                if ($downloadUrls.Count -eq 0) {
                    [pscustomobject]@{
                        computerName = $computer.ComputerName
                        kb = if ($kb) { $kb[0] } else { $update.UpdateId }
                        title = $update.Title
                        url = $null
                        sha256 = $null
                        fileName = $null
                        product = $computer.OperatingSystem.Product
                        buildNumber = $computer.OperatingSystem.BuildNumber
                    }
                }
                else {
                    foreach ($url in $downloadUrls) {
                        $fileName = Split-Path -Path ([uri]$url).AbsolutePath -Leaf
                        [pscustomobject]@{
                            computerName = $computer.ComputerName
                            kb = if ($kb) { $kb[0] } else { $update.UpdateId }
                            title = $update.Title
                            url = $url
                            sha256 = $null
                            fileName = $fileName
                            product = $computer.OperatingSystem.Product
                            buildNumber = $computer.OperatingSystem.BuildNumber
                        }
                    }
                }
            }
        }
    }

    $downloads = $items | Where-Object { $_.url } | Group-Object -Property url | ForEach-Object {
        $first = $_.Group[0]
        [pscustomobject]@{
            kb = $first.kb
            title = $first.title
            url = $first.url
            sha256 = $first.sha256
            fileName = $first.fileName
            requiredBy = @($_.Group | Select-Object -ExpandProperty computerName -Unique)
        }
    }

    $manifest = [pscustomobject]@{
        schemaVersion = '1.0'
        generatedAt = (Get-Date).ToUniversalTime().ToString('o')
        downloads = @($downloads)
        perComputer = @($items | Group-Object -Property computerName | ForEach-Object {
            [pscustomobject]@{
                computerName = $_.Name
                missingUpdates = @($_.Group | Select-Object -Property kb, title, fileName)
            }
        })
    }

    $parent = Split-Path -Path $OutputPath -Parent
    if ($parent -and -not (Test-Path -Path $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $manifest | ConvertTo-Json -Depth 8 | Set-Content -Path $OutputPath -Encoding UTF8
    $manifest
}

function Install-WuoOfflineBundle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$BundlePath,

        [Parameter(Mandatory)]
        [string[]]$ComputerName,

        [Parameter(Mandatory)]
        [datetime]$InstallAt,

        [int]$DeferHours = 0,

        [pscredential]$Credential
    )

    $manifestPath = Join-Path -Path $BundlePath -ChildPath 'download-manifest.json'
    $manifest = Get-Content -Path $manifestPath -Raw | ConvertFrom-Json

    foreach ($computer in $ComputerName) {
        $computerShortName = ($computer -split '\.')[0]
        $computerPlan = @($manifest.perComputer | Where-Object {
            $_.computerName -eq $computer -or
            $_.computerName -eq $computerShortName -or
            (($_.computerName -split '\.')[0]) -eq $computerShortName
        })
        if (-not $computerPlan) {
            Write-Warning "No missing update plan found for $computer."
            continue
        }

        $destination = "\\$computer\C$\ProgramData\WUpdateOffline"
        New-Item -ItemType Directory -Path $destination -Force | Out-Null
        Copy-Item -Path (Join-Path -Path $BundlePath -ChildPath '*') -Destination $destination -Recurse -Force

        $invokeParams = @{
            ComputerName = $computer
            ScriptBlock = {
                param([datetime]$RemoteInstallAt, [int]$RemoteDeferHours)

                $taskScript = 'C:\ProgramData\WUpdateOffline\Install-Updates.ps1'
                $argument = "-NoProfile -ExecutionPolicy Bypass -File `"$taskScript`" -DeferHours $RemoteDeferHours"
                $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argument
                $trigger = New-ScheduledTaskTrigger -Once -At $RemoteInstallAt
                $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -RunLevel Highest

                Register-ScheduledTask -TaskName 'WUpdateOfflineInstall' -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
            }
            ArgumentList = @($InstallAt, $DeferHours)
            ErrorAction = 'Stop'
        }

        if ($Credential) {
            $invokeParams.Credential = $Credential
        }

        Invoke-Command @invokeParams
    }
}

Export-ModuleMember -Function Invoke-WuoOfflineScan, New-WuoDownloadManifest, Install-WuoOfflineBundle, Test-WuoUpdateApplies
