# Daily stack management script — Question Vision Assistant (qva)
#
# Sobe/para a stack do qva: backend qva-backend, Ollama local (profile
# "ollama") e tunnel cloudflared (profile "tunnel") — tudo definido no
# docker-compose.yml deste projeto. Ollama deixou de ser partilhado com o
# projeto d:\ott\back; cada projeto (qva, pi, ...) tem o seu próprio agora.
param (
    [Parameter(Mandatory = $true)]
    [ValidateSet("up", "down", "status")]
    [string]$Action
)

$QvaComposeFile = Join-Path $PSScriptRoot "docker-compose.yml"
$Profiles = @("ollama", "tunnel")

function Wait-ForComposeService {
    param (
        [Parameter(Mandatory = $true)]
        [string]$ComposeFile,

        [Parameter(Mandatory = $true)]
        [string]$ServiceName,

    [ValidateSet("running", "healthy")]
        [string]$ExpectedState = "healthy",

        [int]$TimeoutSeconds = 300,

        [switch]$WarnOnly
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    Write-Host "Aguardando $ServiceName ficar $ExpectedState..." -ForegroundColor Yellow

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

    $msg = "Timeout a aguardar $ServiceName ficar $ExpectedState."
    if ($WarnOnly) {
        Write-Host "AVISO: $msg Continuando mesmo assim - verifica 'docker logs $ServiceName' se o problema persistir." -ForegroundColor Yellow
        return
    }
    throw $msg
}

function Get-ComposeServiceStatus {
    param (
        [Parameter(Mandatory = $true)][string]$ComposeFile,
        [Parameter(Mandatory = $true)][string]$ServiceName
    )

    $containerId = docker compose -f $ComposeFile ps -q $ServiceName 2>$null
    if (-not $containerId) {
        return "nao encontrado"
    }

    $status = docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' $containerId 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $status) {
        return "desconhecido"
    }

    return $status.Trim()
}

function Get-TunnelUrl {
    param ([Parameter(Mandatory = $true)][string]$ComposeFile)

    $containerId = docker compose -f $ComposeFile ps -q tunnel 2>$null
    if (-not $containerId) {
        return $null
    }

    $logs = docker logs $containerId 2>&1 | Select-String -Pattern "https://[a-z0-9-]+\.trycloudflare\.com" | Select-Object -Last 1
    if ($logs -and ($logs -match "(https://[a-z0-9-]+\.trycloudflare\.com)")) {
        return $Matches[1]
    }

    return $null
}

if ($Action -eq "status") {
    $ollamaStatus = Get-ComposeServiceStatus -ComposeFile $QvaComposeFile -ServiceName "ollama"
    $qvaStatus = Get-ComposeServiceStatus -ComposeFile $QvaComposeFile -ServiceName "qva"
    $tunnelStatus = Get-ComposeServiceStatus -ComposeFile $QvaComposeFile -ServiceName "tunnel"

    Write-Host "ollama (local, qva):   $ollamaStatus" -ForegroundColor Cyan
    Write-Host "qva-backend:           $qvaStatus" -ForegroundColor Cyan
    Write-Host "tunnel (cloudflared):  $tunnelStatus" -ForegroundColor Cyan

    if ($tunnelStatus -ne "nao encontrado") {
        $tunnelUrl = Get-TunnelUrl -ComposeFile $QvaComposeFile
        if ($tunnelUrl) {
            Write-Host "URL publico:           $tunnelUrl" -ForegroundColor Cyan
        }
        else {
            Write-Host "URL publico:           ainda nao disponivel nos logs" -ForegroundColor Yellow
        }
    }
    return
}

if ($Action -eq "up") {
    $profileArgs = $Profiles | ForEach-Object { "--profile", $_ }

    Write-Host "Starting $QvaComposeFile (profiles: $($Profiles -join ', '))..." -ForegroundColor Green
    docker compose -f $QvaComposeFile @profileArgs up -d --build --remove-orphans

    Wait-ForComposeService -ComposeFile $QvaComposeFile -ServiceName "ollama" -ExpectedState "healthy" -TimeoutSeconds 120
    Wait-ForComposeService -ComposeFile $QvaComposeFile -ServiceName "qva" -ExpectedState "healthy" -TimeoutSeconds 60 -WarnOnly

    $tunnelUrl = $null
    $deadline = (Get-Date).AddSeconds(30)
    while (-not $tunnelUrl -and (Get-Date) -lt $deadline) {
        $tunnelUrl = Get-TunnelUrl -ComposeFile $QvaComposeFile
        if (-not $tunnelUrl) { Start-Sleep -Seconds 2 }
    }

    Write-Host "Stack do qva no ar." -ForegroundColor Green
    if ($tunnelUrl) {
        Write-Host "URL publico (tunnel):  $tunnelUrl" -ForegroundColor Cyan
    }
    else {
        Write-Host "Tunnel ainda sem URL nos logs; roda '.\manage_stack.ps1 status' em instantes." -ForegroundColor Yellow
    }
}
else {
    $profileArgs = $Profiles | ForEach-Object { "--profile", $_ }

    Write-Host "Parando stack do qva..." -ForegroundColor Cyan
    docker compose -f $QvaComposeFile @profileArgs down --remove-orphans 2>$null | Out-Null

    Write-Host "Stack do qva parada." -ForegroundColor Green
}
