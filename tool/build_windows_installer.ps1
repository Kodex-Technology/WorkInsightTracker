[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Find-Application([string] $Name) {
    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($command) { return $command.Source }
    return $null
}

function Invoke-Checked([string] $Executable, [string[]] $Arguments, [string] $Step) {
    Write-Output "`n== $Step =="
    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Step failed (exit $LASTEXITCODE). See the output above."
    }
}

function Find-CrtDirectory {
    $roots = @()
    if ($env:VCToolsRedistDir) { $roots += $env:VCToolsRedistDir }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path -LiteralPath $vswhere) {
        $installation = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if ($LASTEXITCODE -eq 0 -and $installation) {
            $redist = Join-Path ($installation | Select-Object -First 1) 'VC\Redist\MSVC'
            if (Test-Path -LiteralPath $redist) {
                $roots += Get-ChildItem -LiteralPath $redist -Directory |
                    Where-Object { $_.Name -match '^\d+(?:\.\d+){1,3}$' } |
                    Sort-Object { [version]$_.Name } -Descending | Select-Object -ExpandProperty FullName
            }
        }
    }
    foreach ($root in $roots) {
        $x64 = Join-Path $root 'x64'
        if (-not (Test-Path -LiteralPath $x64)) { continue }
        foreach ($candidate in Get-ChildItem -LiteralPath $x64 -Directory -Filter 'Microsoft.VC*.CRT') {
            $complete = $true
            foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
                if (-not (Test-Path -LiteralPath (Join-Path $candidate.FullName $dll) -PathType Leaf)) {
                    $complete = $false
                }
            }
            if ($complete) { return $candidate.FullName }
        }
    }
    return $null
}

function Invoke-WindowsInstallerBuild {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw 'Windows installers can only be built on Windows. Run make create-exe on a Windows PC.'
    }
    $repo = Split-Path -Parent $PSScriptRoot
    Push-Location $repo
    try {
        Write-Output 'Checking Windows installer prerequisites...'
        $missing = New-Object 'System.Collections.Generic.List[string]'
        if (-not (Find-Application 'git')) {
            $missing.Add('Git is missing from PATH. Run choco install git, then reopen the terminal.')
        }
        $pin = $null
        if (Test-Path -LiteralPath '.fvmrc' -PathType Leaf) {
            $pin = (Get-Content -LiteralPath '.fvmrc' -Raw | ConvertFrom-Json).flutter
        }
        $flutter = $null
        if ($pin) { $flutter = Find-Application 'fvm' }
        $flutterPrefix = @()
        if ($flutter) {
            $flutterPrefix = @('flutter')
        } else {
            $flutter = Find-Application 'flutter'
        }
        if (-not $flutter) {
            $missing.Add('Flutter is missing from PATH. Install Flutter and Git, or install FVM with a project .fvmrc and run fvm install.')
        }

        $python = Find-Application 'py'
        $pythonPrefix = @('-3')
        if (-not $python) {
            $python = Find-Application 'python3'
            $pythonPrefix = @()
        }
        if (-not $python) { $python = Find-Application 'python' }
        if ($python) {
            $pythonVersion = & $python @pythonPrefix --version 2>&1
            if ($LASTEXITCODE -ne 0 -or "$pythonVersion" -notmatch '^Python 3\.(\d+)\.' -or [int]$Matches[1] -lt 10) {
                $missing.Add('Python 3.10+ is required for the release validator. Install Python 3 (choco install python) and reopen the terminal.')
            }
        } else {
            $missing.Add('Python 3 is missing. Run choco install python, then reopen the terminal.')
        }

        $iscc = Find-Application 'ISCC.exe'
        foreach ($base in @(${env:ProgramFiles(x86)}, $env:ProgramFiles, $env:LOCALAPPDATA)) {
            if ($iscc -or -not $base) { continue }
            foreach ($relative in @('Inno Setup 6\ISCC.exe', 'Programs\Inno Setup 6\ISCC.exe')) {
                $candidate = Join-Path $base $relative
                if (Test-Path -LiteralPath $candidate -PathType Leaf) { $iscc = $candidate; break }
            }
        }
        if (-not $iscc) {
            $missing.Add('Inno Setup 6 is missing. Run choco install innosetup, or install Inno Setup 6 from jrsoftware.org.')
        } else {
            $previousErrorActionPreference = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $compilerInfo = (& $iscc '/?' 2>&1 | ForEach-Object { "$_" }) -join "`n"
            } finally {
                $ErrorActionPreference = $previousErrorActionPreference
            }
            if ($compilerInfo -notmatch '(?m)^Inno Setup 6 Command-Line Compiler$') {
                $missing.Add('ISCC.exe must be from Inno Setup 6. Install it with choco install innosetup.')
            }
        }

        if ($flutter) {
            try {
                $versionArguments = $flutterPrefix + @('--version', '--machine')
                $versionOutput = & $flutter @versionArguments
                if ($LASTEXITCODE -ne 0) { throw 'Flutter could not start. If using FVM, run fvm install first.' }
                $sdk = ($versionOutput -join "`n") | ConvertFrom-Json
                if ($pin -and $sdk.frameworkVersion -ne $pin) {
                    throw "Flutter $pin is required by .fvmrc; found $($sdk.frameworkVersion). Use fvm install, or select the pinned global SDK."
                }
                Write-Output "Using Flutter $($sdk.frameworkVersion) via $flutter."
                $doctorArguments = $flutterPrefix + @('doctor', '-v')
                $doctor = (& $flutter @doctorArguments 2>&1 | ForEach-Object { "$_" }) -join "`n"
                Write-Output $doctor
                $doctor = $doctor -replace '\x1B\[[0-?]*[ -/]*[@-~]', ''
                if ($doctor -notmatch '(?m)^\s*\[[^\r\n]+\]\s+Visual Studio\s+-\s+develop Windows apps') {
                    throw 'Visual Studio C++ toolchain is not ready. Install Visual Studio 2022 Desktop development with C++, ATL x86/x64, and Windows SDK; rerun flutter doctor -v. Android/browser warnings are not blockers.'
                }
            } catch {
                $missing.Add($_.Exception.Message)
            }
        }
        $crt = Find-CrtDirectory
        if (-not $crt) {
            $missing.Add('The x64 MSVC redistributable CRT directory is missing. Modify/repair Visual Studio 2022 Desktop development with C++ (MSVC v143 x64/x86 build tools). App-local CRT files are required; do not copy DLLs from System32.')
        }
        if ($missing.Count -gt 0) {
            foreach ($message in $missing) { Write-Output "MISSING: $message" }
            throw 'Prerequisite checks failed. Install the items above and retry make create-exe.'
        }

        Invoke-Checked -Executable $python -Arguments ($pythonPrefix + @('tool/validate_release_config.py', '.env.production')) -Step 'Validate production configuration'

        $versionLine = Select-String -LiteralPath 'pubspec.yaml' -Pattern '^version:\s*(\S+)\s*$' | Select-Object -First 1
        if (-not $versionLine) { throw 'pubspec.yaml has no version field.' }
        $version = $versionLine.Matches[0].Groups[1].Value
        if ($version -notmatch '^(\d+)\.(\d+)\.(\d+)(?:-[0-9A-Za-z.-]+)?(?:\+(\d+))?$') {
            throw "Unsupported pubspec.yaml version: $version"
        }
        $buildNumber = 0
        if ($Matches[4]) { $buildNumber = [int]$Matches[4] }
        $parts = @([int]$Matches[1], [int]$Matches[2], [int]$Matches[3], $buildNumber)
        foreach ($part in $parts) {
            if ($part -gt 65535) { throw 'Windows version components must not exceed 65535.' }
        }
        $versionInfo = $parts -join '.'
        Invoke-Checked -Executable $python -Arguments ($pythonPrefix + @('tool/version.py', 'check-windows')) -Step 'Check Windows release version'
        Write-Output "Packaging WorkInsight Tracker $version with Flutter $($sdk.frameworkVersion)."

        Invoke-Checked -Executable $flutter -Arguments ($flutterPrefix + @('pub', 'get')) -Step 'Resolve Flutter dependencies'
        Invoke-Checked -Executable $flutter -Arguments ($flutterPrefix + @('build', 'windows', '--release', '--dart-define-from-file=.env.production')) -Step 'Build Windows release'

        $release = Join-Path $repo 'build\windows\x64\runner\Release'
        if (-not (Test-Path -LiteralPath $release -PathType Container)) {
            throw "Flutter did not create the x64 Release directory: $release"
        }
        Copy-Item -LiteralPath (Join-Path $repo '.env.production') -Destination (Join-Path $release '.env.production') -Force
        Copy-Item -Path (Join-Path $crt '*.dll') -Destination $release -Force
        foreach ($file in @('witrack.exe', 'flutter_windows.dll', 'data\app.so', 'data\icudtl.dat', '.env.production', 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
            if (-not (Test-Path -LiteralPath (Join-Path $release $file) -PathType Leaf)) {
                throw "Release verification failed: $file is missing from $release"
            }
        }
        $exeVersion = (Get-Item -LiteralPath (Join-Path $release 'witrack.exe')).VersionInfo
        $expectedParts = @($parts[0], $parts[1], $parts[2], $parts[3])
        $actualParts = @(
            $exeVersion.FileMajorPart, $exeVersion.FileMinorPart,
            $exeVersion.FileBuildPart, $exeVersion.FilePrivatePart
        )
        if (($actualParts -join '.') -ne ($expectedParts -join '.')) {
            throw "Windows executable version mismatch: expected $($expectedParts -join '.'), found $($actualParts -join '.')."
        }
        Write-Output 'Release files verified; x64 VC++ CRT bundled app-locally.'

        $dist = Join-Path $repo 'dist'
        New-Item -ItemType Directory -Path $dist -Force | Out-Null
        $installer = Join-Path $dist "WorkInsightTracker-Setup-$version.exe"
        $latest = Join-Path $dist 'WorkInsightTracker-Setup.exe'
        foreach ($oldOutput in @($installer, $latest)) {
            if (Test-Path -LiteralPath $oldOutput) { Remove-Item -LiteralPath $oldOutput -Force }
        }
        $compilerArguments = @(
            "/DAppVersion=$version", "/DAppVersionInfo=$versionInfo", "/DReleaseDir=$release",
            "/DRepoRoot=$repo", "/DInstallerOutputDir=$dist", 'windows\installer\workinsight.iss'
        )
        Invoke-Checked -Executable $iscc -Arguments $compilerArguments -Step 'Compile Inno Setup installer'
        if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
            throw "ISCC completed but did not produce $installer"
        }
        Copy-Item -LiteralPath $installer -Destination $latest -Force
        Invoke-Checked -Executable $python -Arguments ($pythonPrefix + @('tool/version.py', 'release', 'window', '--file', $installer)) -Step 'Record Windows release'
        Write-Output "`nInstaller: $installer`nCopy:      $latest"
        Write-Output 'Unsigned installer: SmartScreen may show Windows protected your PC. Use More info > Run anyway only for a trusted build.'
    } finally {
        Pop-Location
    }
}

try {
    Invoke-WindowsInstallerBuild
} catch {
    Write-Output "Windows installer failed: $($_.Exception.Message)"
    exit 1
}