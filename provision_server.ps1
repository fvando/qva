<#
    provision_server.ps1 - Prepara uma maquina Windows nova para servir de
    "servidor local" do qva: instala Docker Desktop, autentica o GitHub CLI,
    clona o repositorio e sobe a stack (qva + ollama + tunnel).

    Pensado para a maquina B: fica na MESMA rede Wi-Fi da camera, separada
    do portatil usado para a prova. Nao corre nada relacionado com a prova
    em si - so o backend, o LLM e o tunel.

    Pre-requisitos que o script NAO resolve sozinho:
      - O ficheiro .env (chaves/URLs sensiveis) nao esta no git. Se existir
        ao lado deste instalador (por exemplo no pendrive qva-setup), o script
        copia-o para o clone sem substituir um .env que ja exista.
      - Se Web Push estiver configurado, a chave privada certs\webpush-private.pem
        deve estar ao lado deste instalador; o script copia-a para o volume do
        container depois de subir a stack.
      - Autenticacao GitHub via "gh auth login" e interativa (abre o
        browser) - corre uma vez; fica guardada para os clones seguintes.

    Uso:
      .\provision_server.ps1
    .\provision_server.ps1 -InstallDir "D:\ott\qva" -RepoBranch "feature/web-push-smartwatch" -SkipDockerInstall
#>

param(
    [string]$RepoOwnerSlash = "fvando/qva",
    [string]$RepoBranch = "feature/web-push-smartwatch",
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
    Write-Host "A pasta '$InstallDir' ja existe - a atualizar para a branch '$RepoBranch'."
    Push-Location $InstallDir
    try {
        git fetch origin $RepoBranch
        if ($LASTEXITCODE -ne 0) {
            throw "Nao foi possivel buscar a branch '$RepoBranch' do remoto origin."
        }
        $localBranch = git show-ref --verify --quiet "refs/heads/$RepoBranch"
        if ($LASTEXITCODE -eq 0) {
            git checkout $RepoBranch
        } else {
            git checkout -b $RepoBranch --track "origin/$RepoBranch"
        }
        if ($LASTEXITCODE -ne 0) {
            throw "Nao foi possivel ativar a branch '$RepoBranch' em '$InstallDir'."
        }
        git pull --ff-only origin $RepoBranch
        if ($LASTEXITCODE -ne 0) {
            throw "A branch local '$RepoBranch' divergiu do remoto; pull --ff-only foi interrompido sem sobrescrever alteracoes."
        }
    } finally {
        Pop-Location
    }
} else {
    Write-Host "A clonar $RepoOwnerSlash e a ativar a branch '$RepoBranch' em '$InstallDir'..."
    gh repo clone $RepoOwnerSlash $InstallDir
    if ($LASTEXITCODE -ne 0) {
        throw "gh repo clone falhou (exit code $LASTEXITCODE). Confirma que 'gh auth status' mostra sessao ativa e que 'gh auth setup-git' ja foi corrido, depois tenta de novo."
    }
    Push-Location $InstallDir
    try {
        git fetch origin $RepoBranch
        if ($LASTEXITCODE -ne 0) {
            throw "Nao foi possivel buscar a branch '$RepoBranch' do remoto origin."
        }
        git checkout -b $RepoBranch --track "origin/$RepoBranch"
        if ($LASTEXITCODE -ne 0) {
            throw "Nao foi possivel ativar a branch '$RepoBranch' recem-clonada."
        }
    } finally {
        Pop-Location
    }
}

if (-not (Test-Path (Join-Path $InstallDir "manage_stack.ps1"))) {
    throw "Clone aparenta ter falhado: '$InstallDir\manage_stack.ps1' nao existe. Apaga a pasta '$InstallDir' e corre o script novamente."
}

# O pacote release ao lado do instalador torna o setup do pendrive
# autocontido: aplica a implementacao Web Push mesmo que o clone remoto ainda
# nao tenha recebido esta branch.
$releaseDir = Join-Path $PSScriptRoot "release"
if (Test-Path -LiteralPath $releaseDir -PathType Container) {
    Write-Step "Aplicar ficheiros Web Push incluidos no pendrive"
    $installRoot = [System.IO.Path]::GetFullPath($InstallDir).TrimEnd([char]'\') + '\'
    $releaseFiles = @(Get-ChildItem -LiteralPath $releaseDir -File -Recurse)
    if ($releaseFiles.Count -eq 0) {
        throw "A pasta release existe mas nao contem ficheiros: '$releaseDir'."
    }
    foreach ($file in $releaseFiles) {
        $relativePath = $file.FullName.Substring($releaseDir.TrimEnd([char]'\').Length).TrimStart([char[]]@('\', '/'))
        $targetPath = [System.IO.Path]::GetFullPath((Join-Path $InstallDir $relativePath))
        if (-not $targetPath.StartsWith($installRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Ficheiro release fora da pasta de instalacao: '$relativePath'."
        }
        $targetDir = Split-Path -Parent $targetPath
        New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
        Copy-Item -LiteralPath $file.FullName -Destination $targetPath -Force
    }
    Write-Host "$($releaseFiles.Count) ficheiros Web Push aplicados ao clone." -ForegroundColor Green
}

# -- 5. .env -----------------------------------------------------------
Write-Step "Ficheiro .env"

$envPath = Join-Path $InstallDir ".env"
$envExamplePath = Join-Path $InstallDir ".env.example"

if (Test-Path $envPath) {
    Write-Host ".env ja existe em '$InstallDir' - nada a fazer aqui."
} elseif (Test-Path (Join-Path $PSScriptRoot ".env")) {
    Write-Host "A copiar .env do pacote de setup para '$InstallDir' (sem mostrar valores)."
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot ".env") -Destination $envPath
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

# Se ja havia .env no servidor B, preserva todas as configuracoes locais e
# sincroniza apenas as tres variaveis Web Push do pacote do pendrive.
$setupEnvPath = Join-Path $PSScriptRoot ".env"
if ((Test-Path -LiteralPath $setupEnvPath -PathType Leaf) -and (Test-Path -LiteralPath $envPath -PathType Leaf)) {
    $setupPushLines = @(Get-Content -LiteralPath $setupEnvPath | Where-Object { $_ -match '^WEBPUSH_VAPID_(PUBLIC_KEY|PRIVATE_KEY|SUBJECT)=' })
    if ($setupPushLines.Count -gt 0) {
        $envLines = [System.Collections.Generic.List[string]]::new()
        [System.IO.File]::ReadAllLines($envPath) | ForEach-Object { $envLines.Add($_) }
        foreach ($pushLine in $setupPushLines) {
            $pushName = $pushLine.Split('=', 2)[0]
            $matched = $false
            for ($i = 0; $i -lt $envLines.Count; $i++) {
                if ($envLines[$i].StartsWith($pushName + '=', [System.StringComparison]::Ordinal)) {
                    $envLines[$i] = $pushLine
                    $matched = $true
                }
            }
            if (-not $matched) { $envLines.Add($pushLine) }
        }
        [System.IO.File]::WriteAllLines($envPath, $envLines, [System.Text.UTF8Encoding]::new($false))
        Write-Host "Configuracao Web Push sincronizada do pendrive; restantes valores de .env preservados."
    }
}

$webPushConfigured = [bool](Select-String -Path $envPath -Pattern '^WEBPUSH_VAPID_PUBLIC_KEY=.+$' -Quiet) -and `
    [bool](Select-String -Path $envPath -Pattern '^WEBPUSH_VAPID_PRIVATE_KEY=.+$' -Quiet)
$stagedVapidKey = Join-Path $PSScriptRoot "certs\webpush-private.pem"
$projectVapidKey = Join-Path $InstallDir "certs\webpush-private.pem"

if ($webPushConfigured -and -not (Test-Path -LiteralPath $stagedVapidKey -PathType Leaf) -and (Test-Path -LiteralPath $projectVapidKey -PathType Leaf)) {
    $stagedVapidKey = $projectVapidKey
}
if ($webPushConfigured -and -not (Test-Path -LiteralPath $stagedVapidKey -PathType Leaf)) {
    throw "Web Push esta configurado, mas certs\webpush-private.pem nao existe junto do instalador nem em '$InstallDir\certs'."
}

# -- 6. Subir a stack -----------------------------------------------------
Write-Step "A subir a stack (qva + ollama + tunnel)"

Push-Location $InstallDir
try {
    & .\manage_stack.ps1 -Action up
} finally {
    Pop-Location
}

# O compose usa um volume nomeado em /app/certs; copiar para a pasta do clone
# nao chega ao container. docker cp escreve no volume montado e persiste apos
# reinicios/recriacao do container.
if ($webPushConfigured) {
    Write-Step "Instalar chave privada Web Push no volume Docker"
    docker cp $stagedVapidKey "qva-backend:/app/certs/webpush-private.pem"
    if ($LASTEXITCODE -ne 0) {
        throw "Nao foi possivel copiar a chave Web Push para o container qva-backend."
    }
    docker exec qva-backend python -c "from pathlib import Path; assert Path('/app/certs/webpush-private.pem').is_file()"
    if ($LASTEXITCODE -ne 0) {
        throw "A chave Web Push nao ficou disponivel no volume do container."
    }
    Write-Host "Chave Web Push instalada no volume Docker (conteudo oculto)." -ForegroundColor Green
}

Write-Step "Concluido"
Write-Host "Stack a correr em '$InstallDir'. Usa '.\manage_stack.ps1 -Action status' para verificar depois."
