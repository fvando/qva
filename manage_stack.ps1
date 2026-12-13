# Daily stack management script — Question Vision Assistant (qva)
#
# Sobe/para a stack do qva: o Ollama partilhado (ott-ollama, definido no
# projeto d:\ott\back) e depois o backend qva-backend (este projeto).
param (
    [Parameter(Mandatory = $true)]
    [ValidateSet("up", "down")]
    [string]$Action
)

$BackDir = "d:\ott\back"
$OllamaComposeFile = Join-Path $BackDir "docker-compose.ott-ollama.yml"
$QvaComposeFile = Join-Path $PSScriptRoot "docker-compose.yml"

function Wait-ForComposeService {
    param (
        [Parameter(Mandatory = $true)]
        [string]$ComposeFile,

        [Parameter(Mandatory = $true)]
        [string]$ServiceName,

        [ValidateSet("running", "healthy")]
        [string]$ExpectedState = "healthy",

        [int]$TimeoutSeconds = 300
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    Write-Host "Aguardando $ServiceName em $ComposeFile ficar $ExpectedState..." -ForegroundColor Yellow

    while ((Get-Date) -lt $deadline) {
        $containerId = docker compose -f $ComposeFile ps -q $ServiceName 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $containerId) {
            Start-Sleep -Seconds 2
            continue
        }

        $status = docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' $containerId 2>$null
        if ($LASTEXITCODE -eq 0 -and $status) {
            $status = $status.Trim()
            if ($ExpectedState -eq "healthy" -and $status -eq "healthy") {
                Write-Host "OK: $ServiceName esta healthy." -ForegroundColor Green
                return
            }

            if ($ExpectedState -eq "running" -and $status -eq "running") {
                Write-Host "OK: $ServiceName esta running." -ForegroundColor Green
                return
            }
        }

        Start-Sleep -Seconds 2
    }

    throw "Timeout a aguardar $ServiceName em $ComposeFile ficar $ExpectedState."
}

function Ensure-DockerNetwork {
    param ([Parameter(Mandatory = $true)][string]$Name)

    if (-not (docker network ls --filter name=$Name -q)) {
        Write-Host "Criando rede $Name..." -ForegroundColor Green
        docker network create $Name | Out-Null
    }
}

function Start-ComposeFile {
    param ([Parameter(Mandatory = $true)][string]$ComposeFile)

    Write-Host "Starting $ComposeFile..." -ForegroundColor Green
    docker compose -f $ComposeFile up -d --remove-orphans
}

function Stop-ComposeFile {
    param ([Parameter(Mandatory = $true)][string]$ComposeFile)

    Write-Host "Stopping $ComposeFile..." -ForegroundColor Yellow
    docker compose -f $ComposeFile down --remove-orphans 2>$null | Out-Null
}

# Plano de arranque: primeiro o Ollama partilhado (projeto back), depois o
# backend qva, que depende dele (LLM_BASE_URL=http://host.docker.internal:11434).
$composePlan = @(
    @{
        File = $OllamaComposeFile
        Wait = @(
            @{ Service = "ollama"; State = "healthy"; Timeout = 120 }
        )
    },
    @{
        File = $QvaComposeFile
        Wait = @(
            @{ Service = "qva"; State = "healthy"; Timeout = 60 }
        )
    }
)

if ($Action -eq "up") {
    Write-Host "Verificando redes..." -ForegroundColor Cyan
    Ensure-DockerNetwork -Name "api_network"

    foreach ($phase in $composePlan) {
        $file = $phase.File
        Start-ComposeFile -ComposeFile $file

        foreach ($waitSpec in $phase.Wait) {
            Wait-ForComposeService `
                -ComposeFile $file `
                -ServiceName $waitSpec.Service `
                -ExpectedState $waitSpec.State `
                -TimeoutSeconds $waitSpec.Timeout
        }
    }

    Write-Host "Stack do qva no ar." -ForegroundColor Green
}
else {
    Write-Host "Parando stack do qva..." -ForegroundColor Cyan

    for ($i = $composePlan.Count - 1; $i -ge 0; $i--) {
        Stop-ComposeFile -ComposeFile $composePlan[$i].File
    }

    Write-Host "Stack do qva parada." -ForegroundColor Green
}
