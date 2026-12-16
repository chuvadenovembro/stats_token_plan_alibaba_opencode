#!/usr/bin/env bash
set -euo pipefail

# Predict monthly Token Plan usage from the live monthly quota ratio and local
# snapshots collected each time this script runs. No model API calls are made.
# The OpenCode plugin server maintains the same snapshot file while running,
# so history also grows between runs of this script.
# TOKEN_PLAN_MONTHLY_CREDITS (integer > 0, no default) is required: the bl
# API does not provide the plan total. Missing/invalid fails before any bl
# call or snapshot; the Python check below is a second guard.

command -v bl >/dev/null 2>&1 || {
  echo "Erro: 'bl' não está instalado ou não está no PATH." >&2
  exit 127
}
command -v python3 >/dev/null 2>&1 || {
  echo "Erro: este script precisa de python3." >&2
  exit 127
}

monthly_quota="${TOKEN_PLAN_MONTHLY_CREDITS:-}"
console_site="${CONSOLE_SITE:-international}"
state_home="${XDG_STATE_HOME:-${HOME:?HOME não definido}/.local/state}"
state_file="$state_home/alibaba-token-plan/usage-history.json"

# Validate the quota in the shell, before calling bl: integer > 0 (after
# trim). Missing/invalid ⇒ fail naming the env, no snapshot, no bl call.
quota_trimmed="${monthly_quota#"${monthly_quota%%[![:space:]]*}"}"
quota_trimmed="${quota_trimmed%"${quota_trimmed##*[![:space:]]}"}"
if ! [[ "$quota_trimmed" =~ ^[0-9]+$ ]] || [[ "$quota_trimmed" =~ ^0+$ ]]; then
  echo "Erro: TOKEN_PLAN_MONTHLY_CREDITS ausente ou inválida ('${TOKEN_PLAN_MONTHLY_CREDITS:-}'); defina o total do seu plano (inteiro > 0) — a API não fornece o total." >&2
  exit 1
fi
monthly_quota="$quota_trimmed"
unset quota_trimmed

usage_json="$(BAILIAN_CALLER_TYPE=script BAILIAN_CALLER_NAME=stats-alibaba-stats \
  bl usage token-plan --console-site "$console_site" --output json)"

TOKEN_PLAN_USAGE_JSON="$usage_json" \
TOKEN_PLAN_MONTHLY_CREDITS="$monthly_quota" \
TOKEN_PLAN_STATE_FILE="$state_file" \
python3 - <<'PY'
import json
import os
import sys
import tempfile
import calendar
from datetime import datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from pathlib import Path


def fail(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


try:
    data = json.loads(os.environ["TOKEN_PLAN_USAGE_JSON"])
except Exception as exc:
    fail(f"Não foi possível interpretar a resposta do bl: {exc}")

ratio_value = data.get("per1MonthPercentage")
if ratio_value is None or data.get("hasQuotaData") is False:
    fail("A API não retornou dados de uso mensal para esta conta.")

try:
    quota = Decimal(os.environ["TOKEN_PLAN_MONTHLY_CREDITS"])
    ratio = Decimal(str(ratio_value))
except (InvalidOperation, KeyError):
    fail("Quota mensal inválida; ajuste TOKEN_PLAN_MONTHLY_CREDITS.")
if quota <= 0 or ratio < 0 or ratio > 1:
    fail("A API retornou uma quota ou percentual fora do intervalo esperado.")

now = datetime.now().astimezone()
reset_ms = data.get("per1MonthResetTime")
if reset_ms is None:
    fail("A API não retornou o horário de renovação do ciclo.")
reset = datetime.fromtimestamp(int(reset_ms) / 1000).astimezone()
if reset <= now:
    fail("O horário de renovação retornado já passou; confira a região e a sessão do bl.")


def previous_month(value):
    year, month = value.year, value.month - 1
    if month == 0:
        year, month = year - 1, 12
    day = min(value.day, calendar.monthrange(year, month)[1])
    return value.replace(year=year, month=month, day=day)


cycle_start_estimate = previous_month(reset)
seconds_left = Decimal(str((reset - now).total_seconds()))
days_left = seconds_left / Decimal(86400)
elapsed_days_estimate = max(
    Decimal("0.05"), Decimal(str((now - cycle_start_estimate).total_seconds())) / Decimal(86400)
)
used = (quota * ratio).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
remaining = (quota - used).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
reserve = (quota * Decimal("0.20")).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
used_pct = (ratio * 100).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
remaining_ratio = max(Decimal("0"), Decimal("1") - ratio)
remaining_pct = (remaining_ratio * 100).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)


def br(value, places=2):
    value = Decimal(value).quantize(Decimal("1").scaleb(-places), rounding=ROUND_HALF_UP)
    return f"{value:,.{places}f}".replace(",", "_").replace(".", ",").replace("_", ".")


color_enabled = sys.stdout.isatty() and "NO_COLOR" not in os.environ and os.environ.get("TERM") != "dumb"
if color_enabled:
    GREEN, YELLOW, RED, CYAN, DIM, BOLD, RESET = (
        "\033[92m", "\033[93m", "\033[91m", "\033[96m", "\033[2m", "\033[1m", "\033[0m"
    )
else:
    GREEN = YELLOW = RED = CYAN = DIM = BOLD = RESET = ""


def color_for_ratio(value, green_max=Decimal("0.50"), yellow_max=Decimal("0.80")):
    if value < green_max:
        return GREEN
    if value < yellow_max:
        return YELLOW
    return RED


balance_color = color_for_ratio(ratio)


def bar(value, color, width=24):
    value = max(Decimal("0"), min(Decimal("1"), Decimal(value)))
    filled = int((value * width).quantize(Decimal("1"), rounding=ROUND_HALF_UP))
    return f"{color}{'█' * filled}{'░' * (width - filled)}{RESET}"


# Save only numeric usage snapshots. No API keys, model prompts, or source code
# are written. A snapshot is useful only within the same monthly cycle/quota.
state_path = Path(os.environ["TOKEN_PLAN_STATE_FILE"])
try:
    old_state = json.loads(state_path.read_text()) if state_path.exists() else {}
except (OSError, json.JSONDecodeError):
    old_state = {}
all_snapshots = old_state.get("snapshots", [])
reset_key = str(int(reset.timestamp() * 1000))
quota_key = str(quota)
cycle_snapshots = [
    item for item in all_snapshots
    if item.get("reset") == reset_key and item.get("quota") == quota_key
]
timestamp = now.timestamp()
current_snapshot = {
    "timestamp": timestamp,
    "reset": reset_key,
    "quota": quota_key,
    "used": str(used),
}

previous = max(
    (item for item in cycle_snapshots if float(item.get("timestamp", 0)) < timestamp),
    key=lambda item: float(item.get("timestamp", 0)),
    default=None,
)

# Avoid polluting the history with duplicate runs unless usage actually changed.
if previous is None or used != Decimal(previous.get("used", "-1")) or timestamp - float(previous["timestamp"]) >= 900:
    all_snapshots.append(current_snapshot)
all_snapshots = [
    item for item in all_snapshots
    if float(item.get("timestamp", 0)) >= timestamp - 90 * 86400
]
all_snapshots = all_snapshots[-500:]

state_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
try:
    os.chmod(state_path.parent, 0o700)
except OSError:
    pass
state_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
fd, temp_name = tempfile.mkstemp(prefix="usage-history.", dir=state_path.parent)
try:
    with os.fdopen(fd, "w") as file:
        json.dump({"snapshots": all_snapshots}, file)
        file.write("\n")
    os.chmod(temp_name, 0o600)
    os.replace(temp_name, state_path)
finally:
    if os.path.exists(temp_name):
        os.unlink(temp_name)

# Prefer an observed rate across local snapshots, covering up to seven days.
# Until enough history exists, estimate the rate from cycle start to now.
baseline = None
if previous is not None:
    cutoff = timestamp - 7 * 86400
    candidates = [item for item in cycle_snapshots if float(item.get("timestamp", 0)) <= cutoff]
    if candidates:
        baseline = max(candidates, key=lambda item: float(item["timestamp"]))
    else:
        baseline = min(cycle_snapshots, key=lambda item: float(item.get("timestamp", timestamp)))

pace_source = "média estimada desde o início do ciclo"
pace_days = elapsed_days_estimate
if baseline is not None:
    interval_days = Decimal(str(timestamp - float(baseline["timestamp"]))) / Decimal(86400)
    delta = used - Decimal(baseline["used"])
    if interval_days >= Decimal("0.25") and delta >= 0:
        daily_pace = delta / interval_days
        pace_days = interval_days
        pace_source = f"ritmo observado em {br(interval_days, 1)} dias de medições locais"
    else:
        daily_pace = used / elapsed_days_estimate
else:
    daily_pace = used / elapsed_days_estimate

daily_target = max(Decimal("0"), remaining - reserve) / days_left

# Consumo nas últimas 24 h — mesma regra do servidor do plugin:
# interpolação linear do `used` no instante timestamp-86400
# entre os snapshots do ciclo que o cercam; sem snapshot de um dos lados,
# bracket >7 d ou delta < 0 ⇒ None.
consumed_24h = None
cutoff_24 = timestamp - 86400
lo_24 = None
hi_24 = None
for item in sorted(cycle_snapshots, key=lambda i: float(i.get("timestamp", 0))):
    at_24 = float(item.get("timestamp", 0))
    if at_24 <= cutoff_24:
        lo_24 = item
    if at_24 >= cutoff_24 and hi_24 is None:
        hi_24 = item
if lo_24 is not None and hi_24 is not None:
    lo_at = float(lo_24["timestamp"])
    hi_at = float(hi_24["timestamp"])
    span_24 = hi_at - lo_at
    if span_24 <= 7 * 86400:
        if span_24 == 0:
            used_at_cutoff = Decimal(lo_24["used"])
        else:
            used_at_cutoff = Decimal(lo_24["used"]) + (
                Decimal(hi_24["used"]) - Decimal(lo_24["used"])
            ) * Decimal(str(cutoff_24 - lo_at)) / Decimal(str(span_24))
        delta_24 = used - used_at_cutoff
        if delta_24 >= 0:
            consumed_24h = delta_24

week_days = min(Decimal("7"), days_left)
weekly_target = daily_target * week_days
weekly_pace = daily_pace * week_days
projected_used = used + daily_pace * days_left
projected_remaining = quota - projected_used
exhaustion_days = remaining / daily_pace if daily_pace > 0 else None

if projected_remaining < 0:
    forecast_color = RED
    forecast_status = "CRÍTICO: neste ritmo, os créditos acabam antes da renovação."
elif projected_remaining < reserve:
    forecast_color = YELLOW
    forecast_status = "ATENÇÃO: a projeção deixa menos de 20% da quota como reserva."
else:
    forecast_color = GREEN
    forecast_status = "CONFORTÁVEL: a projeção preserva pelo menos 20% da quota."

if daily_pace <= daily_target:
    pace_color, pace_status = GREEN, "dentro do ritmo confortável"
elif daily_pace <= daily_target * Decimal("1.25"):
    pace_color, pace_status = YELLOW, "ligeiramente acima do ritmo recomendado"
else:
    pace_color, pace_status = RED, "acima do ritmo recomendado; reduza o consumo"

print(f"{BOLD}{CYAN}Alibaba Cloud Token Plan — previsão do ciclo{RESET}")
print(f"Ciclo: {cycle_start_estimate:%d/%m/%Y} (início estimado) → {reset:%d/%m/%Y %H:%M %Z}")
print(f"Tempo: cerca de {br(elapsed_days_estimate, 1)} dias decorridos; {br(days_left, 1)} dias restantes")
print()
print(f"{BOLD}QUOTA MENSAL{RESET}")
print(f"Usados:      {balance_color}{br(used)} créditos ({br(used_pct)}%){RESET}")
print(f"Disponíveis: {balance_color}{br(remaining)} de {br(quota)} créditos ({br(remaining_pct)}%){RESET}")
print(f"Saldo:       {bar(remaining_ratio, balance_color)}")
print()
print(f"{BOLD}RITMO DIÁRIO{RESET} — recomendação para manter 20% de reserva")
print(f"Sugestão: até {br(daily_target)} créditos/dia | Ritmo atual: {br(daily_pace)} créditos/dia")
print(f"{bar(daily_pace / daily_target if daily_target else Decimal('1'), pace_color)}  {pace_color}{pace_status}{RESET}")
print()
print(f"{BOLD}ÚLTIMAS 24H{RESET}")
if consumed_24h is None:
    print(f"{DIM}Indisponível: sem snapshots que cercam o instante de 24 h atrás no ciclo atual.{RESET}")
else:
    if daily_target <= 0:
        c24_color = RED if consumed_24h > 0 else GREEN
        c24_ratio = Decimal("1") if consumed_24h > 0 else Decimal("0")
    elif consumed_24h <= daily_target:
        c24_color, c24_ratio = GREEN, consumed_24h / daily_target
    elif consumed_24h <= daily_target * Decimal("1.25"):
        c24_color, c24_ratio = YELLOW, consumed_24h / daily_target
    else:
        c24_color, c24_ratio = RED, consumed_24h / daily_target
    print(f"Consumo (24h): {br(consumed_24h)} créditos | meta/dia: {br(daily_target)} créditos")
    print(f"{bar(c24_ratio, c24_color)}")
print()
print(f"{BOLD}PRÓXIMOS 7 DIAS{RESET}")
print(f"Orçamento confortável: até {br(weekly_target)} créditos")
print(f"Projeção neste ritmo:  {br(weekly_pace)} créditos")
print(f"{bar(weekly_pace / weekly_target if weekly_target else Decimal('1'), pace_color)}")
print()
print(f"{BOLD}PREVISÃO ATÉ A RENOVAÇÃO{RESET}")
print(f"Consumo total projetado: {br(projected_used)} de {br(quota)} créditos")
if projected_remaining >= 0:
    print(f"Saldo projetado na renovação: {br(projected_remaining)} créditos")
else:
    print(f"Déficit projetado: {br(-projected_remaining)} créditos")
if exhaustion_days is not None and exhaustion_days <= days_left:
    exhaustion_date = now + timedelta(seconds=float(exhaustion_days * Decimal(86400)))
    print(f"Esgotamento estimado: em {br(exhaustion_days, 1)} dias ({exhaustion_date:%d/%m/%Y})")
print(f"{forecast_color}{BOLD}{forecast_status}{RESET}")
print()
print(f"{DIM}Ritmo usado: {pace_source}. O endpoint não fornece histórico diário; os snapshots locais melhoram a previsão nas próximas execuções.{RESET}")
print(f"{DIM}Histórico local sem credenciais: {state_path}{RESET}")
PY
