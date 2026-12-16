#!/usr/bin/env bash
# instalar.sh — instalador unificado: Alibaba Cloud Token Plan + plugin OpenCode
#
# O que faz:
#   1. Garante um `bl` (Bailian CLI) que EXECUTA nesta máquina. Em sistemas
#      musl (Alpine/postmarketOS) o binário oficial é glibc/Bun e não roda
#      (nem com gcompat); nesse caso instala a via oficial npm (JS puro,
#      requer node>=18.17). Em sistemas glibc/macOS usa o instalador oficial.
#   2. Autentica no Alibaba (OAuth internacional, fluxo "colar a URL de
#      retorno") quando há terminal interativo; sem TTY, instrui o comando.
#   3. Se o OpenCode existir, instala o plugin globalmente em
#      ${XDG_CONFIG_HOME:-~/.config}/opencode/plugins/alibaba-token-plan/
#      (descoberta automática do OpenCode v2 — nada de editar JSON).
#   4. Garante ~/.local/bin no PATH do shell (para o serviço achar o `bl`).
#
# Nada neste script usa caminho absoluto do projeto: tudo é relativo a este
# arquivo (BASH_SOURCE), a $HOME e a $XDG_CONFIG_HOME. A pasta pode ser
# renomeada/movida à vontade; rode de novo para reinstalar/atualizar.
#
# Uso:
#   ./instalar.sh                  instala tudo (autentica se houver TTY)
#   ./instalar.sh --sem-auth       instala tudo, sem o passo OAuth interativo
#   ./instalar.sh --diagnostico    só verifica e imprime o estado (não instala)
#   ./instalar.sh --abrir [-- <args do opencode>]   instala e já abre o OpenCode
#
# Configuração por ambiente (defaults já são os valores corretos usuais):
#   TOKEN_PLAN_MONTHLY_CREDITS (sem default: defina o total do seu plano;
#     inteiro > 0 — inválida falha alto, ausente avisa e instala sem quota)
#   CONSOLE_SITE (international)
#   OFF_NIGHTS_START_HOUR (22)  OFF_NIGHTS_END_HOUR (8)  OFF_NIGHTS_TZ (Asia/Singapore)
#   FREE_QUOTA_PROVIDER (alibaba-token-plan)  BAILIAN_CLI_VERSION (vazio = último do npm)
#   TOKEN_PLAN_NIGHT_DISCOUNT_URL (página oficial do Token Plan)
#   TOKEN_PLAN_FX_URL (câmbio CNY→USD p/ preços do painel)
#   TOKEN_PLAN_ACTIVITY_TTL_S (300)  janela de atividade da TUI (segundos)
#
# Requer: bash e python3. node/npm só na rota npm do `bl` (ver etapa 2).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_SRC="$SCRIPT_DIR/plugin/alibaba-token-plan"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
OPENCODE_CONFIG_DIR="$CONFIG_HOME/opencode"
PLUGIN_DEST="$OPENCODE_CONFIG_DIR/plugins/alibaba-token-plan"

export CONSOLE_SITE="${CONSOLE_SITE:-international}"
export OFF_NIGHTS_START_HOUR="${OFF_NIGHTS_START_HOUR:-22}"
export OFF_NIGHTS_END_HOUR="${OFF_NIGHTS_END_HOUR:-8}"
export OFF_NIGHTS_TZ="${OFF_NIGHTS_TZ:-Asia/Singapore}"
export FREE_QUOTA_PROVIDER="${FREE_QUOTA_PROVIDER:-alibaba-token-plan}"
export TOKEN_PLAN_NIGHT_DISCOUNT_URL="${TOKEN_PLAN_NIGHT_DISCOUNT_URL:-https://www.alibabacloud.com/help/en/model-studio/token-plan-personal-overview}"
export TOKEN_PLAN_FX_URL="${TOKEN_PLAN_FX_URL:-https://api.frankfurter.app/latest?from=CNY&to=USD}"
export TOKEN_PLAN_ACTIVITY_TTL_S="${TOKEN_PLAN_ACTIVITY_TTL_S:-300}"
export PATH="$HOME/.local/bin:$PATH"

SEM_AUTH=0
DIAGNOSTICO=0
ABRIR=0
OPENCODE_ARGS=()

log()  { printf '%s\n' "$*"; }
warn() { printf 'AVISO: %s\n' "$*" >&2; }
fail() { printf 'ERRO: %s\n' "$*" >&2; exit 1; }

# Quota mensal: SEM default — o total depende do plano de cada conta e a API
# do bl não o fornece. Válida = inteiro decimal > 0 (após trim). Definida e
# inválida falha alto em qualquer modo; ausente apenas avisa (uma vez) e a
# instalação segue sem créditos absolutos. QUOTA_LABEL nunca usa a env crua
# (set -u): "<n> créditos" ou "não configurada".
quota_raw="${TOKEN_PLAN_MONTHLY_CREDITS:-}"
quota_trimmed="${quota_raw#"${quota_raw%%[![:space:]]*}"}"
quota_trimmed="${quota_trimmed%"${quota_trimmed##*[![:space:]]}"}"
if [[ -n "$quota_trimmed" ]]; then
  if ! [[ "$quota_trimmed" =~ ^[0-9]+$ ]] || [[ "$quota_trimmed" =~ ^0+$ ]]; then
    fail "TOKEN_PLAN_MONTHLY_CREDITS inválida: '${TOKEN_PLAN_MONTHLY_CREDITS:-}' (use um inteiro > 0: o total do seu plano em créditos; a API não fornece o total)."
  fi
  TOKEN_PLAN_MONTHLY_CREDITS="$quota_trimmed"
  export TOKEN_PLAN_MONTHLY_CREDITS
  QUOTA_LABEL="${quota_trimmed} créditos"
else
  warn "TOKEN_PLAN_MONTHLY_CREDITS não definida: exporte o total do seu plano (ex.: export TOKEN_PLAN_MONTHLY_CREDITS=<total>) no shell que lança o OpenCode e o stats — a API não fornece o total. Sem ela, plugin/stats não exibem créditos absolutos nem gravam snapshots."
  QUOTA_LABEL="não configurada"
fi
unset quota_raw quota_trimmed

# Fuso local efetivo do servidor (só exibição — nunca altera TZ/OFF_NIGHTS_TZ):
# TZ definida ⇒ "<TZ> (<date '+%Z %z'>)", senão o fuso do sistema. A janela
# Off Nights é definida em OFF_NIGHTS_TZ (default Singapura 22:00–08:00) e
# exibida no horário local do servidor.
server_tz_label() {
  if [[ -n "${TZ:-}" ]]; then
    printf '%s (%s)' "$TZ" "$(date '+%Z %z')"
  else
    date '+%Z %z'
  fi
}

usage() {
  cat <<'EOF'
Uso: ./instalar.sh [--sem-auth] [--diagnostico] [--abrir] [-- <args do opencode>]

  (sem flags)      instala dependências, autentica (se houver TTY) e instala o plugin
  --sem-auth       pula o passo OAuth interativo (autenticação depois, mesmo comando)
  --diagnostico    apenas verifica/imprime o estado; não instala nada
  --abrir          ao final abre o OpenCode (args após -- são repassados)
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --sem-auth)    SEM_AUTH=1 ;;
      --diagnostico) DIAGNOSTICO=1 ;;
      --abrir)       ABRIR=1 ;;
      -h|--ajuda)    usage; exit 0 ;;
      --)            shift; OPENCODE_ARGS=("$@"); break ;;
      *) fail "flag desconhecida: $1 (use --ajuda)" ;;
    esac
    shift
  done
}

# ---------------------------------------------------------------------------
# Sondas (JSON: decidir pelo conteúdo — o `bl` sai com código 0 mesmo em erro)
# ---------------------------------------------------------------------------

# imprime "true"/"false" (autenticado segundo `bl auth status`)
bl_authenticated() {
  bl auth status --output json 2>/dev/null | python3 -c '
import json, sys
try:
    print("true" if json.load(sys.stdin).get("authenticated") else "false")
except Exception:
    print("false")
'
}

# imprime fato lido da API: "% usado · renova dd/mm/aaaa" ou "erro: <msg>".
# A API do bl NÃO fornece o total de créditos do plano (só % e reset) —
# a quota em créditos é a configurada via TOKEN_PLAN_MONTHLY_CREDITS;
# esta sonda nunca a inventa.
bl_token_plan_info() {
  BAILIAN_CALLER_TYPE=script BAILIAN_CALLER_NAME=stats-alibaba-instalar \
    bl usage token-plan --console-site "$CONSOLE_SITE" --output json 2>&1 | python3 -c '
import json, sys
from datetime import datetime
try:
    d = json.load(sys.stdin)
except Exception as exc:
    print(f"erro: resposta inválida do bl ({exc})"); raise SystemExit
pct = d.get("per1MonthPercentage")
reset_ms = d.get("per1MonthResetTime")
if isinstance(pct, (int, float)):
    s = f"{pct * 100:.2f}".replace(".", ",")
    if isinstance(reset_ms, (int, float)):
        renovacao = datetime.fromtimestamp(reset_ms / 1000).strftime("%d/%m/%Y")
        print(f"{s}% · renova {renovacao}")
    else:
        print(f"{s}%")
elif d.get("error"):
    err = d.get("error")
    print("erro: " + str(err.get("message", err)) if isinstance(err, dict) else "erro: " + str(err))
else:
    print("erro: sem per1MonthPercentage na resposta")
'
}

# ---------------------------------------------------------------------------
# Etapa 1 — ambiente
# ---------------------------------------------------------------------------

doctor() {
  command -v python3 >/dev/null 2>&1 \
    || fail "python3 não encontrado. Instale python3 e rode de novo (ele é exigido pelos scripts de estatísticas e pelas sondas deste instalador)."
  local ano
  ano="$(date +%Y)"
  if [[ "$ano" -lt 2024 || "$ano" -gt 2030 ]]; then
    warn "Relógio do sistema com ano implausível ($ano). A janela Off Nights é calculada em horário absoluto — ajuste o relógio do servidor."
  fi
}

run_root() {
  if [[ "$(id -u)" -eq 0 ]]; then "$@";
  elif command -v sudo >/dev/null 2>&1; then sudo "$@";
  else fail "preciso de root/sudo para: $*"; fi
}

# ---------------------------------------------------------------------------
# Etapa 2 — `bl` que executa
# ---------------------------------------------------------------------------

bl_runs() { command -v bl >/dev/null 2>&1 && bl --version >/dev/null 2>&1; }

node_ok() {
  # node >= 18.17 (engines do pacote oficial bailian-cli)
  command -v node >/dev/null 2>&1 || return 1
  local v major minor
  v="$(node -v | sed 's/^v//')"
  major="${v%%.*}"; minor="${v#*.}"; minor="${minor%%.*}"
  [[ "$major" -gt 18 || ( "$major" -eq 18 && "$minor" -ge 17 ) ]]
}

ensure_npm() {
  command -v npm >/dev/null 2>&1 && return 0
  log "npm não encontrado; instalando via gerenciador do sistema…"
  if command -v apk >/dev/null 2>&1; then
    run_root apk add --no-cache npm
  elif command -v apt-get >/dev/null 2>&1; then
    run_root apt-get update
    run_root apt-get install -y npm
  else
    fail "sem npm e sem apk/apt-get para instalá-lo. Instale node>=18.17 (com npm) e rode de novo."
  fi
}

install_bl_npm() {
  ensure_npm
  # Se existe um `bl` quebrado (ex.: binário glibc em sistema musl), o npm se
  # recusa a sobrescrever o symlink. Remover só os symlinks — o resto fica.
  if ! bl_runs; then
    rm -f "$HOME/.local/bin/bl" "$HOME/.local/bin/bailian"
  fi
  local spec="bailian-cli"
  [[ -n "${BAILIAN_CLI_VERSION:-}" ]] && spec="bailian-cli@${BAILIAN_CLI_VERSION}"
  log "Instalando o Bailian CLI via npm (${spec}, prefixo ~/.local)…"
  # postinstall do pacote = sync de wiki (2,3 MB) — não é necessário às stats
  # e nunca bloqueia; se a sua versão do npm a bloquear, tudo bem.
  npm install -g --prefix "$HOME/.local" "$spec"
}

install_bl_binary() {
  log "Instalando o Bailian CLI pelo instalador oficial (binário)…"
  # BAILIAN_SKIP_SKILL_INIT=1: skills de agente não são necessárias às stats.
  BAILIAN_SKIP_SKILL_INIT=1 bash -c 'curl -fsSL https://bailian.aliyun.com/cli/install.sh | bash'
}

install_bl() {
  if bl_runs; then
    log "bl já funciona: $(bl --version 2>/dev/null | head -n 1)"
    return 0
  fi
  if node_ok; then
    install_bl_npm
  else
    install_bl_binary
  fi
  bl_runs || fail "'bl' continua sem executar após a instalação. Em sistema musl (Alpine), instale node>=18.17 e rode de novo (a rota npm não depende de glibc)."
  log "bl instalado: $(bl --version 2>/dev/null | head -n 1)"
}

# ---------------------------------------------------------------------------
# Etapa 3 — autenticação OAuth (fluxo "colar a URL de retorno", embutido)
# ---------------------------------------------------------------------------

oauth_paste() {
  [[ -n "${CONSOLE_SITE:-}" ]] || fail "CONSOLE_SITE vazio."
  if [[ ! -r /dev/tty ]]; then
    warn "Sem TTY interativo: a autenticação OAuth precisa ser feita no seu terminal. Rode: ./instalar.sh"
    return 1
  fi
  local tmp_dir fifo child_pid=""
  tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/stats-alibaba-oauth.XXXXXX")"
  fifo="$tmp_dir/callback"
  mkfifo "$fifo"

  log "Iniciando login OAuth (site $CONSOLE_SITE)."
  log "Abra no navegador a URL de autorização exibida pelo bl (ela também aparece abaixo)."
  log "Depois de autorizar, cole aqui a URL completa http://127.0.0.1:... e pressione Enter."

  # Abre as duas pontas do FIFO para o bl poder imprimir a URL antes da colagem.
  exec 3<>"$fifo"
  BAILIAN_CALLER_TYPE=script BAILIAN_CALLER_NAME=stats-alibaba-instalar \
    bl auth login --oauth --no-browser --console-site "$CONSOLE_SITE" <"$fifo" &
  child_pid=$!
  exec 3>&-
  # shellcheck disable=SC2064
  trap "kill '$child_pid' 2>/dev/null; rm -rf '$tmp_dir'" EXIT

  local callback=""
  IFS= read -r -p $'\nCole a URL de retorno completa e pressione Enter: ' callback </dev/tty || true
  trap - EXIT
  if [[ "$callback" != http://127.0.0.1:* ]]; then
    kill "$child_pid" 2>/dev/null || true
    wait "$child_pid" 2>/dev/null || true
    rm -rf "$tmp_dir"
    warn "URL de retorno inválida (não começa com http://127.0.0.1); login OAuth cancelado. Rode de novo quando puder."
    return 1
  fi
  printf '%s\n' "$callback" >"$fifo"
  unset callback
  wait "$child_pid"; local rc=$?
  rm -rf "$tmp_dir"
  [[ $rc -eq 0 ]] || { warn "O login OAuth retornou erro (código $rc)."; return 1; }
  log "Login OAuth concluído."
}

ensure_auth() {
  # Retorna 0 autenticado; 1 pendente (imprime o motivo). Nunca aborta a instalação.
  if [[ "$(bl_authenticated)" == "true" ]]; then
    log "Autenticação: OK (Token Plan, lido da API: $(bl_token_plan_info))"
    return 0
  fi
  if [[ "$SEM_AUTH" -eq 1 ]]; then
    warn "Autenticação pendente (--sem-auth). Para autenticar: ./instalar.sh"
    return 1
  fi
  oauth_paste || return 1
  if [[ "$(bl_authenticated)" == "true" ]]; then
    log "Autenticação: OK (Token Plan, lido da API: $(bl_token_plan_info))"
    return 0
  fi
  warn "A autenticação não foi confirmada pelo bl. Tente de novo com ./instalar.sh"
  return 1
}

# ---------------------------------------------------------------------------
# Etapa 4 — plugin no OpenCode (se ele existir)
# ---------------------------------------------------------------------------

install_plugin() {
  if ! command -v opencode >/dev/null 2>&1; then
    warn "OpenCode não encontrado no PATH; o plugin NÃO foi instalado. Instale o OpenCode e rode ./instalar.sh de novo."
    return 1
  fi
  [[ -f "$PLUGIN_SRC/index.js" && -f "$PLUGIN_SRC/tui.tsx" && -f "$PLUGIN_SRC/rpc.js" ]] \
    || fail "Fonte do plugin não encontrada em: $PLUGIN_SRC (rode o instalador a partir da pasta do projeto)."
  log "OpenCode detectado: $(opencode --version 2>/dev/null | head -n 1)"
  mkdir -p "$PLUGIN_DEST"
  cp "$PLUGIN_SRC/index.js" "$PLUGIN_SRC/tui.tsx" "$PLUGIN_SRC/rpc.js" "$PLUGIN_DEST/"
  chmod 644 "$PLUGIN_DEST/index.js" "$PLUGIN_DEST/tui.tsx" "$PLUGIN_DEST/rpc.js"
  log "Plugin instalado em: $PLUGIN_DEST"
  log "Ele é descoberto automaticamente (OpenCode v2). Confira com: opencode plugin list"
}

ensure_path() {
  local profile marker line
  marker="# stats-alibaba PATH"
  line="export PATH=\"\$HOME/.local/bin:\$PATH\""
  case "${SHELL:-}" in
    */zsh)  profile="$HOME/.zshrc" ;;
    */bash) profile="$HOME/.bashrc" ;;
    *)      profile="$HOME/.profile" ;;
  esac
  [[ -d "$profile" ]] && { warn "$profile é um diretório; adicione \$HOME/.local/bin ao PATH manualmente."; return 0; }
  touch "$profile" 2>/dev/null || { warn "Não consegui escrever $profile; adicione \$HOME/.local/bin ao PATH manualmente."; return 0; }
  if ! grep -Fqx "$marker" "$profile"; then
    printf '\n%s\n%s\n' "$marker" "$line" >>"$profile"
    log "PATH: \$HOME/.local/bin adicionado em $profile (vale para terminais novos)."
  fi
}

# ---------------------------------------------------------------------------
# Modo diagnóstico (não instala nada)
# ---------------------------------------------------------------------------

diagnostico() {
  doctor
  log "=== Diagnóstico (stats-alibaba) ==="
  log "Pasta do projeto : $SCRIPT_DIR"
  log "Config OpenCode  : $OPENCODE_CONFIG_DIR"
  if bl_runs; then log "bl               : $(bl --version 2>/dev/null | head -n 1) ($(command -v bl))";
  else log "bl               : NÃO executa (ausente ou incompatível — rode ./instalar.sh)"; fi
  if command -v opencode >/dev/null 2>&1; then log "OpenCode         : $(opencode --version 2>/dev/null | head -n 1) ($(command -v opencode))";
  else log "OpenCode         : não encontrado no PATH"; fi
  if [[ -f "$PLUGIN_DEST/tui.tsx" ]]; then log "Plugin instalado : sim ($PLUGIN_DEST)";
  else log "Plugin instalado : não"; fi
  if bl_runs; then
    log "Autenticado      : $(bl_authenticated)"
    log "Token Plan (API) : $(bl_token_plan_info)"
    log "Quota configurada: ${QUOTA_LABEL} (TOKEN_PLAN_MONTHLY_CREDITS; a API não fornece o total)"
  fi
  log "Fuso do servidor : $(server_tz_label)"
  log "                  Janela Off Nights definida em OFF_NIGHTS_TZ (default Singapura 22:00–08:00), exibida no horário local do servidor."
  if bl_runs && [[ "$(bl_authenticated)" == "true" && -x "$SCRIPT_DIR/alibaba-token-stats.sh" ]]; then
    if [[ -n "${TOKEN_PLAN_MONTHLY_CREDITS:-}" ]]; then
      log ""
      log "=== Relatório completo (alibaba-token-stats.sh) ==="
      "$SCRIPT_DIR/alibaba-token-stats.sh"
    else
      log "Relatório completo: indisponível sem TOKEN_PLAN_MONTHLY_CREDITS (exporte o total do seu plano e rode ./alibaba-token-stats.sh)."
    fi
  fi
}

# ---------------------------------------------------------------------------

main() {
  parse_args "$@"
  log "=== stats-alibaba: instalação unificada ==="
  log "Quota configurada: ${QUOTA_LABEL} (env TOKEN_PLAN_MONTHLY_CREDITS; a API do bl não fornece o total — % e renovação vêm da conta) | Site: ${CONSOLE_SITE} | Off Nights: ${OFF_NIGHTS_START_HOUR}:00–${OFF_NIGHTS_END_HOUR}:00 (${OFF_NIGHTS_TZ}) | Free quota: ${FREE_QUOTA_PROVIDER} | Fuso local do servidor: $(server_tz_label)"
  log ""

  if [[ "$DIAGNOSTICO" -eq 1 ]]; then
    diagnostico
    exit 0
  fi

  doctor

  local auth_status="pendente" plugin_status="não instalado"
  install_bl
  ensure_auth && auth_status="OK" || true
  install_plugin && plugin_status="instalado" || true
  ensure_path

  log ""
  log "=== Resumo ==="
  log "bl (Bailian CLI) : OK ($(bl --version 2>/dev/null | head -n 1))"
  log "Autenticação     : $auth_status"
  log "Plugin OpenCode  : $plugin_status"
  if [[ "$auth_status" != "OK" ]]; then
    log "PENDENTE: autenticação — rode ./instalar.sh num terminal interativo e cole a URL de retorno do navegador."
  fi
  if [[ "$plugin_status" != "instalado" ]]; then
    log "PENDENTE: plugin — instale o OpenCode, adicione-o ao PATH e rode ./instalar.sh de novo."
  fi
  log "Confira o plugin com: opencode plugin list"
  log "Abra o OpenCode normalmente; se o rodapé disser 'bl indisponível', feche e reabra-o a partir de um terminal novo (PATH) ou use /reload."
  log "Relatório detalhado quando quiser: ./alibaba-token-stats.sh"

  if [[ "$ABRIR" -eq 1 ]]; then
    command -v opencode >/dev/null 2>&1 || fail "--abrir pedido, mas o OpenCode não está no PATH."
    log ""
    log "Abrindo o OpenCode…"
    exec opencode "${OPENCODE_ARGS[@]}"
  fi
}

main "$@"
