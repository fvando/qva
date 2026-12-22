# Question Vision Assistant (qva)

Captura por webcam a imagem de uma tela com uma questão de estudo/simulado,
identifica enunciado e alternativas, envia a um serviço LLM local (Docker) e
mostra a resposta numa interface web responsiva acessível pelo telemóvel.

Fonte de verdade da especificação:
[`PROMPT DE DESENVOLVIMENTO — QUESTION VISION ASSISTANT.md`](PROMPT%20DE%20DESENVOLVIMENTO%20%E2%80%94%20QUESTION%20VISION%20ASSISTANT.md).
Guia do agente: [`AGENTS.md`](AGENTS.md).
Manual de uso (subir a stack, configurar câmera e LLM): [`MANUAL_USO.md`](MANUAL_USO.md).

## Arquitetura (pipeline)

```
Camera → ImageProcessor → QuestionExtractor → QuestionSolver → LLMClient → WebSocket/API → Mobile UI
```

Nenhum módulo conhece os detalhes internos dos outros — só as interfaces
públicas. Trocar webcam USB por câmera IP (RTSP) não altera o pipeline.

Câmeras RTSP/HTTP também têm resiliência automática a troca de IP: se o
DHCP reatribuir outro endereço à câmera, `CameraManager` deteta a falha
e tenta redescobri-la na mesma sub-rede /24 antes de desistir
(`app/camera/discovery.py`, TASK-019). A varredura corre em background
(nunca bloqueia `/health`) e no máximo uma vez a cada 120s — zero custo
enquanto a câmera responde normalmente. Só assume a troca se a nova URL
realmente abrir e capturar um frame.

### Layout responsivo (TASK-021)

Em telemóvel em portrait (tipicamente 360–480px, abaixo de `560px`) a
interface é coluna única — preview, captura e resultados empilhados. A
partir de `560px` (telemóvel em landscape, tablet, desktop), `<main>`
passa a grid de 2 colunas: preview+captura à esquerda, resultados à
direita, para aproveitar melhor o espaço horizontal. Também é possível
colapsar os comandos (fornecedor/modelo) no cabeçalho para ganhar espaço
vertical.

### Câmeras suportadas

| Tipo | O que é |
|---|---|
| `usb` | webcam ligada ao servidor (o PC onde corre o Python) |
| `browser` | **a câmera do dispositivo que abre a página** — o telemóvel captura e envia os frames; o servidor não abre câmera nenhuma |
| `rtsp` | câmera IP por RTSP |
| `http` | câmera IP, ou telemóvel com a app "IP Webcam", por HTTP-MJPEG |
| `file` | imagem de disco (desenvolvimento) |

Trocável na interface a qualquer momento. Para usar o telemóvel como câmera,
escolhe **"Câmera deste dispositivo"** e permite o acesso — funciona sem
instalar nada, mas **exige HTTPS** (ver abaixo).

### HTTPS (para a câmera do telemóvel)

```env
HTTPS=true
```

`python -m app` gera um certificado self-signed em `certs/` (cobre `localhost`
e os IPs da LAN) e serve por `https://`. No telemóvel, aceita o aviso de
certificado uma vez. Sem HTTPS, a câmera do browser só funciona em `localhost`.

## Estrutura

```
app/
  main.py            entrypoint FastAPI (só monta routers; sem lógica de negócio)
  __main__.py        `python -m app`
  config.py          configuração via .env (Pydantic Settings)
  logging_config.py  logging estruturado em JSON
  api/               routers HTTP (health, camera, capture, websocket)
  camera/            CameraSource (base) + USBCamera, FileCamera, factory
  vision/            ImageProcessor, ChangeDetector, QuestionExtractor
  llm/               LLMClient (base) + HttpLLMClient, QuestionSolver
  models/            contratos partilhados (Question, SolveResult, ...)
  services/          QuestionPipeline (orquestração central)
  static/            index.html + app.js + styles.css
tests/
```

## Executar

Requer Python 3.12+ (o Docker usa 3.12).

```bash
python -m venv .venv && source .venv/bin/activate    # Windows: .venv\Scripts\activate
pip install -r requirements.txt
cp .env.example .env

python -m app
# ou:  uvicorn app.main:app --host 0.0.0.0 --port 8080
```

Abrir `http://localhost:8080/`.

### Duas interfaces

| URL | Para quê |
|---|---|
| `/` | **Processamento** — escolher câmera, capturar, ver resultado (PC junto da câmera) |
| `/answer` | **Consulta** — feed estilo chat com todas as respostas (telemóvel) |

### Aceder do telemóvel

**Mesma Wi-Fi:** `http://<ip-do-pc>:8080/answer` (abrir a porta 8080 na
firewall; alguns routers isolam dispositivos — ver abaixo).

**De qualquer rede / se o router isolar dispositivos:** túnel Cloudflare.

```powershell
.\tunnel.ps1 start     # arranca o túnel, imprime o URL público (https://...trycloudflare.com)
.\tunnel.ps1 status    # ver estado e URL
.\tunnel.ps1 stop      # desligar
```

O `tunnel.ps1` descarrega o `cloudflared` na primeira execução. O URL muda a
cada arranque (túnel gratuito sem conta). Funciona de qualquer rede, é HTTPS.

### Docker

```bash
cp .env.example .env
docker compose up --build
```

**Limitação Docker Desktop / Windows:** o acesso a uma webcam USB a partir de
um container Linux não é suportado. Para o MVP com webcam USB, correr o backend
diretamente no host. O container serve o modo `CAMERA_TYPE=file` e a fase RTSP.

## Desenvolvimento sem webcam

```bash
# .env
CAMERA_TYPE=file
TEST_IMAGE=tests/fixtures/question.jpg
```

O pipeline corre igual — a `FileCamera` devolve a imagem de disco como frame.
Para regenerar a fixture: `python tests/fixtures/make_fixture.py`.

## Testes

```bash
pytest
pytest --cov=app --cov-report=term-missing   # com cobertura (~95%)
```

Todos os testes correm sem webcam e sem serviço LLM — a câmera e o LLM são
substituídos por fakes/mocks (`httpx.MockTransport`).

## Configuração

Ver [`.env.example`](.env.example). Destaques:

| Variável | Efeito |
|---|---|
| `CAMERA_TYPE` | câmera inicial: `usb` \| `browser` \| `rtsp` \| `http` \| `file` (na UI podes trocar em runtime) |
| `TEST_IMAGE` | imagem usada por `CAMERA_TYPE=file` (dev sem webcam) |
| `LLM_BASE_URL` / `LLM_ENDPOINT` / `LLM_MODEL` | serviço LLM local (agnóstico de fornecedor) |
| `LLM_SUPPORTS_VISION` | `true` = modo A (imagem→modelo Vision); `false` = modo B (RapidOCR→texto→modelo, com extração+resolução numa só chamada) |
| `AUTO_CAPTURE_ENABLED` | captura automática (desligada no MVP) |
| `STORE_IMAGES` | `false` — imagens só em memória (local-first) |
| `AUTH_TOKEN` | vazio = sem autenticação (apenas LAN) |

## Estado da implementação

| Task | Descrição | Estado |
|---|---|---|
| TASK-001 | Estrutura do projeto e configuração | ✅ concluída |
| TASK-002 | USBCamera | ✅ concluída |
| TASK-003 | Preview da webcam | ✅ concluída |
| TASK-004 | Captura manual | ✅ concluída |
| TASK-005 | ImageProcessor | ✅ concluída |
| TASK-006 | Integração HTTP com o LLM local | ✅ concluída |
| TASK-007 | QuestionExtractor | ✅ concluída |
| TASK-008 | QuestionSolver | ✅ concluída |
| TASK-009 | QuestionPipeline | ✅ concluída |
| TASK-010 | WebSocket | ✅ concluída |
| TASK-011 | Interface mobile | ✅ concluída |
| TASK-012 | FileCamera para testes | ✅ concluída |
| TASK-013 | Métricas de latência | ✅ concluída |
| TASK-014 | Testes | ✅ concluída |
| TASK-015 | ChangeDetector | ✅ concluída |
| TASK-016 | Captura automática opcional | ✅ concluída |
| TASK-017 | RTSPCamera | ✅ concluída |
| TASK-018 | Seletor de fornecedor LLM na UI | ✅ concluída |
| TASK-019 | Auto-descoberta de câmera RTSP (mudança de IP) | ✅ concluída |
| TASK-020 | Presets OpenAI + Claude (via OpenRouter) | ✅ concluída |
| TASK-021 | Layout em 2 colunas para ecrãs largos | ✅ concluída |

**MVP completo.** Todas as 17 tasks originais concluídas; TASK-018/021
são melhorias pós-MVP, 219 testes.

## Validação com LLM real (Ollama)

Testado ponta a ponta (`CAMERA_TYPE=file` + fixture) contra Ollama local em CPU:

| Configuração | Latência/questão | Resultado |
|---|---|---|
| Modo A visão (`minicpm-v`, CPU) | ~2 min | correto |
| Modo B fundido (`qwen2.5:7b`) | ~22 s | correto, fiável |
| **Modo B fundido (`llama3.2:3b`) + OCR pré-aquecido** | **~14 s** | correto p/ definições; fraco em cálculo |

A meta de <5 s da spec pressupõe aceleração (GPU ou API cloud) — o
`HttpLLMClient` é agnóstico, basta trocar `LLM_BASE_URL`/`LLM_API_KEY`.
Em CPU, ~20 s/questão é o realista.

OCR: `rapidocr-onnxruntime` (ONNX, sem binário externo). Fallback para
`pytesseract` se instalado.

O modelo é trocável na interface (seletor no cabeçalho). `LLM_MODELS_ALLOWED`
no `.env` limita a lista oferecida.

### Trocar de fornecedor LLM pela UI (TASK-018, TASK-020)

O cabeçalho também tem um seletor de **fornecedor**: OpenRouter, Claude
via OpenRouter (modelos Anthropic no formato compatível OpenAI que a
OpenRouter já expõe — a API nativa da Anthropic usa outro formato de
resposta e não é suportada diretamente), OpenAI, Ollama local, Ollama no
Docker host, ou "Outro" com URL personalizado. Mostra um campo de API
key quando o fornecedor exige uma. Ao clicar "Aplicar", o backend:

1. troca `base_url`/`api_key`/`model` do `HttpLLMClient` em memória
   (nunca grava no `.env` nem regista a chave em log);
2. valida com `llm.health()` antes de confirmar;
3. devolve erro se o fornecedor ficar inacessível (a troca já aconteceu
   no cliente — repetir a seleção para voltar ao anterior).

Reiniciar o processo volta sempre aos valores do `.env`. Útil para testar
rapidamente um fornecedor diferente sem editar ficheiros nem reiniciar o
container. Endpoints: `GET /api/llm/providers`, `POST /api/llm/provider`.

### Notificações no iPhone e Apple Watch (Web Push)

O backend pode enviar a resposta curta como notificação ao PWA do iPhone. O
iOS encaminha notificações do PWA para um Apple Watch emparelhado conforme as
preferências de notificações do utilizador. Não é necessária uma app nativa,
mas no iPhone o QVA tem de ser adicionado ao ecrã principal, aberto como PWA e
autorizado a enviar notificações. O site tem de estar em HTTPS (o túnel
Cloudflare do perfil `tunnel` já fornece HTTPS).

Para ativar:

1. Num diretório temporário fora do repositório, gere um par VAPID com
   `vapid --gen`; consulte a chave pública para `applicationServerKey` com
   `vapid --applicationServerKey`.
2. Defina `WEBPUSH_VAPID_PUBLIC_KEY`, `WEBPUSH_VAPID_PRIVATE_KEY` (caminho para
   o PEM gerado) e `WEBPUSH_VAPID_SUBJECT` no `.env`. Nunca versione a chave
   privada.
3. Recrie o container (`docker compose up -d --build`) e abra o QVA no Safari
   do iPhone. Adicione-o ao ecrã principal, abra o ícone e toque em
   **Ativar notificações no Apple Watch**.
4. Permita notificações no iOS e confirme que as notificações do QVA estão
   autorizadas a aparecer no Apple Watch.

O backend guarda subscrições apenas em memória; após reiniciar, ao abrir o PWA,
a subscrição existente no iPhone é novamente registada automaticamente. A
notificação usa o número inicial do enunciado quando reconhecível; caso
contrário mostra um identificador curto da captura. Endpoints: `GET
/api/push/config`, `POST /api/push/subscriptions` e `DELETE
/api/push/subscriptions`.
