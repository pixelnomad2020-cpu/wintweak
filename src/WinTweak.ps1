#Requires -Version 5.1
<#
.SYNOPSIS
    WinTweak - pannello di personalizzazione di Windows con backup e ripristino.

.DESCRIPTION
    Applica tweak di privacy, interfaccia e prestazioni definiti in catalog/tweaks.json.
    Ogni modifica viene registrata in un backup: -Restore rimette tutto com'era.

.PARAMETER Preset
    Applica un preset: Gaming, Privacy, Minimal, Performance.

.PARAMETER Tweak
    Applica una o piu voci per id (es. -Tweak telemetry-off,file-ext).

.PARAMETER All
    Applica tutte le voci del catalogo.

.PARAMETER List
    Elenca le voci disponibili senza modificare nulla.

.PARAMETER Restore
    Ripristina l'ultimo backup, oppure quello indicato con -BackupPath.

.EXAMPLE
    .\WinTweak.ps1 -List

.EXAMPLE
    .\WinTweak.ps1 -Preset Privacy

.EXAMPLE
    .\WinTweak.ps1 -Restore
#>
[CmdletBinding()]
param(
    [ValidateSet('Gaming', 'Privacy', 'Minimal', 'Performance')]
    [string]$Preset,

    [string[]]$Tweak,

    [switch]$All,
    [switch]$List,
    [switch]$Restore,
    [switch]$DryRun,
    [string]$BackupPath,
    [switch]$NoRestorePoint,
    [string]$BackupRoot = (Join-Path $env:ProgramData 'WinTweak\backups')
)

$ErrorActionPreference = 'Stop'
$script:DryRun = [bool]$DryRun
$script:LogBox = $null
$script:Exported = @{}
$script:CheckBoxes = New-Object System.Collections.ArrayList

# ---------------------------------------------------------------- utilita

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')

    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line = '[' + $stamp + '] [' + $Level + '] ' + $Message

    $color = 'Gray'
    if ($Level -eq 'ERROR') { $color = 'Red' }
    elseif ($Level -eq 'WARN') { $color = 'Yellow' }
    elseif ($Level -eq 'OK') { $color = 'Green' }

    Write-Host $line -ForegroundColor $color

    if ($script:LogBox) {
        $script:LogBox.AppendText($line + [Environment]::NewLine)
        $script:LogBox.SelectionStart = $script:LogBox.Text.Length
        $script:LogBox.ScrollToCaret()
        [System.Windows.Forms.Application]::DoEvents()
    }
}

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Restart-Elevated {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath))
    if ($Preset) { $argList += @('-Preset', $Preset) }
    if ($Tweak) { $argList += @('-Tweak', ($Tweak -join ',')) }
    if ($All) { $argList += '-All' }
    if ($Restore) { $argList += '-Restore' }
    if ($List) { $argList += '-List' }
    if ($NoRestorePoint) { $argList += '-NoRestorePoint' }
    if ($DryRun) { $argList += '-DryRun' }
    if ($BackupPath) { $argList += @('-BackupPath', ('"{0}"' -f $BackupPath)) }

    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList ($argList -join ' ')
}

function Import-Catalog {
    $candidates = @(
        (Join-Path $PSScriptRoot 'catalog\tweaks.json'),
        (Join-Path $PSScriptRoot '..\catalog\tweaks.json')
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return (Get-Content -LiteralPath $candidate -Raw -Encoding UTF8 | ConvertFrom-Json)
        }
    }

    throw 'catalog/tweaks.json non trovato accanto allo script.'
}

function Get-RegRoot {
    param([string]$Hive)

    switch ($Hive.ToUpperInvariant()) {
        'HKLM' { return 'Registry::HKEY_LOCAL_MACHINE' }
        'HKCU' { return 'Registry::HKEY_CURRENT_USER' }
        'HKCR' { return 'Registry::HKEY_CLASSES_ROOT' }
        'HKU'  { return 'Registry::HKEY_USERS' }
        default { throw ('Hive non supportato: ' + $Hive) }
    }
}

# ---------------------------------------------------------------- backup

function New-RestorePoint {
    try {
        Enable-ComputerRestore -Drive ($env:SystemDrive + '\') -ErrorAction Stop
        Checkpoint-Computer -Description 'WinTweak' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
        Write-Log 'Punto di ripristino di sistema creato.' 'OK'
    }
    catch {
        Write-Log ('Punto di ripristino non creato: ' + $_.Exception.Message) 'WARN'
    }
}

function Start-Session {
    param([string]$Label)

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $folder = Join-Path $BackupRoot ($stamp + '-' + $Label)
    if (-not $script:DryRun) {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
    }

    return [pscustomobject]@{
        startedAt   = (Get-Date).ToString('o')
        label       = $Label
        folder      = $folder
        tweaks      = @()
        registry    = New-Object System.Collections.ArrayList
        services    = New-Object System.Collections.ArrayList
        removedApps = New-Object System.Collections.ArrayList
    }
}

function Save-State {
    param($State)

    if ($script:DryRun) { return }

    $stateFile = Join-Path $State.folder 'state.json'
    $State | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $stateFile -Encoding UTF8

    $latest = Join-Path $BackupRoot 'latest.txt'
    Set-Content -LiteralPath $latest -Value $State.folder -Encoding UTF8

    Write-Log ('Backup salvato in ' + $State.folder)
}

# ---------------------------------------------------------------- azioni

function Set-RegValue {
    param($Action, $State)

    $root = Get-RegRoot $Action.hive
    $path = $root + '\' + $Action.path
    $name = $Action.name
    if ([string]::IsNullOrEmpty($name)) { $name = '(default)' }

    $kind = 'DWord'
    if ($Action.kind) { $kind = $Action.kind }

    $existed = $false
    $old = $null
    try {
        $old = (Get-ItemProperty -Path $path -Name $name -ErrorAction Stop).$name
        $existed = $true
    }
    catch {
        Write-Verbose ('Valore assente: ' + $path + '\' + $name)
    }

    $null = $State.registry.Add([pscustomobject]@{
        hive    = $Action.hive
        path    = $Action.path
        name    = $name
        existed = $existed
        value   = $old
        kind    = $kind
    })

    $native = $Action.hive + '\' + $Action.path
    if (-not $script:Exported.ContainsKey($native)) {
        $file = Join-Path $State.folder (('{0}.reg' -f ($script:Exported.Count + 1)))
        & reg.exe export $native $file /y 2>$null | Out-Null
        $script:Exported[$native] = $true
    }

    if (-not (Test-Path -Path $path)) {
        New-Item -Path $path -Force | Out-Null
    }

    try {
        New-ItemProperty -Path $path -Name $name -Value $Action.value -PropertyType $kind -Force -ErrorAction Stop | Out-Null
    }
    catch {
        Set-ItemProperty -Path $path -Name $name -Value $Action.value -ErrorAction Stop | Out-Null
    }
}

function Set-ServiceState {
    param($Action, $State)

    $service = Get-Service -Name $Action.name -ErrorAction SilentlyContinue
    if (-not $service) {
        Write-Log ('Servizio non trovato: ' + $Action.name) 'WARN'
        return
    }

    $previous = 'Unknown'
    $wmi = Get-CimInstance -ClassName Win32_Service -Filter ("Name='" + $Action.name + "'") -ErrorAction SilentlyContinue
    if ($wmi) { $previous = $wmi.StartMode }

    $null = $State.services.Add([pscustomobject]@{ name = $Action.name; startMode = $previous })

    $target = 'Disabled'
    if ($Action.startup) { $target = $Action.startup }

    try {
        Set-Service -Name $Action.name -StartupType $target -ErrorAction Stop
        if ($Action.stop -and $service.Status -eq 'Running') {
            Stop-Service -Name $Action.name -Force -ErrorAction SilentlyContinue
        }
        Write-Log ('Servizio ' + $Action.name + ': ' + $previous + ' -> ' + $target)
    }
    catch {
        Write-Log ('Servizio ' + $Action.name + ': ' + $_.Exception.Message) 'WARN'
    }
}

function Remove-AppxTweak {
    param($Action, $State)

    foreach ($pattern in $Action.patterns) {
        $packages = Get-AppxPackage -Name $pattern -ErrorAction SilentlyContinue
        foreach ($package in $packages) {
            if ($State.removedApps -contains $package.PackageFullName) { continue }

            Write-Log ('Rimozione app: ' + $package.Name)
            try {
                Remove-AppxPackage -Package $package.PackageFullName -AllUsers -ErrorAction Stop
            }
            catch {
                try {
                    Remove-AppxPackage -Package $package.PackageFullName -ErrorAction Stop
                }
                catch {
                    Write-Log ('App non rimossa: ' + $package.Name) 'WARN'
                    continue
                }
            }
            $State.removedApps.Add($package.PackageFullName) | Out-Null
        }
    }
}

function Restart-Explorer {
    Write-Log 'Riavvio di Esplora risorse...'
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
}

function Invoke-Action {
    param($Action, $State)

    if ($script:DryRun) {
        Write-Log ('[prova] ' + $Action.type + ': ' + ($Action | ConvertTo-Json -Compress -Depth 4))
        return
    }

    switch ($Action.type) {
        'registry' { Set-RegValue -Action $Action -State $State }
        'service'  { Set-ServiceState -Action $Action -State $State }
        'appx'     { Remove-AppxTweak -Action $Action -State $State }
        default    { Write-Log ('Azione non supportata: ' + $Action.type) 'WARN' }
    }
}

function Invoke-Apply {
    param(
        [string[]]$Ids,
        $Catalog,
        [bool]$CreateRestorePoint = $true,
        [string]$Label = 'cli'
    )

    if (-not (Test-Admin)) { throw 'Servono privilegi di amministratore.' }
    if ($CreateRestorePoint -and -not $script:DryRun) { New-RestorePoint }

    $state = Start-Session -Label $Label
    $applied = 0
    $needsExplorer = $false

    foreach ($id in $Ids) {
        $item = $Catalog.tweaks | Where-Object { $_.id -eq $id } | Select-Object -First 1
        if (-not $item) {
            Write-Log ('Voce sconosciuta: ' + $id) 'WARN'
            continue
        }

        Write-Log ('Applico: ' + $item.name)
        foreach ($action in $item.actions) {
            Invoke-Action -Action $action -State $state
        }
        if ($item.restartExplorer) { $needsExplorer = $true }
        $state.tweaks += $id
        $applied++
    }

    Save-State -State $state
    if ($needsExplorer -and -not $script:DryRun) { Restart-Explorer }

    Write-Log ('Completato: ' + $applied + ' voci applicate.') 'OK'
    return $state
}

function Restore-LastBackup {
    param([string]$Path)

    if (-not $Path) {
        $latest = Join-Path $BackupRoot 'latest.txt'
        if (-not (Test-Path -LiteralPath $latest)) {
            Write-Log 'Nessun backup trovato: nulla da ripristinare.' 'WARN'
            return
        }
        $Path = (Get-Content -LiteralPath $latest -Raw).Trim()
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Log ('Cartella di backup inesistente: ' + $Path) 'ERROR'
        return
    }

    $stateFile = Join-Path $Path 'state.json'
    if (-not (Test-Path -LiteralPath $stateFile)) {
        Write-Log ('state.json mancante in ' + $Path) 'ERROR'
        return
    }

    $state = Get-Content -LiteralPath $stateFile -Raw -Encoding UTF8 | ConvertFrom-Json

    Write-Log ('Ripristino del backup ' + $Path)

    $entries = @($state.registry)
    [array]::Reverse($entries)

    foreach ($entry in $entries) {
        $root = Get-RegRoot $entry.hive
        $full = $root + '\' + $entry.path

        try {
            if ($entry.existed) {
                $value = $entry.value
                if ($entry.kind -eq 'Binary' -and $value -is [array]) { $value = [byte[]]$value }
                if (-not (Test-Path -Path $full)) { New-Item -Path $full -Force | Out-Null }
                New-ItemProperty -Path $full -Name $entry.name -Value $value -PropertyType $entry.kind -Force -ErrorAction Stop | Out-Null
            }
            else {
                Remove-ItemProperty -Path $full -Name $entry.name -ErrorAction SilentlyContinue
            }
            Write-Log ('Ripristinato: ' + $entry.path + '\' + $entry.name)
        }
        catch {
            Write-Log ('Ripristino fallito per ' + $entry.path + ': ' + $_.Exception.Message) 'WARN'
        }
    }

    foreach ($service in @($state.services)) {
        try {
            Set-Service -Name $service.name -StartupType $service.startMode -ErrorAction Stop
            Write-Log ('Servizio ' + $service.name + ' riportato a ' + $service.startMode)
        }
        catch {
            Write-Log ('Servizio ' + $service.name + ': ' + $_.Exception.Message) 'WARN'
        }
    }

    if (@($state.removedApps).Count -gt 0) {
        Write-Log ('App rimosse da reinstallare manualmente dal Microsoft Store: ' + (@($state.removedApps) -join ', ')) 'WARN'
    }

    Restart-Explorer
    Write-Log 'Ripristino completato.' 'OK'
}

# ---------------------------------------------------------------- interfaccia

function Show-Gui {
    param($Catalog)

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'WinTweak 1.0'
    $form.ClientSize = New-Object System.Drawing.Size(800, 720)
    $form.MinimumSize = New-Object System.Drawing.Size(700, 560)
    $form.StartPosition = 'CenterScreen'
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $layout = New-Object System.Windows.Forms.TableLayoutPanel
    $layout.Dock = 'Fill'
    $layout.ColumnCount = 1
    $layout.RowCount = 3
    $layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 56)))
    $layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    $layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 260)))
    $form.Controls.Add($layout)

    $header = New-Object System.Windows.Forms.Label
    $header.Text = 'WinTweak - seleziona le modifiche e premi Applica'
    $header.Dock = 'Fill'
    $header.Padding = New-Object System.Windows.Forms.Padding(14, 14, 14, 0)
    $header.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 12)
    $layout.Controls.Add($header, 0, 0)

    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Dock = 'Fill'
    $layout.Controls.Add($tabs, 0, 1)

    $tip = New-Object System.Windows.Forms.ToolTip

    $categories = $Catalog.tweaks | Select-Object -ExpandProperty category -Unique

    foreach ($category in $categories) {
        $page = New-Object System.Windows.Forms.TabPage
        $page.Text = $category
        $page.AutoScroll = $true

        $panel = New-Object System.Windows.Forms.FlowLayoutPanel
        $panel.Dock = 'Fill'
        $panel.FlowDirection = 'TopDown'
        $panel.WrapContents = $false
        $panel.AutoScroll = $true
        $panel.Padding = New-Object System.Windows.Forms.Padding(14, 12, 14, 12)

        foreach ($item in ($Catalog.tweaks | Where-Object { $_.category -eq $category })) {
            $check = New-Object System.Windows.Forms.CheckBox
            $check.Text = $item.name
            $check.Tag = $item.id
            $check.AutoSize = $true
            $check.MinimumSize = New-Object System.Drawing.Size(700, 26)
            $check.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 10)

            if ($item.description) { $tip.SetToolTip($check, $item.description) }

            $panel.Controls.Add($check)
            $script:CheckBoxes.Add($check) | Out-Null
        }

        $page.Controls.Add($panel)
        $tabs.TabPages.Add($page)
    }

    $bottom = New-Object System.Windows.Forms.TableLayoutPanel
    $bottom.Dock = 'Fill'
    $bottom.ColumnCount = 1
    $bottom.RowCount = 3
    $bottom.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 48)))
    $bottom.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 28)))
    $bottom.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    $layout.Controls.Add($bottom, 0, 2)

    $actions = New-Object System.Windows.Forms.FlowLayoutPanel
    $actions.Dock = 'Fill'
    $actions.Padding = New-Object System.Windows.Forms.Padding(10, 8, 10, 0)

    $btnApply = New-Object System.Windows.Forms.Button
    $btnApply.Text = 'Applica'
    $btnApply.Width = 120
    $btnApply.Height = 30
    $btnApply.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)

    $btnRestore = New-Object System.Windows.Forms.Button
    $btnRestore.Text = 'Ripristina backup'
    $btnRestore.Width = 150
    $btnRestore.Height = 30

    $btnPrivacy = New-Object System.Windows.Forms.Button
    $btnPrivacy.Text = 'Preset Privacy'
    $btnPrivacy.Width = 120
    $btnPrivacy.Height = 30

    $btnGaming = New-Object System.Windows.Forms.Button
    $btnGaming.Text = 'Preset Gaming'
    $btnGaming.Width = 120
    $btnGaming.Height = 30

    $btnFolder = New-Object System.Windows.Forms.Button
    $btnFolder.Text = 'Cartella backup'
    $btnFolder.Width = 130
    $btnFolder.Height = 30

    $actions.Controls.Add($btnApply)
    $actions.Controls.Add($btnRestore)
    $actions.Controls.Add($btnPrivacy)
    $actions.Controls.Add($btnGaming)
    $actions.Controls.Add($btnFolder)
    $bottom.Controls.Add($actions, 0, 0)

    $chkRestore = New-Object System.Windows.Forms.CheckBox
    $chkRestore.Text = 'Crea un punto di ripristino di sistema prima di applicare'
    $chkRestore.Checked = $true
    $chkRestore.Dock = 'Fill'
    $chkRestore.Padding = New-Object System.Windows.Forms.Padding(12, 4, 0, 0)
    $bottom.Controls.Add($chkRestore, 0, 1)

    $logGroup = New-Object System.Windows.Forms.GroupBox
    $logGroup.Dock = 'Fill'
    $logGroup.Text = 'Registro'
    $logGroup.Padding = New-Object System.Windows.Forms.Padding(8)

    $logBox = New-Object System.Windows.Forms.TextBox
    $logBox.Dock = 'Fill'
    $logBox.Multiline = $true
    $logBox.ReadOnly = $true
    $logBox.ScrollBars = 'Vertical'
    $logBox.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    $logBox.BackColor = [System.Drawing.Color]::White
    $logGroup.Controls.Add($logBox)
    $bottom.Controls.Add($logGroup, 0, 2)

    $script:LogBox = $logBox

    $btnApply.Add_Click({
        $ids = @($script:CheckBoxes | Where-Object { $_.Checked } | ForEach-Object { $_.Tag })
        if ($ids.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show('Seleziona almeno una voce.', 'WinTweak') | Out-Null
            return
        }

        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            $state = Invoke-Apply -Ids $ids -Catalog $Catalog -CreateRestorePoint $chkRestore.Checked -Label 'gui'
            [System.Windows.Forms.MessageBox]::Show(('Modifiche applicate: ' + $ids.Count + '.' + [Environment]::NewLine + 'Backup: ' + $state.folder), 'WinTweak') | Out-Null
        }
        catch {
            Write-Log $_.Exception.Message 'ERROR'
            [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Errore') | Out-Null
        }
        finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
        }
    })

    $btnRestore.Add_Click({
        $confirm = [System.Windows.Forms.MessageBox]::Show("Ripristinare l'ultimo backup?", 'WinTweak', 'YesNo', 'Question')
        if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) { return }

        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            Restore-LastBackup
        }
        catch {
            Write-Log $_.Exception.Message 'ERROR'
        }
        finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
        }
    })

    $applyPreset = {
        param([string]$name)

        foreach ($check in $script:CheckBoxes) { $check.Checked = $false }
        foreach ($item in ($Catalog.tweaks | Where-Object { $_.presets -contains $name })) {
            $target = $script:CheckBoxes | Where-Object { $_.Tag -eq $item.id } | Select-Object -First 1
            if ($target) { $target.Checked = $true }
        }
        Write-Log ('Preset selezionato: ' + $name)
    }

    $btnPrivacy.Add_Click({ & $applyPreset 'Privacy' })
    $btnGaming.Add_Click({ & $applyPreset 'Gaming' })

    $btnFolder.Add_Click({
        if (Test-Path -LiteralPath $BackupRoot) {
            Start-Process explorer.exe -ArgumentList $BackupRoot
        }
        else {
            [System.Windows.Forms.MessageBox]::Show('Nessun backup ancora creato.', 'WinTweak') | Out-Null
        }
    })

    Write-Log 'Pronto. Seleziona le voci e premi Applica.'
    [void]$form.ShowDialog()
    $form.Dispose()
}

# ---------------------------------------------------------------- avvio

$catalog = Import-Catalog

if ($List) {
    $catalog.tweaks |
        Sort-Object category, name |
        Select-Object @{ n = 'Categoria'; e = { $_.category } }, @{ n = 'Id'; e = { $_.id } }, @{ n = 'Voce'; e = { $_.name } } |
        Format-Table -AutoSize |
        Out-String -Width 200 |
        Write-Host
    return
}

if (-not (Test-Admin)) {
    Write-Host 'Sono necessari privilegi di amministratore: riavvio con elevazione...' -ForegroundColor Yellow
    Restart-Elevated
    return
}

if ($Restore) {
    Restore-LastBackup -Path $BackupPath
    return
}

$ids = @()
if ($Preset) { $ids += @($catalog.tweaks | Where-Object { $_.presets -contains $Preset } | ForEach-Object { $_.id }) }
if ($Tweak) { $ids += $Tweak }
if ($All) { $ids += @($catalog.tweaks | ForEach-Object { $_.id }) }

if ($ids.Count -gt 0) {
    $label = 'cli'
    if ($Preset) { $label = $Preset }
    Invoke-Apply -Ids $ids -Catalog $catalog -CreateRestorePoint (-not $NoRestorePoint) -Label $label | Out-Null
    return
}

Show-Gui -Catalog $catalog
