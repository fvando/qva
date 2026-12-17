<#
    provision_server.ps1 - Prepara uma maquina Windows nova para servir de
    "servidor local" do qva: instala Docker Desktop, autentica o GitHub CLI,
    clona o repositorio e sobe a stack (qva + ollama + tunnel).

    Pensado para a maquina B: fica na MESMA rede Wi-Fi da camera, separada
    do portatil usado para a prova. Nao corre nada relacionado com a prova
    em si - so o backend, o LLM e o tunel.

    Pre-requisitos que o script NAO resolve sozinho:
      - O ficheiro .env (chaves/URLs sensiveis) nao esta no git. Depois do
        clone, copia o teu .env para a pasta do projeto antes de correr
        manage_stack.ps1 -Action up.
      - Autenticacao GitHub via "gh auth login" e interativa (abre o
        browser) - corre uma vez; fica guardada para os clones seguintes.

    Uso:
      .\provision_server.ps1
      .\provision_server.ps1 -InstallDir "D:\ott\qva" -SkipDockerInstall
#>

param(
    [string]$RepoOwnerSlash = "fvando/qva",
    [string]$InstallDir = (Join-Path $env:USERPROFILE "qva"),
    [switch]$SkipDockerInstall
)

$ErrorActionPreference = "Stop"

function Write-Step($msg) {
    Write-Host ""
    Write-Host "== $msg ==" -ForegroundColor Cyan
}

function Test-CommandExists($name) {
    return [bool](Get-Command $name -ErrorAction SilentlyContinue)
}

# -- 1. WSL2 (pre-requisito do Docker Desktop no Windows) ---------------
Write-Step "WSL2"

if ($SkipDockerInstall) {
    Write-Host "A saltar verificacao do WSL2 (-SkipDockerInstall)."
} else {
    $wslFeature = Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Windows-Subsystem-Linux -ErrorAction SilentlyContinue
    $vmPlatformFeature = Get-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -ErrorAction SilentlyContinue

    $wslEnabled = $wslFeature -and $wslFeature.State -eq "Enabled"
    $vmPlatformEnabled = $vmPlatformFeature -and $vmPlatformFeature.State -eq "Enabled"

    if ($wslEnabled -and $vmPlatformEnabled -and (Test-CommandExists "wsl")) {
        Write-Host "WSL2 ja esta instalado e ativo."
    } else {
        Write-Host "WSL2 nao esta totalmente instalado/ativo - a instalar agora (wsl --install)..." -ForegroundColor Yellow
        wsl --install --no-distribution
        Write-Host ""
        Write-Host "ATENCAO: o WSL2 foi instalado/ativado agora. O Windows precisa REINICIAR antes de o Docker Desktop conseguir usa-lo." -ForegroundColor Yellow
        Write-Host "Reinicia a maquina e corre este script novamente (provision_server.bat) para continuar a partir daqui." -ForegroundColor Yellow
        exit 0
    }
}

# -- 2. Docker Desktop --------------------------------------------------
Write-Step "Docker Desktop"

if ($SkipDockerInstall) {
    Write-Host "A saltar instalacao do Docker (-SkipDockerInstall)."
} elseif (Test-CommandExists "docker") {
    Write-Host "Docker ja esta instalado."
} else {
    if (-not (Test-CommandExists "winget")) {
        throw "winget nao encontrado. Instala o Docker Desktop manualmente a partir de https://www.docker.com/products/docker-desktop/ e corre este script novamente com -SkipDockerInstall."
    }
    Write-Host "A instalar Docker Desktop via winget (pode pedir reinicio)..."
    winget install --id Docker.DockerDesktop -e --accept-source-agreements --accept-package-agreements
    Write-Host "Docker Desktop instalado. Pode ser necessario reiniciar a maquina e correr este script de novo antes de continuar (Docker precisa de arrancar manualmente na primeira vez)." -ForegroundColor Yellow
}

# Garante que o Docker Desktop esta a correr e o daemon responde.
Write-Step "A verificar se o Docker esta a correr"
$dockerReady = $false
for ($i = 0; $i -lt 30; $i++) {
    try {
        docker info *> $null
        $dockerReady = $true
        break
    } catch {
        if ($i -eq 0) {
            Write-Host "Docker ainda nao respondeu - a tentar abrir o Docker Desktop..."
            $dockerExe = "C:\Program Files\Docker\Docker\Docker Desktop.exe"
            if (Test-Path $dockerExe) {
                Start-Process $dockerExe
            }
        }
        Start-Sleep -Seconds 5
    }
}
if (-not $dockerReady) {
    throw "Docker nao ficou pronto a tempo. Abre o Docker Desktop manualmente, espera ele arrancar, e corre este script novamente."
}
Write-Host "Docker operacional."

# -- 3. GitHub CLI + autenticacao ---------------------------------------
Write-Step "GitHub CLI"

if (-not (Test-CommandExists "gh")) {
    if (-not (Test-CommandExists "winget")) {
        throw "winget nao encontrado para instalar o GitHub CLI. Instala manualmente a partir de https://cli.github.com/ e corre o script de novo."
    }
    Write-Host "A instalar GitHub CLI via winget..."
    winget install --id GitHub.cli -e --accept-source-agreements --accept-package-agreements
    # Recarrega PATH desta sessao para ja encontrar o 'gh' recem-instalado.
    $env:PATH = [System.Environment]::GetEnvironmentVariable("PATH", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("PATH", "User")
}

$ghStatus = gh auth status 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "GitHub CLI nao esta autenticado - vai abrir o browser para login (segue as instrucoes no terminal)." -ForegroundColor Yellow
    gh auth login
} else {
    Write-Host "GitHub CLI ja autenticado."
}

# -- 4. Clone do repositorio ----------------------------------------------
Write-Step "Clonar repositorio"

if (Test-Path (Join-Path $InstallDir ".git")) {
    Write-Host "A pasta '$InstallDir' ja existe - a atualizar com git pull em vez de clonar."
    Push-Location $InstallDir
    try {
        git pull
        if ($LASTEXITCODE -ne 0) {
            throw "git pull falhou (exit code $LASTEXITCODE) em '$InstallDir'."
        }
    } finally {
        Pop-Location
    }
} else {
    Write-Host "A clonar $RepoOwnerSlash para '$InstallDir'..."
    gh repo clone $RepoOwnerSlash $InstallDir
    if ($LASTEXITCODE -ne 0) {
        throw "gh repo clone falhou (exit code $LASTEXITCODE). Confirma que 'gh auth status' mostra sessao ativa e que 'gh auth setup-git' ja foi corrido, depois tenta de novo."
    }
}

if (-not (Test-Path (Join-Path $InstallDir "manage_stack.ps1"))) {
    throw "Clone aparenta ter falhado: '$InstallDir\manage_stack.ps1' nao existe. Apaga a pasta '$InstallDir' e corre o script novamente."
}

# -- 5. .env -----------------------------------------------------------
Write-Step "Ficheiro .env"

$envPath = Join-Path $InstallDir ".env"
$envExamplePath = Join-Path $InstallDir ".env.example"

if (Test-Path $envPath) {
    Write-Host ".env ja existe em '$InstallDir' - nada a fazer aqui."
} else {
    Write-Host "ATENCAO: nao existe .env em '$InstallDir'." -ForegroundColor Yellow
    Write-Host "O .env tem segredos (API keys, URL da camera) e nao esta no git por seguranca." -ForegroundColor Yellow
    if (Test-Path $envExamplePath) {
        Write-Host "Copia o teu .env real para essa pasta (ou ajusta uma copia de .env.example) antes de subir a stack."
    }
    Write-Host "Depois de colocares o .env, corre:"
    Write-Host "  cd `"$InstallDir`""
    Write-Host "  .\manage_stack.ps1 -Action up"
    Write-Host ""
    Write-Host "A parar aqui - este script nao sobe a stack sem .env." -ForegroundColor Yellow
    exit 0
}

# -- 6. Subir a stack -----------------------------------------------------
Write-Step "A subir a stack (qva + ollama + tunnel)"

Push-Location $InstallDir
try {
    & .\manage_stack.ps1 -Action up
} finally {
    Pop-Location
}

Write-Step "Concluido"
Write-Host "Stack a correr em '$InstallDir'. Usa '.\manage_stack.ps1 -Action status' para verificar depois."
