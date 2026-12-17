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

foreach ($publishItem in $config.profiles) {
    if ($publishItem.withAppLauncher -and $publishItem.appLauncherSignerThumbprint -notmatch '\A[0-9A-Fa-f]{40}\z') {
        throw "Profile '$($publishItem.project)' must define a trusted 40-character appLauncherSignerThumbprint before publishing."
    }
}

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
        $appLauncherSource = "$appsDirectory\AppLauncher\win-x64\AppLauncher.exe"
        $appLauncherTarget = "$appsDirectory\$project\$project.exe"

        if (!(Test-Path -LiteralPath $appLauncherSource -PathType Leaf)) {
            throw "AppLauncher not found at $appLauncherSource."
        }

        Write-Output "Verifying and copying AppLauncher to $appLauncherTarget..."
        if (!(Test-Path "$appsDirectory\$project")) {
            New-Item -ItemType Directory -Path "$appsDirectory\$project" -Force
        }

        $appLauncherTemp = "$appLauncherTarget.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            Copy-Item -LiteralPath $appLauncherSource -Destination $appLauncherTemp -ErrorAction Stop
            $launcherSignature = Get-AuthenticodeSignature -LiteralPath $appLauncherTemp
            if ($launcherSignature.Status -ne "Valid") {
                throw "AppLauncher signature is not valid: $($launcherSignature.StatusMessage)"
            }

            if ($launcherSignature.SignerCertificate.Thumbprint -ine $publishItem.appLauncherSignerThumbprint) {
                throw "AppLauncher signer thumbprint mismatch. Expected $($publishItem.appLauncherSignerThumbprint), got $($launcherSignature.SignerCertificate.Thumbprint)."
            }

            Move-Item -LiteralPath $appLauncherTemp -Destination $appLauncherTarget -Force -ErrorAction Stop
        }
        finally {
            if (Test-Path -LiteralPath $appLauncherTemp) {
                Remove-Item -LiteralPath $appLauncherTemp -Force -ErrorAction Stop
            }
        }

        if ($cert) {
            Write-Output "Signing AppLauncher at $appLauncherTarget..."
            $signature = Set-AuthenticodeSignature -FilePath $appLauncherTarget -Certificate $cert -HashAlgorithm SHA256 -ErrorAction Stop
            if ($signature.Status -ne "Valid") {
                throw "Failed to sign $appLauncherTarget`: $($signature.StatusMessage)"
            }
        }
        Write-Output "Launcher ready: $appLauncherTarget"
    }
}

# Return to original location
Pop-Location
Set-Location $PSScriptRoot
