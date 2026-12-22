// Question Vision Assistant — interface mobile (TASK-011 + câmera do browser).
(function () {
  "use strict";

  // -- PWA: regista o service worker (shell offline / arranque rápido) -----
  if ("serviceWorker" in navigator) {
    window.addEventListener("load", function () {
      navigator.serviceWorker.register("/sw.js").catch(function () { /* ignora */ });
    });
  }

  var $ = function (id) { return document.getElementById(id); };

  // Web Push funciona no iPhone quando o PWA foi adicionado ao ecrã principal.
  // O utilizador inicia a permissão com um toque explícito.
  var pushButton = $("push-enable");
  var pushStatus = $("push-status");
  function urlBase64ToUint8Array(value) {
    var pad = "=".repeat((4 - value.length % 4) % 4);
    var raw = atob((value + pad).replace(/-/g, "+").replace(/_/g, "/"));
    var out = new Uint8Array(raw.length);
    for (var i = 0; i < raw.length; ++i) out[i] = raw.charCodeAt(i);
    return out;
  }
  async function syncPushSubscription(interactive) {
    if (!pushButton || !("serviceWorker" in navigator) || !("PushManager" in window)) return;
    try {
      var cfg = await (await fetch("/api/push/config")).json();
      if (!cfg.enabled) {
        pushButton.disabled = true;
        pushStatus.textContent = "Web Push ainda não configurado no backend.";
        return;
      }
      if (interactive && Notification.permission !== "granted") {
        var permission = await Notification.requestPermission();
        if (permission !== "granted") throw new Error("permissão de notificações não concedida");
      }
      if (Notification.permission !== "granted") return;
      var registration = await navigator.serviceWorker.ready;
      var subscription = await registration.pushManager.getSubscription();
      if (!subscription) {
        subscription = await registration.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey: urlBase64ToUint8Array(cfg.public_key)
        });
      }
      var response = await fetch("/api/push/subscriptions", {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ subscription: subscription.toJSON() })
      });
      if (!response.ok) throw new Error("backend recusou a subscrição");
      pushButton.textContent = "Notificações Apple Watch ativas ✓";
      pushStatus.textContent = "As respostas serão enviadas como notificações.";
      pushButton.disabled = true;
    } catch (error) {
      pushStatus.textContent = error.message || "Não foi possível ativar notificações.";
    }
  }
  if (pushButton) {
    pushButton.addEventListener("click", function () { syncPushSubscription(true); });
    syncPushSubscription(false);
  }

  // Elementos usados em vários blocos — declarados cedo para evitar
  // referências a `undefined` por ordem de execução.
  var img = $("preview-img");
  var video = $("browser-video");
  var live = $("live");
  var kindSel = $("camera-kind");
  var usbSel = $("camera-usb");
  var urlInput = $("camera-url");
  var applyBtn = $("camera-apply");
  var camMsg = $("camera-msg");
  var browserMode = false;
  var mediaStream = null;
  var facingMode = "environment";

  // -- Semáforo de status ------------------------------------------------
  function setDot(service, state) {
    var el = document.querySelector('.dot[data-service="' + service + '"]');
    if (el) el.dataset.state = state;
  }

  // Cooldown do auto-capture (segundos) — lido do /health; usado só para
  // desenhar a contagem regressiva visual depois de cada resposta.
  var autoCaptureCooldownS = 0;

  // Enquanto o utilizador acabou de mexer no checkbox (ou o pedido ao
  // servidor ainda está em curso), o /health periódico não lhe toca —
  // evita que uma resposta do LLM a chegar entretanto, ou uma leitura
  // desactualizada por pouco, desmarque o checkbox sem o utilizador ter
  // feito nada. Ver POST /api/auto-capture.
  var autoCaptureLocalOverrideUntil = 0;

  async function refreshHealth() {
    try {
      var res = await fetch("/health");
      var body = await res.json();
      setDot("server", res.ok ? "ok" : "down");
      if (!browserMode) {
        setDot("camera", body.camera === true ? "ok" : body.camera === false ? "down" : "");
      }
      setDot("llm", body.llm === true ? "ok" : body.llm === false ? "down" : "");
      $("auto-capture-badge").hidden = !body.auto_capture;
      var autoCaptureToggle = $("auto-capture-toggle");
      var toggleIsBusy = document.activeElement === autoCaptureToggle || Date.now() < autoCaptureLocalOverrideUntil;
      if (!toggleIsBusy) autoCaptureToggle.checked = !!body.auto_capture;
      if (body.auto_capture_cooldown_s != null) autoCaptureCooldownS = body.auto_capture_cooldown_s;
      // Aviso discreto: a camera mudou de IP sozinha (DHCP) e o backend
      // encontrou-a de novo pela auto-descoberta — util para confirmar sem
      // precisar de ir aos logs do Docker.
      $("camera-rediscovered").hidden = !body.camera_rediscovered_recently;
    } catch (e) {
      setDot("server", "down");
    }
  }
  refreshHealth();
  setInterval(refreshHealth, 15000);

  // -- Seletor de fornecedor LLM (TASK-018) ------------------------------
  var providerSelect = $("provider-select");
  var providerKeyInput = $("provider-key");
  var providerApplyBtn = $("provider-apply");
  var providerMsg = $("provider-msg");
  var providerPresets = [];

  async function loadProviders() {
    try {
      var data = await (await fetch("/api/llm/providers")).json();
      providerPresets = data.presets || [];
      providerSelect.innerHTML = "";
      providerPresets.forEach(function (p) {
        var o = document.createElement("option");
        o.value = p.id;
        o.textContent = p.label + (p.paid ? " ($)" : "");
        providerSelect.appendChild(o);
      });
      // Pré-seleciona o preset cujo base_url bate com o ativo, senão "custom".
      var match = providerPresets.find(function (p) {
        return p.base_url && p.base_url === data.active_base_url;
      });
      providerSelect.value = match ? match.id : "custom";
      toggleKeyInput();
    } catch (e) { /* ignora — fica com o preset vazio */ }
  }

  function toggleKeyInput() {
    var preset = providerPresets.find(function (p) { return p.id === providerSelect.value; });
    var needsKey = preset ? preset.requires_key : true;
    providerKeyInput.hidden = !needsKey && providerSelect.value !== "custom";
    if (providerSelect.value === "custom") providerKeyInput.hidden = false;
  }
  providerSelect.addEventListener("change", toggleKeyInput);
  loadProviders();

  providerApplyBtn.addEventListener("click", async function () {
    providerApplyBtn.disabled = true;
    providerMsg.textContent = "a validar...";
    providerMsg.dataset.kind = "";
    try {
      var r = await fetch("/api/llm/provider", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          provider: providerSelect.value,
          api_key: providerKeyInput.hidden ? "" : providerKeyInput.value,
        }),
      });
      var body = await r.json().catch(function () { return {}; });
      if (r.ok) {
        providerMsg.dataset.kind = "ok";
        providerMsg.textContent = "fornecedor ativo: " + (body.active_model || body.active_base_url);
        providerKeyInput.value = "";
        loadModels();
        loadLlmStatus();
      } else {
        providerMsg.dataset.kind = "error";
        providerMsg.textContent = body.detail || "falha ao trocar fornecedor";
      }
    } catch (e) {
      providerMsg.dataset.kind = "error";
      providerMsg.textContent = "erro de rede";
    } finally {
      providerApplyBtn.disabled = false;
    }
  });

  // -- Seletor de modelo LLM + estado do serviço --------------------
  var modelSelect = $("model-select");
  var llmBadge = $("llm-badge");

  async function loadLlmStatus() {
    try {
      var s = await (await fetch("/api/llm/status")).json();
      var label = (s.mode || "").toUpperCase();
      if (s.cloud) label += " · cloud";
      else label += " · local";
      llmBadge.textContent = label;
      llmBadge.dataset.kind = s.cloud ? "cloud" : "";
      llmBadge.hidden = false;
    } catch (e) { /* ignora */ }
  }
  loadLlmStatus();

  async function loadModels() {
    try {
      var data = await (await fetch("/api/llm/models")).json();
      modelSelect.innerHTML = "";
      var models = data.models || [];
      models.forEach(function (m) {
        var o = document.createElement("option");
        o.value = m;
        o.textContent = m;
        modelSelect.appendChild(o);
      });
      if (!models.length && data.active) {
        var o = document.createElement("option");
        o.value = data.active;
        o.textContent = data.active;
        modelSelect.appendChild(o);
      }
      if (data.active) modelSelect.value = data.active;
      // desativa se só há 1 opção (nada para escolher)
      modelSelect.disabled = modelSelect.options.length < 2;
    } catch (e) {
      modelSelect.disabled = true;
    }
  }
  loadModels();

  modelSelect.addEventListener("change", async function () {
    var prev = modelSelect.value;
    modelSelect.disabled = true;
    try {
      var r = await fetch("/api/llm/select", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ model: modelSelect.value }),
      });
      if (!r.ok) { modelSelect.value = prev; }
    } catch (e) {
      modelSelect.value = prev;
    } finally {
      modelSelect.disabled = false;
    }
  });

  // -- Preview: imagem do servidor OU vídeo do dispositivo --------------
  function showSnapshot() { img.src = "/api/camera/frame?t=" + Date.now(); }
  function refreshPreview() {
    if (browserMode) return;
    if (live.checked) img.src = "/api/camera/stream?t=" + Date.now();
    else showSnapshot();
  }
  live.addEventListener("change", refreshPreview);

  async function startBrowserCamera() {
    stopBrowserCamera();
    try {
      mediaStream = await navigator.mediaDevices.getUserMedia({
        video: { facingMode: { ideal: facingMode } },
        audio: false,
      });
    } catch (e) {
      camMsg.dataset.kind = "error";
      camMsg.textContent = "sem acesso à câmera do dispositivo: " + e.name;
      setDot("camera", "down");
      return false;
    }
    video.srcObject = mediaStream;
    img.hidden = true;
    video.hidden = false;
    $("browser-switch").hidden = false;
    live.parentElement.style.visibility = "hidden";
    browserMode = true;
    setDot("camera", "ok");
    return true;
  }

  function stopBrowserCamera() {
    if (mediaStream) {
      mediaStream.getTracks().forEach(function (t) { t.stop(); });
      mediaStream = null;
    }
    video.srcObject = null;
    video.hidden = true;
    img.hidden = false;
    $("browser-switch").hidden = true;
    live.parentElement.style.visibility = "";
    browserMode = false;
  }

  $("browser-switch").addEventListener("click", function () {
    facingMode = facingMode === "environment" ? "user" : "environment";
    startBrowserCamera();
  });

  // Captura um frame do <video> como JPEG (Blob).
  function grabVideoJpeg() {
    return new Promise(function (resolve, reject) {
      var w = video.videoWidth, h = video.videoHeight;
      if (!w || !h) { reject(new Error("vídeo ainda sem imagem")); return; }
      var canvas = document.createElement("canvas");
      canvas.width = w; canvas.height = h;
      canvas.getContext("2d").drawImage(video, 0, 0, w, h);
      canvas.toBlob(function (blob) {
        if (blob) resolve(blob); else reject(new Error("falha ao codificar frame"));
      }, "image/jpeg", 0.9);
    });
  }

  // -- Escolha de câmera ------------------------------------------------
  function updatePickerFields() {
    var k = kindSel.value;
    usbSel.hidden = k !== "usb";
    urlInput.hidden = k === "usb" || k === "browser";
  }
  kindSel.addEventListener("change", updatePickerFields);

  async function loadDevices() {
    try {
      var data = await (await fetch("/api/camera/devices")).json();
      usbSel.innerHTML = "";
      (data.devices || []).forEach(function (d) {
        var o = document.createElement("option");
        o.value = d.target;
        o.textContent = d.label;
        usbSel.appendChild(o);
      });
      if (!data.devices || !data.devices.length) {
        var o = document.createElement("option");
        o.value = "0";
        o.textContent = "Câmera 0 (padrão)";
        usbSel.appendChild(o);
      }
      var a = data.active || {};
      if (a.type && a.type !== "browser") {
        kindSel.value = a.type === "file" ? "usb" : a.type;
        if (a.type === "usb") usbSel.value = a.target;
        else urlInput.value = a.target || "";
      }
      updatePickerFields();
    } catch (e) {
      camMsg.textContent = "não foi possível listar câmeras";
    }
  }
  loadDevices();

  applyBtn.addEventListener("click", async function () {
    var kind = kindSel.value;
    camMsg.dataset.kind = "";
    applyBtn.disabled = true;

    try {
      if (kind === "browser") {
        camMsg.textContent = "a pedir acesso à câmera…";
        var ok = await startBrowserCamera();
        if (ok) {
          // Diz ao servidor para usar a fonte 'browser' (frame vem por upload).
          await fetch("/api/camera/select", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ kind: "browser", target: "" }),
          });
          camMsg.dataset.kind = "ok";
          camMsg.textContent = "a usar a câmera deste dispositivo.";
        }
        return;
      }

      // Câmera do servidor (usb / rtsp / http)
      stopBrowserCamera();
      var target = kind === "usb" ? usbSel.value : urlInput.value.trim();
      camMsg.textContent = "a mudar de câmera…";
      var r = await fetch("/api/camera/select", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ kind: kind, target: target }),
      });
      if (!r.ok) {
        var err = await r.json();
        camMsg.dataset.kind = "error";
        camMsg.textContent = "erro: " + (err.detail || r.status);
      } else {
        camMsg.dataset.kind = "ok";
        camMsg.textContent = "câmera alterada.";
        setDot("camera", "ok");
        refreshPreview();
      }
    } catch (e) {
      camMsg.dataset.kind = "error";
      camMsg.textContent = "falha ao contactar o servidor";
    } finally {
      applyBtn.disabled = false;
    }
  });

  // -- Estados visuais (secção 17) -------------------------------------
  var STATE_LABEL = {
    idle: "Pronto para capturar.",
    capturing: "A capturar imagem…",
    processing_image: "A processar imagem…",
    extracting_question: "A identificar a questão…",
    solving: "A resolver…",
    completed: "Concluído.",
    error: "Ocorreu um erro.",
  };
  var banner = $("state-banner");
  var btn = $("capture");
  // Atalhos que aparecem logo abaixo da resposta/erro, para não ser preciso
  // rolar até o topo para capturar a próxima questão — disparam o mesmo
  // botão principal, que já tem toda a lógica de captura.
  var captureShortcuts = [$("capture-again"), $("capture-again-error")].filter(Boolean);
  captureShortcuts.forEach(function (b) {
    b.addEventListener("click", function () { btn.click(); });
  });

  function setState(state) {
    banner.dataset.state = state;
    banner.textContent = STATE_LABEL[state] || state;
    var busy = ["capturing", "processing_image", "extracting_question", "solving"].indexOf(state) !== -1;
    var label = busy ? "A processar…" : "Capturar nova questão";
    btn.disabled = busy;
    btn.textContent = label;
    captureShortcuts.forEach(function (b) {
      b.disabled = busy;
      b.textContent = label;
    });
    if (state === "completed" && !$("auto-capture-badge").hidden) {
      startCooldownCountdown();
    } else if (state !== "completed") {
      stopCooldownCountdown();
    }
  }

  // -- Contagem regressiva do cooldown (auto-capture) --------------------
  // Discreta de propósito: só um número pequeno, neutro, sem cor nem
  // animação — o telemóvel pode estar sob observação durante o simulado,
  // e nada aqui pode chamar atenção a quem olha de fora.
  var cooldownEl = $("cooldown");
  var cooldownTimer = null;

  function stopCooldownCountdown() {
    if (cooldownTimer) {
      clearInterval(cooldownTimer);
      cooldownTimer = null;
    }
    cooldownEl.hidden = true;
  }

  function startCooldownCountdown() {
    stopCooldownCountdown();
    var remaining = Math.ceil(autoCaptureCooldownS);
    if (!remaining) return;
    cooldownEl.hidden = false;
    cooldownEl.textContent = remaining;
    cooldownTimer = setInterval(function () {
      remaining -= 1;
      if (remaining <= 0) {
        stopCooldownCountdown();
        return;
      }
      cooldownEl.textContent = remaining;
    }, 1000);
  }

  function hide(id) { $(id).hidden = true; }
  function show(id) {
    $(id).hidden = false;
    var placeholder = $("results-placeholder");
    if (placeholder) placeholder.hidden = true;
  }

  // -- Preview da câmera: colapsado por omissão -------------------------
  // Foco em mínima interação: a tela mostra só estado + resposta; o
  // preview fica disponível sob toque para quem precisa mirar a câmera.
  var previewDetails = $("preview-details");
  previewDetails.open = localStorage.getItem("qva.previewOpen") === "1";
  previewDetails.addEventListener("toggle", function () {
    localStorage.setItem("qva.previewOpen", previewDetails.open ? "1" : "0");
  });

  // -- Detalhes da resposta: colapsados por omissão ---------------------
  // Agrupa visualmente texto completo / explicação / reenvio; o que aparece
  // lá dentro continua controlado pelos checkboxes "Mostrar questão" /
  // "Mostrar explicação", abaixo.
  var answerDetails = $("answer-details");
  answerDetails.open = localStorage.getItem("qva.answerDetailsOpen") === "1";
  answerDetails.addEventListener("toggle", function () {
    localStorage.setItem("qva.answerDetailsOpen", answerDetails.open ? "1" : "0");
  });

  // -- Preferências de exibição (questão / explicação) ------------------
  // Guardadas no navegador: ficam como o utilizador configurou entre
  // capturas e recargas da página, sem precisar repetir a cada resposta.
  var showQuestionChk = $("show-question");
  var showExplanationChk = $("show-explanation");

  function loadDisplayPrefs() {
    showQuestionChk.checked = localStorage.getItem("qva.showQuestion") === "1";
    showExplanationChk.checked = localStorage.getItem("qva.showExplanation") === "1";
  }
  function applyDisplayPrefs() {
    $("question-card").classList.toggle("display-off", !showQuestionChk.checked);
    $("explanation-block").hidden = !showExplanationChk.checked;
  }
  loadDisplayPrefs();
  applyDisplayPrefs();
  showQuestionChk.addEventListener("change", function () {
    localStorage.setItem("qva.showQuestion", showQuestionChk.checked ? "1" : "0");
    applyDisplayPrefs();
  });
  showExplanationChk.addEventListener("change", function () {
    localStorage.setItem("qva.showExplanation", showExplanationChk.checked ? "1" : "0");
    applyDisplayPrefs();
  });

  // -- Captura automática: liga/desliga em runtime, sem reiniciar o backend --
  var autoCaptureToggleChk = $("auto-capture-toggle");
  autoCaptureToggleChk.addEventListener("change", async function () {
    var wanted = autoCaptureToggleChk.checked;
    autoCaptureToggleChk.disabled = true;
    // Protege a decisão do utilizador contra o /health periódico (15s) até
    // a resposta do servidor confirmar o novo estado real.
    autoCaptureLocalOverrideUntil = Date.now() + 20000;
    try {
      var r = await fetch("/api/auto-capture", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ enabled: wanted }),
      });
      var body = await r.json();
      autoCaptureToggleChk.checked = !!body.auto_capture;
    } catch (e) {
      autoCaptureToggleChk.checked = !wanted;
    } finally {
      autoCaptureToggleChk.disabled = false;
      autoCaptureLocalOverrideUntil = 0;
    }
  });

  function renderQuestion(q) {
    if (!q) return;
    $("question-type").textContent = q.type || "";
    $("question-text").textContent = q.question || "";
    var ul = $("question-options");
    ul.innerHTML = "";
    Object.keys(q.options || {}).forEach(function (k) {
      var li = document.createElement("li");
      var b = document.createElement("b");
      b.textContent = k + ") ";
      li.appendChild(b);
      li.appendChild(document.createTextNode(q.options[k]));
      ul.appendChild(li);
    });
    show("question-card");
    applyDisplayPrefs();
  }

  function truncate(text, max) {
    if (!text) return "";
    return text.length > max ? text.slice(0, max).trim() + "…" : text;
  }

  function renderAnswer(r, timing) {
    if (!r) return;
    // Trecho da questão sempre visível junto à resposta, mesmo com
    // "Mostrar questão" desligado — evita confundir qual pergunta é essa,
    // especialmente com captura automática ligada.
    $("answer-question-excerpt").textContent = truncate($("question-text").textContent, 120);
    var letter = r.answer || "";
    $("answer-letter").textContent = letter ? letter + ")" : "";
    $("answer-text").textContent = r.answer_text || (letter ? "" : "—");
    // Sem alternativa (letra): o texto da resposta é que precisa de
    // evidência, não a ausência de letra.
    $("answer-text").classList.toggle("answer-text-only", !letter);
    // Indicador rápido de confiança: cor + rótulo curto, para decidir em
    // 1 olhada se vale a pena checar os detalhes, sem precisar ler "87%".
    var confEl = $("confidence");
    if (r.confidence != null) {
      var pct = Math.round(r.confidence * 100);
      var level = pct >= 75 ? "alta" : pct >= 45 ? "media" : "baixa";
      confEl.textContent = "Confiança " + level + " (" + pct + "%)";
      confEl.dataset.level = level;
      confEl.hidden = false;
    } else {
      confEl.hidden = true;
    }
    var expEl = $("explanation");
    if (window.renderMarkdown) expEl.innerHTML = window.renderMarkdown(r.explanation || "");
    else expEl.textContent = r.explanation || "";
    $("ambiguous").hidden = !r.ambiguous;
    // Explicação respeita sempre a preferência do utilizador — mesmo numa
    // resposta ambígua. Durante uma prova, ela pode simplesmente não ter
    // tempo/permissão para ler nesse momento.
    $("explanation-block").hidden = !showExplanationChk.checked;
    if (timing) {
      $("timing").textContent = "Total: " + Math.round(timing.total_ms) + " ms " +
        "(LLM " + Math.round(timing.llm_ms) + " ms)";
    }
    show("answer-card");
  }

  function resetCards() {
    hide("question-card");
    hide("answer-card");
    hide("error-card");
  }

  var resendBtn = $("resend");
  if (resendBtn) {
    resendBtn.addEventListener("click", async function () {
      resendBtn.disabled = true;
      var original = resendBtn.textContent;
      try {
        await fetch("/api/answer/resend", { method: "POST" });
        resendBtn.textContent = "Reenviado ✓";
      } catch (e) {
        resendBtn.textContent = "Falhou — tentar de novo";
      }
      setTimeout(function () {
        resendBtn.textContent = original;
        resendBtn.disabled = false;
      }, 1500);
    });
  }

  function scrollToResult() {
    var el = $("answer-card").hidden ? $("error-card") : $("answer-card");
    if (!el.hidden && el.scrollIntoView) {
      el.scrollIntoView({ behavior: "smooth", block: "nearest" });
    }
  }

  // -- WebSocket: eventos do pipeline sem polling ------------------------
  function connectWS() {
    var proto = location.protocol === "https:" ? "wss:" : "ws:";
    var socket = new WebSocket(proto + "//" + location.host + "/ws");
    socket.onmessage = function (ev) {
      var msg = JSON.parse(ev.data);
      var event = msg.event;
      var data = msg.data || {};
      if (event === "capture_started") {
        resetCards();
        setState("capturing");
      } else if (event === "question_detected") {
        setState("extracting_question");
        renderQuestion(data.question);
      } else if (event === "answer_ready") {
        var resp = data.response || {};
        renderQuestion(resp.question);
        renderAnswer(resp.result, resp.timing);
        setState("completed");
        scrollToResult();
      } else if (event === "error") {
        $("error-text").textContent = data.reason || "erro desconhecido";
        show("error-card");
        setState("error");
        scrollToResult();
      }
    };
    socket.onclose = function () { setTimeout(connectWS, 2000); };
  }
  connectWS();

  btn.addEventListener("click", async function () {
    resetCards();
    setState("capturing");
    try {
      // No modo browser, envia primeiro o frame da câmera do dispositivo.
      if (browserMode) {
        var blob = await grabVideoJpeg();
        var up = await fetch("/api/camera/upload-frame", {
          method: "POST",
          headers: { "Content-Type": "image/jpeg" },
          body: blob,
        });
        if (!up.ok) throw new Error("falha ao enviar o frame");
      }
      var r = await fetch("/api/capture", { method: "POST" });
      var capture_id = (await r.json()).capture_id;
      pollUntilDone(capture_id);
    } catch (e) {
      setState("error");
      $("error-text").textContent = "Falha ao iniciar a captura: " + (e.message || e);
      show("error-card");
    }
  });

  // -- Questão em várias páginas --------------------------------------
  var pageCountEl = $("page-count");
  var addPageBtn = $("add-page");
  var solvePagesBtn = $("solve-pages");
  var clearPagesBtn = $("clear-pages");

  function updatePageUI(n) {
    pageCountEl.textContent = n + (n === 1 ? " página capturada" : " páginas capturadas");
    solvePagesBtn.disabled = n === 0;
    clearPagesBtn.disabled = n === 0;
  }

  async function frameForPage() {
    // no modo browser, o frame vem do <video>; senão, o servidor captura sozinho
    if (browserMode) return await grabVideoJpeg();
    return null;
  }

  if (addPageBtn) {
    addPageBtn.addEventListener("click", async function () {
      addPageBtn.disabled = true;
      addPageBtn.textContent = "A capturar…";
      try {
        var blob = await frameForPage();
        var opts = { method: "POST" };
        if (blob) {
          opts.headers = { "Content-Type": "image/jpeg" };
          opts.body = blob;
        }
        var r = await fetch("/api/capture/page", opts);
        var body = await r.json();
        if (!r.ok) {
          $("camera-msg").dataset.kind = "error";
          $("camera-msg").textContent = "página rejeitada: " + (body.detail || r.status);
        } else {
          updatePageUI(body.pages);
        }
      } catch (e) {
        $("camera-msg").dataset.kind = "error";
        $("camera-msg").textContent = "falha ao adicionar página";
      } finally {
        addPageBtn.disabled = false;
        addPageBtn.textContent = "+ Adicionar página";
      }
    });

    solvePagesBtn.addEventListener("click", async function () {
      resetCards();
      setState("solving");
      solvePagesBtn.disabled = true;
      try {
        var r = await fetch("/api/capture/solve", { method: "POST" });
        var body = await r.json();
        if (!r.ok) throw new Error(body.detail || r.status);
        updatePageUI(0);
        pollUntilDone(body.capture_id);
      } catch (e) {
        setState("error");
        $("error-text").textContent = "Falha ao resolver: " + (e.message || e);
        show("error-card");
      }
    });

    clearPagesBtn.addEventListener("click", async function () {
      await fetch("/api/capture/pages", { method: "DELETE" });
      updatePageUI(0);
    });

    // estado inicial
    fetch("/api/capture/pages")
      .then(function (r) { return r.json(); })
      .then(function (b) { updatePageUI(b.pages || 0); })
      .catch(function () {});
  }

  async function pollUntilDone(id) {
    for (var i = 0; i < 90; i++) {
      await new Promise(function (res) { setTimeout(res, 700); });
      var s;
      try {
        s = await (await fetch("/api/capture/" + id)).json();
      } catch (e) {
        continue;
      }
      if (["capturing", "processing_image", "extracting_question", "solving"].indexOf(s.status) !== -1) {
        setState(s.status);
      }
      if (s.status === "completed") {
        renderQuestion(s.question);
        renderAnswer(s.result, s.timing);
        setState("completed");
        scrollToResult();
        return;
      }
      if (s.status === "error") {
        $("error-text").textContent = s.error || "erro desconhecido";
        show("error-card");
        setState("error");
        scrollToResult();
        return;
      }
    }
  }

  // Se não há câmera no servidor, arranca já no modo browser.
  (async function autoPickCamera() {
    try {
      var data = await (await fetch("/api/camera/devices")).json();
      var active = (data.active || {}).type;
      if (active === "browser" || !(data.devices || []).length) {
        kindSel.value = "browser";
        updatePickerFields();
      }
    } catch (e) { /* ignora */ }
  })();

  refreshPreview();
  setState("idle");
})();
