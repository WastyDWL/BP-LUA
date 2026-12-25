param([string]$GameDir, [switch]$NonInteractive)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
try {
    if (-not (Test-Path -LiteralPath (Join-Path $root 'plugins\bp-lua.asi'))) { throw 'Распакуйте архив полностью перед установкой.' }
    if (-not $GameDir) {
        Add-Type -AssemblyName System.Windows.Forms
        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Выберите XENUS.EXE в папке установленной игры'
        $dialog.Filter = 'Xenus (Xenus.exe)|Xenus.exe|Исполняемые файлы (*.exe)|*.exe'
        $dialog.CheckFileExists = $true
        if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { exit 0 }
        if ([IO.Path]::GetFileName($dialog.FileName) -ine 'Xenus.exe') { throw 'Нужно выбрать XENUS.EXE.' }
        $GameDir = Split-Path -Parent $dialog.FileName
    }
    $game = (Resolve-Path -LiteralPath $GameDir).Path
    if (-not (Test-Path -LiteralPath (Join-Path $game 'Xenus.exe') -PathType Leaf)) { throw 'В выбранной папке не найден XENUS.EXE.' }
    if (Get-Process Xenus -ErrorAction SilentlyContinue) { throw 'Закройте Xenus перед установкой.' }
    if ([IO.Path]::GetFullPath($root).TrimEnd('\') -ieq [IO.Path]::GetFullPath($game).TrimEnd('\')) { Write-Host 'Файлы уже распакованы в папке Xenus.'; exit 0 }
    $loaderSrc = Join-Path $root 'dinput.dll'; $loaderDst = Join-Path $game 'dinput.dll'
    $installLoader = $true
    if (Test-Path -LiteralPath $loaderDst) {
        if ((Get-FileHash -LiteralPath $loaderSrc).Hash -eq (Get-FileHash -LiteralPath $loaderDst).Hash) { $installLoader = $false }
        else {
            if ($NonInteractive) { throw 'В папке игры уже есть другой dinput.dll. Сначала сделайте резервную копию и выберите подходящий ASI-загрузчик.' }
            Add-Type -AssemblyName System.Windows.Forms
            $answer = [System.Windows.Forms.MessageBox]::Show('В папке игры уже есть другой dinput.dll. Заменить его на Ultimate ASI Loader, сохранив резервную копию?', 'BP-LUA', 'YesNoCancel', 'Warning')
            if ($answer -eq [System.Windows.Forms.DialogResult]::Cancel) { exit 0 }
            if ($answer -eq [System.Windows.Forms.DialogResult]::No) { $installLoader = $false; Write-Warning 'Существующий загрузчик оставлен без изменений; его совместимость не проверена.' }
        }
    }
    $backup = Join-Path $game ('BP-LUA-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $backupCreated = $false
    function Copy-Payload([string]$relative,[bool]$preserveExisting=$false) {
        $source = Join-Path $root $relative; $target = Join-Path $game $relative
        if ($preserveExisting -and (Test-Path -LiteralPath $target)) { return }
        if (Test-Path -LiteralPath $target -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $source).Hash -eq (Get-FileHash -LiteralPath $target).Hash) { return }
            $backupFile = Join-Path $backup $relative
            New-Item -ItemType Directory -Path (Split-Path -Parent $backupFile) -Force | Out-Null
            Copy-Item -LiteralPath $target -Destination $backupFile
            $script:backupCreated = $true
        }
        New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
        Copy-Item -LiteralPath $source -Destination $target -Force
    }
    if ($installLoader) { Copy-Payload 'dinput.dll' }
    foreach($name in @('plugins\bp-lua.asi','plugins\bp-lua-sandbox.exe','plugins\sandbox_ui.lua')) { Copy-Payload $name }
    Copy-Payload 'plugins\bp-lua\bp-lua.ini' $true
    foreach($name in @('plugins\bp-lua\lib','plugins\bp-lua\examples')) {
        $folder = Join-Path $root $name
        Get-ChildItem -LiteralPath $folder -Recurse -File -Filter '*.lua' | ForEach-Object { Copy-Payload $_.FullName.Substring($root.Length+1) }
    }
    New-Item -ItemType Directory -Path (Join-Path $game 'plugins\bp-lua\mods') -Force | Out-Null
    Write-Host 'BP-LUA установлен. Запустите XENUS.EXE. Моды и сохранения не удалены.' -ForegroundColor Green
    if ($backupCreated) { Write-Host ('Резервная копия: ' + $backup) }
    if (-not $NonInteractive) { [void](Read-Host 'Enter — закрыть') }
} catch { Write-Error $_.Exception.Message; exit 1 }
