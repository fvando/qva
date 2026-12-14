"""Presets de fornecedores LLM conhecidos (TASK-018).

Dados puros — nenhuma lógica de rede aqui. Serve só para a UI oferecer uma
escolha simples ("OpenRouter", "Ollama local", "Outro") em vez de o
utilizador ter de saber de cor o `base_url` de cada serviço. Continua sem
acoplar o `HttpLLMClient` a nenhum fornecedor: qualquer preset pode ser
substituído por "custom" com um `base_url` arbitrário.
"""

from __future__ import annotations

from pydantic import BaseModel


class LLMProviderPreset(BaseModel):
    id: str
    label: str
    base_url: str
    requires_key: bool
    paid: bool
    """Indicativo para a UI (ex. mostrar "$"). Não afeta o comportamento."""
    default_model: str = ""
    """Sugestão de modelo a pré-preencher ao trocar para este fornecedor
    (vazio = mantém o modelo ativo). Só é um ponto de partida — o utilizador
    pode trocar depois no seletor de modelo."""


PROVIDER_PRESETS: list[LLMProviderPreset] = [
    LLMProviderPreset(
        id="openrouter",
        label="OpenRouter (cloud)",
        base_url="https://openrouter.ai/api",
        requires_key=True,
        paid=True,
    ),
    LLMProviderPreset(
        id="claude_openrouter",
        label="Claude via OpenRouter (cloud)",
        base_url="https://openrouter.ai/api",
        requires_key=True,
        paid=True,
        default_model="anthropic/claude-sonnet-4.5",
    ),
    LLMProviderPreset(
        id="openai",
        label="OpenAI (cloud)",
        base_url="https://api.openai.com",
        requires_key=True,
        paid=True,
        default_model="gpt-4o-mini",
    ),
    LLMProviderPreset(
        id="ollama_local",
        label="Ollama (localhost)",
        base_url="http://localhost:11434",
        requires_key=False,
        paid=False,
    ),
    LLMProviderPreset(
        id="ollama_docker",
        label="Ollama (Docker host)",
        base_url="http://host.docker.internal:11434",
        requires_key=False,
        paid=False,
    ),
    LLMProviderPreset(
        id="custom",
        label="Outro (URL personalizado)",
        base_url="",
        requires_key=False,
        paid=False,
    ),
]

_BY_ID = {p.id: p for p in PROVIDER_PRESETS}


def get_preset(provider_id: str) -> LLMProviderPreset | None:
    return _BY_ID.get(provider_id)
