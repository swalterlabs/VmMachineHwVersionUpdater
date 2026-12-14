# This script is used to publish the App for different runtimes.
# It uses the configuration from publish.json to determine target framework, runtimes, and projects.

# Get the repository root (parent of the 'scripts' directory)
$repoRoot = Split-Path -Parent $PSScriptRoot

# Load the certificate for signing (if available)
$cert = Get-ChildItem Cert:\CurrentUser\My -ErrorAction SilentlyContinue | Where-Object {
    # Matcht auf den Namen (egal ob mit oder ohne Leerzeichen beim "CN =")
    $_.Subject -match "CN\s*=\s*SWalter Labs" -and
    # Stellt sicher, dass das Zertifikat überhaupt zum Signieren verwendet werden KANN (Private Key vorhanden)
    $_.HasPrivateKey -eq $true
} | Select-Object -First 1

# Load configuration from publish.json
$configPath = Join-Path $PSScriptRoot "publish.json"
if (!(Test-Path $configPath)) {
    Write-Error "Could not find configuration at $configPath"
    exit 1
}
$config = Get-Content $configPath | ConvertFrom-Json
$appsDirectory = "C:\Apps"

# Move to repo root for dotnet commands
Push-Location $repoRoot

Write-Output "Starting build process in $repoRoot..."
dotnet clean
dotnet restore
dotnet build

foreach ($publishItem in $config.profiles) {
    $project = $publishItem.project
    $runtimes = $publishItem.runtimes
    $targetFramework = $publishItem.targetFramework
    $selfContained = if ($publishItem.selfContained) { "--self-contained" } else { "--no-self-contained" }

    # Project path is relative to repo root: src/ProjectName/ProjectName.csproj
    $projectPath = [System.IO.Path]::Combine("src", $project, "$project.csproj")
    
    $outputBase = "$appsDirectory\$project"

    foreach ($runtime in $runtimes) {
        $outputPath = "$outputBase\$runtime"
        Write-Output "Publishing $project for $runtime..."
        if (Test-Path $outputPath) {
            Remove-Item -Path $outputPath -Recurse -Force
        }

        dotnet publish $projectPath -c Release -o $outputPath -r $runtime -f $targetFramework $selfContained -p:DebugType=none
        Get-ChildItem $outputPath -Filter *.pdb | Remove-Item -Force

        if ($cert) {
            Write-Output "Signing binaries in $outputPath..."
            Get-ChildItem $outputPath -Include *.exe, *.dll -Recurse | ForEach-Object {
                $signature = Set-AuthenticodeSignature -FilePath $_.FullName -Certificate $cert -HashAlgorithm SHA256 -ErrorAction Stop
                if ($signature.Status -ne "Valid") {
                    throw "Failed to sign $($_.FullName): $($signature.StatusMessage)"
                }
            }
        }
        else {
            Write-Warning "No matching code-signing certificate found. Binaries will not be signed."
        }
    }

    if ($publishItem.withAppLauncher) {
        # Copy AppLauncher and rename it to the app name
        $appLauncherSource = "$appsDirectory\AppLauncher\win-x64\AppLauncher.exe"
        $appLauncherTarget = "$appsDirectory\$project\$project.exe"

        if (Test-Path $appLauncherSource) {
            Write-Output "Copying AppLauncher to $appLauncherTarget..."
            if (!(Test-Path "$appsDirectory\$project")) {
                New-Item -ItemType Directory -Path "$appsDirectory\$project" -Force
            }
            Copy-Item -Path $appLauncherSource -Destination $appLauncherTarget -Force

            if ($cert) {
                Write-Output "Signing AppLauncher at $appLauncherTarget..."
                $signature = Set-AuthenticodeSignature -FilePath $appLauncherTarget -Certificate $cert -HashAlgorithm SHA256 -ErrorAction Stop
                if ($signature.Status -ne "Valid") {
                    throw "Failed to sign $appLauncherTarget`: $($signature.StatusMessage)"
                }
            }
            Write-Output "Launcher ready: $appLauncherTarget"
        }
        else {
            Write-Warning "AppLauncher not found at $appLauncherSource"
        }
    }
}

# Return to original location
Pop-Location
Set-Location $PSScriptRoot
