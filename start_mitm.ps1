# Script para iniciar mitmproxy em modo interceptacao de apps de camera (iSwi, O-KAM, etc.)

$PORT = 8888
$IP = "192.168.68.109"
$ADDON = "d:\ott\qva\mitm_logger.py"
$LOG_FILE = "d:\ott\qva\mitm_traffic.log"

Write-Host "=== Iniciando mitmproxy MITM proxy ===" -ForegroundColor Green
Write-Host "Porta: $PORT"
Write-Host "IP: $IP"
Write-Host "Log: $LOG_FILE"
Write-Host ""
Write-Host "*** INSTRUCOES PARA O IPHONE ***" -ForegroundColor Yellow
Write-Host "1. Definicoes > Wi-Fi > (i) na rede ligada > Configurar Proxy > Manual"
Write-Host "2. Servidor: $IP   Porta: $PORT"
Write-Host "3. Carrega o certificado CA:"
Write-Host "   - Abre Safari e vai a: http://mitm.it"
Write-Host "   - Descarrega o perfil iOS"
Write-Host "   - Definicoes > Perfil descarregado > Instalar (pede o codigo do iPhone)"
Write-Host "   - Definicoes > Geral > Informacoes > Definicoes de confianca de certificados"
Write-Host "     > ativa confianca total para 'mitmproxy'"
Write-Host "4. Abre a app O-KAM Pro e ve a camera ao vivo"
Write-Host "5. O trafego vai aparecer em TEMPO REAL abaixo:"
Write-Host ""
Write-Host "Ctrl+C para parar."
Write-Host ""

# Inicia mitmdump (modo nao-interativo, melhor para correr em background/terminal nao-TTY)
& "C:\Users\vando.moreira\AppData\Local\Programs\Python\Python310\Scripts\mitmdump.exe" --listen-host $IP --listen-port $PORT --mode regular -s "$ADDON" --set connection_strategy=eager
