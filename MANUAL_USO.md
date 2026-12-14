# Manual de Uso — Question Vision Assistant (qva)

Guia rápido para subir a stack no dia a dia, configurar a câmera e usar a aplicação.
Estado confirmado em 2026-12-13: pipeline completo validado (câmera O-KAM → qva → LLM → resposta).

---

## 1. Subir a stack

Tudo é orquestrado pelo script `manage_stack.ps1` (na raiz deste projeto). Ele sobe,
por esta ordem: (1) o Ollama partilhado do projeto `d:\ott\back`, (2) o backend qva.

```powershell
cd d:\ott\qva
.\manage_stack.ps1 -Action up
```

O script espera cada serviço ficar `healthy` antes de avançar. No fim, mostra
"Stack do qva no ar."

Para parar tudo:

```powershell
.\manage_stack.ps1 -Action down
```

### Verificar que está tudo a funcionar

```powershell
curl http://localhost:8090/health
```

Resposta esperada:
```json
{"status":"healthy","camera":true,"llm":true}
```

`camera: true` confirma que o qva conseguiu ligar-se ao stream RTSP da câmera.
`llm: true` confirma que o backend LLM (OpenRouter) está acessível.

### Interface web

Abrir no browser (PC ou telemóvel na mesma rede):

```
http://<IP-do-PC>:8090
```

> Nota: para aceder a partir do telemóvel fora da rede local, usar o túnel
> Cloudflare (secção 5).

---

## 2. Configuração da câmera (O-KAM Pro, RTSP)

A câmera usada é uma "mini câmara espia" WiFi vendida sob a marca **O-KAM Pro**
(app no telemóvel: **O-KAM Pro**). Ela expõe um stream RTSP próprio, independente
da app/cloud do fabricante — é isso que o qva consome diretamente.

### Credenciais e URL (já configuradas em `.env`)

```
CAMERA_TYPE=rtsp
CAMERA_URL=rtsp://admin:888888@192.168.68.106:10554/tcp/av0_0
```

- **Utilizador/senha**: `admin` / `888888` — credenciais **por omissão de fábrica**
  da família de chipsets VStarcam/VeePai (a que o O-KAM pertence), não geradas
  pelo utilizador.
- **Caminho do stream**: `/tcp/av0_0` (minúsculas — documentação de terceiros para
  "O-KAM Pro" indicava maiúsculas `/TCP/av0_0`, que **não** funciona).
- **Porta**: `10554` (não é a porta RTSP padrão 554).
- **IP**: `192.168.68.106` — é o IP atual da câmera na rede Wi-Fi de casa. **Se a
  câmera for desligada/religada ou o router reatribuir IP via DHCP, este IP pode
  mudar** — nesse caso é preciso descobrir o novo IP (ex.: na lista de dispositivos
  do router, ou via scan de rede) e atualizar `CAMERA_URL` no `.env`.

### Se o IP da câmera mudar

Desde a TASK-019, o qva tenta resolver isto sozinho: quando a câmera RTSP
falha repetidamente, o backend varre a sub-rede /24 do IP conhecido à
procura da mesma porta aberta e, se encontrar, troca o `CAMERA_URL` em
runtime automaticamente (sem reiniciar o container). Isto cobre o caso
mais comum (DHCP deu outro IP à câmera, mas ela continua ligada).

Se mesmo assim a câmera continuar indisponível (ex.: desligada de
verdade, ou mudou para outra sub-rede), confirmar manualmente:

```powershell
# a câmera responde no IP conhecido?
Test-NetConnection -ComputerName <IP> -Port 10554
# aparece na tabela ARP (prova que está ligada nalgum IP)?
Get-NetNeighbor -AddressFamily IPv4 | Where-Object { $_.LinkLayerAddress -eq "<MAC-da-câmera>" }
```

Se não aparecer de todo, a câmera está desligada/fora de alcance — ligá-la
fisicamente resolve, sem precisar mexer em nada aqui. Se precisar mesmo
de forçar manualmente um novo IP:

1. Descobrir o novo IP da câmera (ex.: app do router, ou scan de rede).
2. Editar `d:\ott\qva\.env`, linha `CAMERA_URL=`, trocando apenas o IP.
3. Recriar o container para aplicar a mudança (ver nota importante na secção 3):
   ```powershell
   docker compose up -d --force-recreate qva
   ```

### Posicionamento físico da câmera

A câmera deve estar **fisicamente apontada para o ecrã onde a questão de estudo
aparece** (monitor, tablet, livro, etc.) — não para o terminal, IDE, ou outra
janela. Um erro já visto: a câmera apontada para o próprio PC/IDE do utilizador
produzia capturas "vazias" (sem questão nenhuma) — não era bug de código.

Para verificar rapidamente o que a câmera está a ver, sem passar pelo pipeline todo:

```powershell
curl http://localhost:8090/api/camera/frame --output frame.jpg
```

Abrir `frame.jpg` e confirmar que a questão de estudo está nítida e enquadrada.

---

## 3. Configuração do LLM

Já configurado em `.env` para usar a OpenRouter (cloud, rápido):

```
LLM_BASE_URL=https://openrouter.ai/api
LLM_MODEL=google/gemini-3.7-flash
LLM_API_KEY=<chave pessoal — não partilhar>
LLM_TIMEOUT_SECONDS=30
```

- Modelo pago (`gemini-3.7-flash`) foi escolhido porque os modelos gratuitos
  testados (`minimax-m3:free`, `gemma-4:free`) deram erro `404` (descontinuado)
  ou `429` (limite de uso grátis esgotado).
- Existe também um Ollama local partilhado (`ott-ollama`, do projeto `back`) com
  o modelo de visão `qwen2.5vl:7b`, mas em CPU ele é **lento demais** e estoura o
  timeout de 30s configurado — fica disponível como alternativa futura, não em
  uso agora.

### ⚠️ Importante: alterações ao `.env` exigem recriar o container

```powershell
docker compose restart qva          # ❌ NÃO relê o .env
docker compose up -d --force-recreate qva   # ✅ relê o .env corretamente
```

### Trocar de fornecedor sem editar `.env` (pela UI)

Para testar outro fornecedor rapidamente (ex.: comparar OpenRouter vs.
Ollama local) sem mexer no `.env` nem reiniciar o container: no cabeçalho
da interface web, usar o seletor **Fornecedor** — escolher o preset,
colar a API key se for pedida, e clicar "Aplicar". A troca fica só em
memória do processo (não é guardada em disco); reiniciar o backend volta
ao que está no `.env`.

Presets disponíveis: OpenRouter, **Claude via OpenRouter** (usa a mesma
chave/URL da OpenRouter, só sugere um modelo Anthropic por omissão —
`anthropic/claude-sonnet-4.5`), **OpenAI**, Ollama local, Ollama no
Docker host, e "Outro" para qualquer URL personalizado. Claude só é
suportado através da OpenRouter — a API nativa da Anthropic usa outro
formato de resposta, não compatível com o cliente HTTP do qva.

Sempre que mudar algo no `.env` (câmera, LLM, porta, etc.), usar
`--force-recreate`, nunca apenas `restart`.

---

## 4. Verificar logs em caso de problema

```powershell
docker compose logs -f qva
```

Olhar para:
- erros de ligação RTSP (`454`, timeout) → problema de câmera/rede.
- erros HTTP do LLM (`404`, `429`, `401`) → problema de modelo/chave na OpenRouter.
- `latency_ms` muito alto → possível lentidão do LLM.

---

## 5. Acesso remoto (fora da rede local)

Via túnel Cloudflare (profile `tunnel` do `docker-compose.yml`):

```powershell
docker compose --profile tunnel up -d
docker compose logs qva-tunnel | Select-String "trycloudflare.com"
```

A URL pública (algo como `https://<palavras-aleatórias>.trycloudflare.com`) muda
sempre que o container do túnel reinicia — é efémera, só para uso pontual/teste,
não para produção.

---

## 6. Resumo rápido (cola e usa)

```powershell
cd d:\ott\qva
.\manage_stack.ps1 -Action up          # sobe tudo
curl http://localhost:8090/health      # confirma camera:true, llm:true
# abrir http://<IP-do-PC>:8090 no telemóvel/PC
.\manage_stack.ps1 -Action down         # no fim do dia, para tudo
```
