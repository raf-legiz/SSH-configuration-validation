#!/usr/bin/env bash
# ==============================================================================
#  RAF F2B Manager — меню для установки и обслуживания fail2ban-rs (Ubuntu)
#  Запуск:  bash ~/RAF/raf-f2b.sh      (от обычного пользователя, не от root)
#  Команды, которым нужны права, выполняются через sudo.
#  Управление: стрелки ↑/↓ + Enter, цифры (быстрый переход), q или й — выход.
#  Источник: статья про fail2ban-rs и ТЗ «RAF F2B Manager».
# ==============================================================================

set -u
set -o pipefail

VERSION="1.1.0"
APP_NAME="RAF F2B Manager"

# ------------------------------------------------------------------------------
#  Константы и пути
# ------------------------------------------------------------------------------
RAF_DIR="${RAF_DIR:-$HOME/RAF}"
SCRIPT_NAME="raf-f2b.sh"
BACKUP_DIR="$RAF_DIR/backup"
LOG_FILE="$RAF_DIR/raf-f2b.log"
STATE_FILE="$RAF_DIR/.state"
INSTALLER="$RAF_DIR/install.sh"
INSTALL_URL="https://raw.githubusercontent.com/aejimmi/fail2ban-rs/main/scripts/install.sh"

F2B_BIN="/usr/local/bin/fail2ban-rs"
F2B_SERVICE="fail2ban-rs"
F2B_CONF_DIR="/etc/fail2ban-rs"
F2B_CONF="$F2B_CONF_DIR/config.toml"
F2B_CONFD="$F2B_CONF_DIR/config.d"
F2B_STATE_DIR="/var/lib/fail2ban-rs"
F2B_NFT_TABLE="inet fail2ban-rs"

TOOLS_CMD=(curl nft jq less)
TOOLS_PKG=(curl nftables jq less ca-certificates)

SELF_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
CLIENT_IP="${SSH_CLIENT:-}"
CLIENT_IP="${CLIENT_IP%% *}"

SUDO=""
if [ "$(id -u)" -ne 0 ]; then SUDO="sudo"; fi

mkdir -p "$RAF_DIR" "$BACKUP_DIR" 2>/dev/null
chmod 700 "$RAF_DIR" 2>/dev/null
touch "$LOG_FILE" "$STATE_FILE" 2>/dev/null

# ------------------------------------------------------------------------------
#  Запуск через «curl ... | bash»: ввод с клавиатуры занят самим скриптом,
#  поэтому сохраняем его в ~/RAF и перезапускаем уже с настоящим терминалом.
# ------------------------------------------------------------------------------
SCRIPT_URL="${RAF_SCRIPT_URL:-https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/raf-2ban.sh}"
if [ ! -t 0 ]; then
  if ( : </dev/tty ) 2>/dev/null && command -v curl >/dev/null 2>&1; then
    if curl -fsSL "$SCRIPT_URL" -o "$RAF_DIR/$SCRIPT_NAME.tmp" && bash -n "$RAF_DIR/$SCRIPT_NAME.tmp" 2>/dev/null; then
      mv -f -- "$RAF_DIR/$SCRIPT_NAME.tmp" "$RAF_DIR/$SCRIPT_NAME"
      chmod 700 "$RAF_DIR/$SCRIPT_NAME"
      exec bash "$RAF_DIR/$SCRIPT_NAME" </dev/tty
    fi
    rm -f -- "$RAF_DIR/$SCRIPT_NAME.tmp"
    echo "Не удалось скачать скрипт: $SCRIPT_URL" >&2
    exit 1
  fi
  echo "Нужен терминал и curl. Скачайте и запустите так:" >&2
  echo "  curl -fsSL $SCRIPT_URL -o ~/raf-f2b.sh && bash ~/raf-f2b.sh" >&2
  exit 1
fi

# ------------------------------------------------------------------------------
#  ОФОРМЛЕНИЕ  (весь внешний вид собран здесь; меняется одним блоком)
# ------------------------------------------------------------------------------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RST=$'\e[0m'; C_BLD=$'\e[1m'; C_DIM=$'\e[2m'
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_CYN=$'\e[36m'
  C_INV=$'\e[7m'
else
  C_RST=""; C_BLD=""; C_DIM=""; C_RED=""; C_GRN=""; C_YEL=""; C_CYN=""
  C_INV=""
fi

# Без UTF-8 длина русских строк считается в байтах и рамка «ползёт».
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
  *UTF-8*|*utf8*|*UTF8*) ;;
  *) locale -a 2>/dev/null | grep -qi 'c\.utf' && export LC_ALL=C.UTF-8 ;;
esac

case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
  *UTF-8*|*utf8*|*UTF8*) UTF=1 ;;
  *) UTF=0 ;;
esac

if [ "$UTF" -eq 1 ]; then
  B_TL="╔"; B_TR="╗"; B_BL="╚"; B_BR="╝"; B_H="═"; B_V="║"
  B_ML="╠"; B_MR="╣"; B_MT="╦"; B_MB="╩"
  T_TL="┌"; T_TR="┐"; T_BL="└"; T_BR="┘"; T_H="─"; T_V="│"
  T_ML="├"; T_MR="┤"; T_MT="┬"; T_MB="┴"; T_X="┼"
  S_OK="✔"; S_NO="○"; S_ON="█"; S_OFF="░"; S_PTR="▶"
else
  B_TL="+"; B_TR="+"; B_BL="+"; B_BR="+"; B_H="="; B_V="|"
  B_ML="+"; B_MR="+"; B_MT="+"; B_MB="+"
  T_TL="+"; T_TR="+"; T_BL="+"; T_BR="+"; T_H="-"; T_V="|"
  T_ML="+"; T_MR="+"; T_MT="+"; T_MB="+"; T_X="+"
  S_OK="v"; S_NO="o"; S_ON="#"; S_OFF="-"; S_PTR=">"
fi

LW=42   # ширина левой панели (меню)
RW=33   # ширина правой панели (чек-лист)
FW=$((LW + 1 + RW))   # полная ширина внутри рамки

rep() { # rep СИМВОЛ N
  local i s=""
  for ((i = 0; i < $2; i++)); do s+="$1"; done
  printf '%s' "$s"
}
strip_ansi() { printf '%s' "$1" | sed $'s/\x1b\\[[0-9;]*m//g'; }
vlen() { local s; s="$(strip_ansi "$1")"; printf '%s' "${#s}"; }
padr() { # padr ТЕКСТ ШИРИНА — дополняет пробелами справа
  local n; n="$(vlen "$1")"
  local pad=$(($2 - n)); ((pad < 0)) && pad=0
  printf '%s%*s' "$1" "$pad" ''
}
trunc() { # trunc ТЕКСТ МАКС
  local t="$1" m="$2"
  if ((${#t} > m)); then printf '%s…' "${t:0:$((m - 1))}"; else printf '%s' "$t"; fi
}

ui_ok()   { printf ' %s[ OK ]%s %s\n'  "$C_GRN" "$C_RST" "$*"; }
ui_warn() { printf ' %s[ !! ]%s %s\n'  "$C_YEL" "$C_RST" "$*"; }
ui_err()  { printf ' %s[ ERR ]%s %s\n' "$C_RED" "$C_RST" "$*"; }
ui_info() { printf ' %s[ .. ]%s %s\n'  "$C_CYN" "$C_RST" "$*"; }
ui_hint() { printf '        %s%s%s\n'   "$C_DIM" "$*" "$C_RST"; }
ui_cmd()  { printf '        %s$ %s%s\n' "$C_DIM" "$*" "$C_RST"; }
ui_line() { printf ' %s%s%s\n' "$C_DIM" "$(rep "$T_H" 60)" "$C_RST"; }
ui_title() {
  echo
  printf ' %s%s%s\n' "$C_BLD$C_CYN" "$1" "$C_RST"
  ui_line
}
ui_pause() { printf '\n %sНажмите Enter, чтобы продолжить...%s' "$C_DIM" "$C_RST"; read -r _ || exit 0; }
ui_screen() { # заголовок экрана в рамке
  clear 2>/dev/null || printf '\n'
  printf '%s%s%s%s\n' "$C_CYN" "$B_TL" "$(rep "$B_H" "$FW")" "$B_TR$C_RST"
  printf '%s%s%s %s%s%s%s\n' "$C_CYN" "$B_V" "$C_RST" "$C_BLD" "$(padr "$1" $((FW - 1)))" "$C_RST" "$C_CYN$B_V$C_RST"
  printf '%s%s%s%s\n' "$C_CYN" "$B_BL" "$(rep "$B_H" "$FW")" "$B_BR$C_RST"
}

ask_yn() { # ask_yn "Вопрос" y|n  -> 0 да, 1 нет
  local q="$1" def="${2:-y}" hint ans
  if [ "$def" = "y" ]; then hint="[Y/n]"; else hint="[y/N]"; fi
  while true; do
    printf ' %s?%s %s %s ' "$C_YEL" "$C_RST" "$q" "$hint"
    read -r ans || exit 0
    ans="${ans:-$def}"
    case "${ans,,}" in
      y|yes|д|да) return 0 ;;
      n|no|н|нет) return 1 ;;
      *) ui_warn "Ответьте y (да) или n (нет)." ;;
    esac
  done
}

VAL=""
ask_value() { # ask_value "Вопрос" "по умолчанию" ВАЛИДАТОР "Текст ошибки"
  local q="$1" def="$2" validator="${3:-}" errmsg="${4:-Неверное значение.}" ans
  while true; do
    if [ -n "$def" ]; then
      printf ' %s?%s %s %s[%s]%s: ' "$C_YEL" "$C_RST" "$q" "$C_DIM" "$def" "$C_RST"
    else
      printf ' %s?%s %s: ' "$C_YEL" "$C_RST" "$q"
    fi
    read -r ans || exit 0
    ans="${ans:-$def}"
    if [ -z "$validator" ] || "$validator" "$ans"; then VAL="$ans"; return 0; fi
    ui_warn "$errmsg"
  done
}

# Чтение одной клавиши без Enter. Результат в KEY:
#   up down home end enter esc, либо сам символ.
KEY=""
read_key() {
  local k rest=""
  KEY=""
  IFS= read -rsn1 k || return 1
  if [ "$k" = $'\e' ]; then
    IFS= read -rsn2 -t 0.05 rest 2>/dev/null
    case "$rest" in
      '[A'|'OA') KEY=up ;;
      '[B'|'OB') KEY=down ;;
      '[H'|'OH') KEY=home ;;
      '[F'|'OF') KEY=end ;;
      *) KEY=esc ;;
    esac
  elif [ -z "$k" ]; then
    KEY=enter
  else
    KEY="$k"
  fi
}

# read_one ИМЯ_ПЕРЕМЕННОЙ — одна клавиша для подменю (без Enter), с эхом.
read_one() {
  local _k
  read_key || exit 0
  case "$KEY" in
    enter|esc|up|down|home|end) _k="" ;;
    *) _k="$KEY" ;;
  esac
  printf '%s\n' "$_k"
  printf -v "$1" '%s' "$_k"
}

# ------------------------------------------------------------------------------
#  Служебные функции
# ------------------------------------------------------------------------------
log_action() { printf '%s  %s\n' "$(date '+%F %T')" "$*" >>"$LOG_FILE" 2>/dev/null; }

state_get() { grep -m1 "^$1=" "$STATE_FILE" 2>/dev/null | cut -d= -f2-; }
state_set() {
  local k="$1" v="$2"
  sed -i "/^$k=/d" "$STATE_FILE" 2>/dev/null
  printf '%s=%s\n' "$k" "$v" >>"$STATE_FILE"
}

run() { # run КОМАНДА... — показывает и выполняет команду, пишет в журнал
  local shown="$*"
  shown="${shown/#f2b /sudo fail2ban-rs }"
  ui_cmd "$shown"
  "$@"
  local rc=$?
  log_action "rc=$rc: $*"
  return $rc
}

ensure_sudo() {
  [ -z "$SUDO" ] && return 0
  if ! command -v sudo >/dev/null 2>&1; then
    ui_err "Не найдена команда sudo. Установите её или запустите скрипт от root."
    return 1
  fi
  sudo -v || { ui_err "Не удалось получить права sudo."; return 1; }
}

have_f2b() { [ -x "$F2B_BIN" ] || command -v fail2ban-rs >/dev/null 2>&1; }
f2b() { $SUDO "$F2B_BIN" "$@"; }
svc_active()  { systemctl is-active --quiet "$F2B_SERVICE" 2>/dev/null; }
svc_enabled() { systemctl is-enabled --quiet "$F2B_SERVICE" 2>/dev/null; }
classic_active() { systemctl is-active --quiet fail2ban 2>/dev/null; }

can_sudo_nopass() { [ -z "$SUDO" ] || sudo -n true 2>/dev/null; }

missing_pkgs() {
  local i c
  for i in "${!TOOLS_CMD[@]}"; do
    c="${TOOLS_CMD[$i]}"
    command -v "$c" >/dev/null 2>&1 || printf '%s\n' "${TOOLS_PKG[$i]}"
  done
  dpkg -s ca-certificates >/dev/null 2>&1 || printf 'ca-certificates\n'
}
tools_ok() { [ -z "$(missing_pkgs)" ]; }

conf_has_ip() { # есть ли IP клиента в конфиге
  [ -n "$CLIENT_IP" ] && [ -r "$F2B_CONF" ] && grep -q "\"$CLIENT_IP\"" "$F2B_CONF" 2>/dev/null
}

human_dur() { # секунды -> «2ч 15м»
  local s="$1" d h m
  ((s < 0)) && s=0
  d=$((s / 86400)); h=$(((s % 86400) / 3600)); m=$(((s % 3600) / 60))
  if ((d > 0)); then printf '%sд %sч' "$d" "$h"
  elif ((h > 0)); then printf '%sч %sм' "$h" "$m"
  elif ((m > 0)); then printf '%sм' "$m"
  else printf '%sс' "$s"; fi
}

fmt_time() { # эпоха или строка -> «20.12.2026 09:30»
  local v="$1"
  if [[ "$v" =~ ^[0-9]+$ ]]; then date -d "@$v" '+%d.%m.%Y %H:%M' 2>/dev/null || printf '%s' "$v"
  else date -d "$v" '+%d.%m.%Y %H:%M' 2>/dev/null || printf '%s' "$v"; fi
}

# Проверки ввода
v_int()      { [[ "$1" =~ ^[0-9]+$ ]] && (("$1" >= 1)) && (("$1" <= 100000)); }
v_port()     { [[ "$1" =~ ^[0-9]+$ ]] && (("$1" >= 1)) && (("$1" <= 65535)); }
v_dur()      { [[ "$1" =~ ^[0-9]+[smhdw]?$ ]] && [[ ! "$1" =~ ^0+[smhdw]?$ ]]; }
v_bantime()  { [ "$1" = "-1" ] || v_dur "$1"; }
v_loglevel() { [[ "$1" =~ ^(debug|info|warn|error)$ ]]; }
v_url()      { [[ "$1" =~ ^https?://[^[:space:]\"]+$ ]]; }
v_name()     { [[ "$1" =~ ^[A-Za-z0-9_-]{1,64}$ ]]; }
v_cidr() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$ ]] || [[ "$1" =~ ^[0-9a-fA-F:]+(/[0-9]{1,3})?$ ]]
}
v_cidr_list() { # список через запятую или пустая строка
  local item
  [ -z "$1" ] && return 0
  IFS=',' read -ra _items <<<"$1"
  for item in "${_items[@]}"; do
    item="${item// /}"
    v_cidr "$item" || return 1
  done
}
v_ip() { v_cidr "$1" && [[ ! "$1" =~ / ]]; }
v_choice12() { [[ "$1" =~ ^[12]$ ]]; }
v_any() { return 0; }

toml_val() { # число -> без кавычек, иначе в кавычках
  if [[ "$1" =~ ^-?[0-9]+$ ]]; then printf '%s' "$1"; else printf '"%s"' "$1"; fi
}

# ------------------------------------------------------------------------------
#  ЧЕК-ЛИСТ (правая панель) — состояние считается без sudo
# ------------------------------------------------------------------------------
CK_LABEL=(); CK_OK=()
checklist_compute() {
  CK_LABEL=(); CK_OK=()
  local ok

  ok=0; tools_ok && ok=1
  CK_LABEL+=("Инструменты установлены"); CK_OK+=("$ok")

  ok=1; classic_active && ok=0
  CK_LABEL+=("Нет конфликта с Fail2ban"); CK_OK+=("$ok")

  ok=0; have_f2b && ok=1
  CK_LABEL+=("fail2ban-rs установлен"); CK_OK+=("$ok")

  ok=0; [ "$(state_get config_done)" = "1" ] && ok=1
  CK_LABEL+=("config.toml настроен"); CK_OK+=("$ok")

  ok=0
  if conf_has_ip; then ok=1
  elif [ -z "$CLIENT_IP" ] && [ "$(state_get config_done)" = "1" ]; then ok=1; fi
  CK_LABEL+=("Ваш IP в белом списке"); CK_OK+=("$ok")

  ok=0; [ "$(state_get config_checked)" = "1" ] && ok=1
  CK_LABEL+=("Конфиг проверен dry-run"); CK_OK+=("$ok")

  ok=0; svc_active && ok=1
  CK_LABEL+=("Служба запущена"); CK_OK+=("$ok")

  ok=0; svc_enabled && ok=1
  CK_LABEL+=("Автозапуск включён"); CK_OK+=("$ok")
}

checklist_lines() { # печатает строки правой панели в массив RLINES
  RLINES=()
  checklist_compute
  local i n=${#CK_LABEL[@]} cnt=0
  RLINES+=(" ${C_BLD}ЧЕК-ЛИСТ${C_RST}")
  RLINES+=(" $C_DIM$(rep "$T_H" 29)$C_RST")
  for ((i = 0; i < n; i++)); do
    if [ "${CK_OK[$i]}" = "1" ]; then
      RLINES+=(" ${C_GRN}${S_OK}${C_RST} ${CK_LABEL[$i]}")
      cnt=$((cnt + 1))
    else
      RLINES+=(" ${C_DIM}${S_NO} ${CK_LABEL[$i]}${C_RST}")
    fi
  done
  RLINES+=(" $C_DIM$(rep "$T_H" 29)$C_RST")
  RLINES+=(" Готово: ${C_BLD}${cnt}${C_RST} из ${n}")
  local bar_on bar_off
  bar_on="$(rep "$S_ON" $((cnt * 20 / n)))"
  bar_off="$(rep "$S_OFF" $((20 - cnt * 20 / n)))"
  RLINES+=(" ${C_GRN}${bar_on}${C_RST}${C_DIM}${bar_off}${C_RST}")
}

show_checklist_inline() { # компактный чек-лист для экранов без меню
  checklist_lines
  echo
  local l
  for l in "${RLINES[@]}"; do printf '  %s\n' "$l"; done
}

# ------------------------------------------------------------------------------
#  Главный экран: меню слева, чек-лист справа
# ------------------------------------------------------------------------------
status_text() {
  if ! have_f2b; then printf '%sне установлен%s' "$C_YEL" "$C_RST"
  elif svc_active; then printf '%sработает%s' "$C_GRN" "$C_RST"
  else printf '%sостановлен%s' "$C_RED" "$C_RST"; fi
}

bans_count() {
  have_f2b || { printf '—'; return; }
  if can_sudo_nopass && svc_active; then
    $SUDO "$F2B_BIN" list-bans --json 2>/dev/null | jq -s 'map(if type=="array" then .[] else . end)|length' 2>/dev/null || printf '—'
  else
    printf '—'
  fi
}

MENU_NUM=(1 2 3 4 5 6 7 8 9 10 11 12 0)
MENU_TXT=(
  "Установить fail2ban-rs"
  "Настроить config.toml (мастер)"
  "Забаненные IP (таблица)"
  "Состояние и статистика"
  "Забанить / разбанить IP вручную"
  "Проверить фильтр на логе"
  "Читать журнал службы"
  "Отключить / включить fail2ban-rs"
  "Резервные копии конфига"
  "Обновить fail2ban-rs"
  "Удалить fail2ban-rs и данные"
  "Удалить этот скрипт"
  "Выход"
)
SEL=0

render_main() {
  local ver="—" cols
  have_f2b && ver="$("$F2B_BIN" --version 2>/dev/null | head -1)"
  [ -z "$ver" ] && ver="—"
  cols="$(tput cols 2>/dev/null || echo 80)"

  local -a LL=()
  LL+=(" Статус:  $(status_text)")
  LL+=(" Версия:  ${ver}")
  LL+=(" Баны:    $(bans_count)")
  LL+=(" $C_DIM$(rep "$T_H" 38)$C_RST")

  local mi txt
  for mi in "${!MENU_NUM[@]}"; do
    if [ "$mi" -eq "$SEL" ]; then
      txt="$(printf ' %s%2s. %s' "$S_PTR" "${MENU_NUM[$mi]}" "${MENU_TXT[$mi]}")"
      LL+=("${C_INV}$(padr "$txt" $((LW - 1)))${C_RST}")
    else
      LL+=("  ${C_CYN}$(printf '%2s' "${MENU_NUM[$mi]}").${C_RST} ${MENU_TXT[$mi]}")
    fi
  done

  checklist_lines

  clear 2>/dev/null || printf '\n'
  local title=" ${C_BLD}${APP_NAME}${C_RST}  v${VERSION}"
  local pathl=" Папка скрипта: ${C_BLD}${RAF_DIR}${C_RST}"

  if [ "${cols:-80}" -ge $((FW + 2)) ]; then
    printf '%s%s%s%s\n' "$C_CYN" "$B_TL" "$(rep "$B_H" "$FW")" "$B_TR$C_RST"
    printf '%s%s%s%s%s%s\n' "$C_CYN" "$B_V" "$C_RST" "$(padr "$title" "$FW")" "$C_CYN" "$B_V$C_RST"
    printf '%s%s%s%s%s%s\n' "$C_CYN" "$B_V" "$C_RST" "$(padr "$pathl" "$FW")" "$C_CYN" "$B_V$C_RST"
    printf '%s%s%s%s%s%s\n' "$C_CYN" "$B_ML" "$(rep "$B_H" "$LW")" "$B_MT" "$(rep "$B_H" "$RW")" "$B_MR$C_RST"
    local nl=${#LL[@]} nr=${#RLINES[@]} max i l r
    max=$nl; ((nr > max)) && max=$nr
    for ((i = 0; i < max; i++)); do
      l=""; r=""
      ((i < nl)) && l="${LL[$i]}"
      ((i < nr)) && r="${RLINES[$i]}"
      printf '%s%s%s%s%s%s%s%s%s\n' "$C_CYN" "$B_V" "$C_RST" "$(padr "$l" "$LW")" \
        "$C_CYN" "$B_V" "$C_RST" "$(padr "$r" "$RW")" "$C_CYN$B_V$C_RST"
    done
    printf '%s%s%s%s%s%s\n' "$C_CYN" "$B_BL" "$(rep "$B_H" "$LW")" "$B_MB" "$(rep "$B_H" "$RW")" "$B_BR$C_RST"
  else
    printf '%s%s%s\n%s\n' "$C_CYN" "$APP_NAME v$VERSION" "$C_RST" "$pathl"
    local x
    for x in "${LL[@]}"; do printf '%s\n' "$x"; done
    echo
    for x in "${RLINES[@]}"; do printf '%s\n' "$x"; done
  fi
}

# ------------------------------------------------------------------------------
#  ПУНКТ 1. Установка
# ------------------------------------------------------------------------------
copy_self_to_raf() {
  local target="$RAF_DIR/$SCRIPT_NAME"
  if [ "$SELF_PATH" != "$(readlink -f "$target" 2>/dev/null)" ]; then
    cp -f -- "$SELF_PATH" "$target" && chmod 700 "$target"
    ui_ok "Скрипт скопирован в $target"
    ui_hint "Дальше запускайте его так:  bash $target"
    log_action "script copied to $target"
  else
    ui_ok "Скрипт уже лежит в $RAF_DIR"
  fi
}

install_missing_tools() {
  local miss; miss="$(missing_pkgs | sort -u | tr '\n' ' ')"
  [ -z "$miss" ] && return 0
  ui_warn "Не найдено: ${miss}"
  if ! ask_yn "Установить недостающее (apt-get install)?" y; then
    ui_err "Без этих инструментов установка невозможна."
    return 1
  fi
  ensure_sudo || return 1
  run $SUDO apt-get update -qq || { ui_err "apt-get update не удался."; return 1; }
  # shellcheck disable=SC2086
  run $SUDO apt-get install -y $miss || { ui_err "Не удалось установить пакеты."; return 1; }
  tools_ok && ui_ok "Инструменты установлены." || { ui_err "Часть инструментов всё ещё отсутствует."; return 1; }
}

do_install() {
  ui_screen "1. Установка fail2ban-rs"
  echo
  ui_info "Папка скрипта: ${C_BLD}$RAF_DIR${C_RST}"
  copy_self_to_raf

  ui_title "Проверка системы"
  if [ -r /etc/os-release ] && grep -qi ubuntu /etc/os-release; then
    ui_ok "Система: Ubuntu."
  else
    ui_warn "Скрипт рассчитан на Ubuntu. На другой системе возможны отличия."
    ask_yn "Продолжить всё равно?" n || return 0
  fi
  if [ -z "$SUDO" ]; then
    ui_warn "Скрипт запущен от root. Рекомендуем обычного пользователя с sudo."
    ask_yn "Продолжить от root?" n || return 0
  fi
  if curl -sSf -m 8 -o /dev/null https://github.com 2>/dev/null; then
    ui_ok "Доступ к GitHub есть."
  else
    ui_warn "Не удалось проверить доступ к GitHub (или не установлен curl)."
  fi

  ui_title "Необходимые инструменты"
  local i c
  for i in "${!TOOLS_CMD[@]}"; do
    c="${TOOLS_CMD[$i]}"
    if command -v "$c" >/dev/null 2>&1; then ui_ok "$c — установлен"; else ui_warn "$c — не найден (пакет ${TOOLS_PKG[$i]})"; fi
  done
  dpkg -s ca-certificates >/dev/null 2>&1 && ui_ok "ca-certificates — установлен" || ui_warn "ca-certificates — не найден"
  install_missing_tools || { ui_pause; return 0; }

  ui_title "Проверка fail2ban-rs"
  if have_f2b; then
    ui_ok "fail2ban-rs уже установлен: $("$F2B_BIN" --version 2>/dev/null | head -1)"
    ask_yn "Переустановить?" n || { offer_wizard; return 0; }
  else
    ui_info "fail2ban-rs не найден — устанавливаем."
  fi

  if classic_active; then
    ui_warn "Работает классический Fail2ban. Две программы будут мешать друг другу."
    if ask_yn "Остановить и отключить классический Fail2ban?" y; then
      ensure_sudo || return 0
      run $SUDO systemctl disable --now fail2ban
    fi
  fi

  ui_title "Способ установки"
  echo "   1. Скачать установщик, прочитать и запустить  (рекомендуется)"
  echo "   2. Запустить сразу, без скачивания (curl | sudo bash)"
  ask_value "Выберите способ" "1" v_choice12 "Введите 1 или 2."
  ensure_sudo || return 0
  ui_warn "Держите вторую SSH-сессию открытой до конца настройки."

  if [ "$VAL" = "1" ]; then
    run curl -sSfL "$INSTALL_URL" -o "$INSTALLER" || { ui_err "Не удалось скачать установщик."; ui_pause; return 0; }
    chmod 600 "$INSTALLER"
    ui_ok "Установщик сохранён: $INSTALLER"
    if ask_yn "Открыть установщик для просмотра (less, выход — q)?" y; then less "$INSTALLER"; fi
    ask_yn "Запустить установщик с правами root?" y || { ui_info "Отменено."; ui_pause; return 0; }
    run $SUDO bash "$INSTALLER" || { ui_err "Установщик завершился с ошибкой."; ui_pause; return 0; }
  else
    ui_warn "Код будет выполнен от root без просмотра."
    ask_yn "Вы доверяете источнику и хотите продолжить?" n || { ui_info "Отменено."; ui_pause; return 0; }
    ui_cmd "curl -sSfL $INSTALL_URL | $SUDO bash"
    curl -sSfL "$INSTALL_URL" | $SUDO bash || { ui_err "Установка не удалась."; ui_pause; return 0; }
    log_action "installed via curl|bash"
  fi

  ui_title "Проверка результата"
  if have_f2b; then ui_ok "Бинарник: $("$F2B_BIN" --version 2>/dev/null | head -1)"; else ui_err "Бинарник fail2ban-rs не найден."; ui_pause; return 0; fi
  [ -f /etc/systemd/system/fail2ban-rs.service ] && ui_ok "Служба systemd создана." || ui_warn "Файл службы не найден."
  [ -f "$F2B_CONF" ] && ui_ok "Файл настроек: $F2B_CONF" || ui_warn "Файл настроек не найден."
  state_set installed 1
  log_action "install done"
  offer_wizard
}

offer_wizard() {
  echo
  ui_info "Теперь настроим файл ${C_BLD}$F2B_CONF${C_RST} по статье."
  if ask_yn "Будем настраивать config.toml? (мастер задаст вопросы по пунктам)" y; then
    do_wizard
  else
    ui_warn "Остаётся стандартный файл. Запустить мастер позже можно пунктом 2."
    ui_pause
  fi
}

# ------------------------------------------------------------------------------
#  ПУНКТ 2. Мастер настройки config.toml
# ------------------------------------------------------------------------------
detect_ssh_port() {
  local p
  p="$($SUDO sshd -T 2>/dev/null | awk '/^port /{print $2; exit}')"
  [[ "$p" =~ ^[0-9]+$ ]] || p="$(ss -tlnH 2>/dev/null | awk '/sshd/ {n=split($4,a,":"); print a[n]; exit}')"
  [[ "$p" =~ ^[0-9]+$ ]] || p=22
  printf '%s' "$p"
}

LAST_BACKUP=""
backup_conf() { # backup_conf [метка]
  [ -f "$F2B_CONF" ] || return 0
  local dest="$BACKUP_DIR/config.toml.$(date '+%F_%H-%M-%S')${1:+.$1}"
  if $SUDO cat "$F2B_CONF" >"$dest" 2>/dev/null; then
    chmod 600 "$dest"
    ui_ok "Резервная копия: $dest"
    log_action "backup $dest"
    LAST_BACKUP="$dest"
    return 0
  fi
  ui_err "Не удалось сделать резервную копию."
  return 1
}

wiz_step() { echo; ui_title "Шаг $1. $2"; }

do_wizard() {
  ui_screen "2. Мастер настройки config.toml"
  have_f2b || { ui_err "fail2ban-rs не установлен. Сначала выполните пункт 1."; ui_pause; return 0; }
  ensure_sudo || { ui_pause; return 0; }

  echo
  ui_info "Мастер соберёт новый config.toml с подробными комментариями."
  ui_hint "Enter — принять значение в квадратных скобках."
  ui_hint "Старый файл сохраняется в $BACKUP_DIR"
  ask_yn "Начать?" y || return 0
  backup_conf before-wizard || { ui_pause; return 0; }

  # ---- Шаг 1. Раздел [global] ----
  wiz_step 1 "Общие настройки [global]"
  ui_hint "Пути state_dir и socket_path оставляем по умолчанию: служба ограничена"
  ui_hint "правами systemd и пишет только в свои папки."
  ask_value "Подробность журнала службы (debug/info/warn/error)" "info" v_loglevel "Допустимо: debug, info, warn, error."
  local LOGLEVEL="$VAL"
  ui_hint "GeoIP (необязательно): базы MaxMind GeoLite2 нужны, чтобы видеть страну атакующего."
  local GEO_COUNTRY=""
  printf ' %s?%s Путь к GeoLite2-Country.mmdb (Enter — пропустить): ' "$C_YEL" "$C_RST"
  read -r GEO_COUNTRY || exit 0
  if [ -n "$GEO_COUNTRY" ] && ! $SUDO test -f "$GEO_COUNTRY"; then
    ui_warn "Файл не найден — GeoIP пропускаем."
    GEO_COUNTRY=""
  fi

  # ---- Шаг 2. Белый список ----
  wiz_step 2 "Белый список (ignoreip) — самая важная защита от блокировки себя"
  ui_hint "Адреса из этого списка не блокируются никогда."
  local IGN=("127.0.0.1/8" "::1/128")
  if [ -n "$CLIENT_IP" ] && v_ip "$CLIENT_IP"; then
    ui_info "Вы подключены с адреса ${C_BLD}$CLIENT_IP${C_RST}"
    if ask_yn "Добавить его в белый список?" y; then IGN+=("$CLIENT_IP"); fi
  else
    ui_warn "Не удалось определить ваш IP (нет переменной SSH_CLIENT)."
    ask_value "Ваш IP-адрес (Enter — пропустить, но это рискованно)" "" v_cidr_list "Неверный адрес."
    [ -n "$VAL" ] && IGN+=("${VAL// /}")
  fi
  ask_value "Ещё адреса или подсети через запятую (Enter — нет)" "" v_cidr_list "Нужен формат 198.51.100.17 или 192.0.2.0/24."
  if [ -n "$VAL" ]; then
    local item
    IFS=',' read -ra _extra <<<"$VAL"
    for item in "${_extra[@]}"; do IGN+=("${item// /}"); done
  fi
  local IGN_TOML="" x
  for x in "${IGN[@]}"; do IGN_TOML+="\"$x\", "; done
  IGN_TOML="[${IGN_TOML%, }]"
  ui_ok "Белый список: $IGN_TOML"

  # ---- Шаг 3. SSH ----
  wiz_step 3 "Защита SSH (раздел [jail.sshd])"
  local sshport; sshport="$(detect_ssh_port)"
  ui_info "Определён порт SSH: ${C_BLD}$sshport${C_RST}"
  ask_value "Порт SSH" "$sshport" v_port "Порт — число от 1 до 65535."
  local PORT="$VAL"

  local LOG_BACKEND="file" LOG_PATH="/var/log/auth.log" JMATCH=""
  if $SUDO test -f /var/log/auth.log; then
    ui_ok "Найден журнал /var/log/auth.log — читаем файл."
  else
    ui_warn "Файла /var/log/auth.log нет. SSH пишет события в journald."
    LOG_BACKEND="systemd"
    local unit="ssh.service"
    systemctl list-unit-files 2>/dev/null | grep -q '^sshd\.service' && unit="sshd.service"
    JMATCH="_SYSTEMD_UNIT=$unit"
    ui_info "Читаем журнал systemd, служба: $unit"
  fi
  ask_value "Попыток до блокировки (max_retry)" "5" v_int "Нужно целое число больше нуля."
  local MAXRETRY="$VAL"
  ui_hint "Окно подсчёта попыток: число с суффиксом s, m, h, d или w (10m = 10 минут)."
  ask_value "Окно подсчёта (find_time)" "10m" v_dur "Примеры: 600, 10m, 1h."
  local FINDTIME="$VAL"
  ui_hint "Срок бана: 1h = час, 1d = сутки, -1 = навсегда."
  ask_value "Срок бана (ban_time)" "1h" v_bantime "Примеры: 3600, 1h, 1d или -1."
  local BANTIME="$VAL"
  echo "   1. nftables  (по умолчанию, современный файрвол Ubuntu)"
  echo "   2. iptables  (если на сервере используется iptables)"
  ask_value "Чем блокируем" "1" v_choice12 "Введите 1 или 2."
  local BACKEND="nftables"; [ "$VAL" = "2" ] && BACKEND="iptables"
  [ "$BACKEND" = "nftables" ] && ! command -v nft >/dev/null 2>&1 && ui_warn "Команда nft не найдена — установите пакет nftables."

  # ---- Шаг 4. Рост срока бана ----
  wiz_step 4 "Повторные нарушители"
  ui_hint "Боты возвращаются, когда бан кончается. Рост срока наказывает за возвращение:"
  ui_hint "1 час, 2 часа, 4 часа, 8 часов и так далее."
  local INC=1 MAXTIME="1w"
  if ask_yn "Увеличивать срок бана при повторах (рекомендуется)?" y; then
    ask_value "Потолок срока бана (bantime_maxtime)" "1w" v_dur "Примеры: 1d, 1w."
    MAXTIME="$VAL"
  else
    INC=0
  fi

  # ---- Шаг 5. Уведомления ----
  wiz_step 5 "Уведомления (webhook)"
  ui_hint "При каждом бане и разбане программа шлёт JSON на ваш адрес (нужен curl)."
  local WEBHOOK=""
  if ask_yn "Настроить webhook?" n; then
    ask_value "Адрес приёма (например https://example.com/hook)" "" v_url "Нужен адрес вида https://example.com/hook."
    WEBHOOK="$VAL"
  fi

  # ---- Сборка файла ----
  local TMP="$RAF_DIR/.config.toml.new"
  build_config >"$TMP"
  chmod 600 "$TMP"

  wiz_step 6 "Проверка и применение"
  ui_info "Готовый файл будет показан в less (выход — q)."
  ui_pause
  less "$TMP"
  if ! ask_yn "Записать этот файл в $F2B_CONF?" y; then
    rm -f "$TMP"; ui_info "Отменено. Старый файл не тронут."; ui_pause; return 0
  fi
  $SUDO mkdir -p "$F2B_CONFD"
  if ! $SUDO tee "$F2B_CONF" <"$TMP" >/dev/null; then
    ui_err "Не удалось записать файл."; rm -f "$TMP"; ui_pause; return 0
  fi
  rm -f "$TMP"
  ui_ok "Файл записан."
  log_action "config written by wizard"
  state_set config_done 1
  state_set config_checked 0

  # dry-run на журнале
  local DRY_LOG="$LOG_PATH"
  if [ "$LOG_BACKEND" = "systemd" ]; then
    DRY_LOG="$RAF_DIR/.journal-sample.log"
    ui_info "auth.log нет — берём последние записи SSH из journald для проверки."
    $SUDO journalctl "$JMATCH" -o short --no-pager -n 5000 >"$DRY_LOG" 2>/dev/null
  fi
  if $SUDO test -s "$DRY_LOG"; then
    ui_info "Пробный прогон журнала без блокировок (dry-run):"
    ui_cmd "sudo fail2ban-rs dry-run $DRY_LOG --jail sshd"
    if f2b dry-run "$DRY_LOG" --jail sshd; then
      ui_ok "dry-run прошёл без ошибок."
      state_set config_checked 1
    else
      ui_warn "dry-run завершился с ошибкой — проверьте файл (пункт 6)."
    fi
  else
    ui_warn "Журнал $DRY_LOG пуст или не найден, dry-run пропущен (пункт 6 повторит проверку)."
  fi

  extra_jails_wizard
  apply_config
  show_checklist_inline
  ui_pause
}

build_config() { # использует переменные мастера (динамическая область видимости bash)
  local jm_line="" webhook_line="" geo_global="" geo_jail="" inc_block=""
  [ -n "$JMATCH" ] && jm_line="journalmatch = [\"$JMATCH\"]"
  [ -n "$WEBHOOK" ] && webhook_line="webhook = \"$WEBHOOK\""
  if [ -n "$GEO_COUNTRY" ]; then
    geo_global="maxmind_country = \"$GEO_COUNTRY\""
    geo_jail="maxmind = [\"country\"]"
  fi
  if [ "$INC" = "1" ]; then
    inc_block="bantime_increment = true
bantime_multipliers = [1, 2, 4, 8, 16, 32, 64]
bantime_maxtime = \"$MAXTIME\""
  else
    inc_block="bantime_increment = false"
  fi

  cat <<EOF
# ==============================================================================
#  /etc/fail2ban-rs/config.toml
#  Создан мастером $APP_NAME v$VERSION  —  $(date '+%F %T')
#  Резервная копия предыдущего файла: ${LAST_BACKUP:-нет}
#
#  Как пользоваться:
#    1. Проверить журнал без блокировок:  sudo fail2ban-rs dry-run ЖУРНАЛ --jail ИМЯ
#    2. Применить изменения:              sudo systemctl restart fail2ban-rs
#    3. Посмотреть баны:                  sudo fail2ban-rs list-bans
#    4. Журнал самой службы:              sudo journalctl -u fail2ban-rs -n 50
#
#  Дополнительные jail лежат отдельными файлами в /etc/fail2ban-rs/config.d/
#  (подмешиваются по алфавиту: скаляры перезаписываются, списки заменяются).
#  Строки с «#» — комментарии, программа их игнорирует.
# ==============================================================================


# ------------------------------------------------------------------------------
#  [global] — общие настройки программы
# ------------------------------------------------------------------------------
[global]
# Папка, где хранится список активных банов. Благодаря ей блокировки переживают
# перезапуск службы. Путь не меняем: служба имеет права только на свои папки.
state_dir = "/var/lib/fail2ban-rs/state"

# Файл сокета: через него команды fail2ban-rs (status, ban, unban...) общаются
# с работающей службой. Путь тоже оставляем по умолчанию.
socket_path = "/var/run/fail2ban-rs/fail2ban-rs.sock"

# Подробность журнала службы: debug (всё), info (обычно), warn, error.
# Для поиска проблем временно ставим debug.
log_level = "$LOGLEVEL"

# Размер внутренних очередей между слоями программы. Обычно менять не нужно.
channel_size = 1024
${geo_global:+
# GeoIP: база MaxMind GeoLite2 позволяет узнавать страну атакующего.
# Проверить подключённые базы: sudo fail2ban-rs list-maxmind
$geo_global}


# ------------------------------------------------------------------------------
#  [jail.sshd] — защита SSH
#  jail («тюрьма») — набор правил: какой журнал читать, что считать попыткой
#  взлома, сколько попыток прощать и на какой срок блокировать.
# ------------------------------------------------------------------------------
[jail.sshd]
# Включён ли jail. Выключенный остаётся в файле, но не работает.
# В файле должен быть хотя бы один включённый jail.
enabled = true

# Какой файл журнала читаем. Один jail читает один файл.
# В режиме systemd файл не читается, но параметр нужен в некоторых версиях.
log_path = "$LOG_PATH"

# Способ чтения журнала: "file" — файл, "systemd" — журнал journald.
log_backend = "$LOG_BACKEND"
${jm_line:+
# Какие записи journald брать (формат ПОЛЕ=значение). Здесь — только служба SSH.
$jm_line}

# Формат времени в строках журнала: syslog, iso8601, epoch или common.
# Для /var/log/auth.log подходит syslog.
date_format = "syslog"

# Шаблоны (регулярные выражения) подозрительных строк. Метка <HOST> — место,
# где в строке стоит IP нарушителя. Шаблон без <HOST> программа не примет.
# Одинарные кавычки нужны, чтобы обратная косая черта не обрабатывалась.
filter = [
    'sshd\[\d+\]: Failed password for .* from <HOST>',
    'sshd\[\d+\]: Invalid user .* from <HOST>',
]

# Какие порты закрываем для нарушителя. Только числа: имя «ssh» не подойдёт.
# Если SSH работает на другом порту, здесь должен стоять его номер.
port = ["$PORT"]

# Протокол порта: tcp, udp, sctp или dccp.
protocol = "tcp"

# Сколько неудачных попыток разрешено за окно find_time до блокировки.
max_retry = $MAXRETRY

# Окно подсчёта попыток. Суффиксы: s секунды, m минуты, h часы, d дни, w недели.
find_time = $(toml_val "$FINDTIME")

# Срок блокировки. Число или значение с суффиксом. -1 — банить навсегда.
# Значение 0 программа не примет.
ban_time = $(toml_val "$BANTIME")

# Чем блокируем: "nftables" (по умолчанию) или "iptables".
backend = "$BACKEND"

# --- Рост срока бана для повторных нарушителей ---------------------------------
# bantime_increment — включает рост срока при каждом новом бане того же адреса.
# bantime_multipliers — множители базового срока ban_time (1ч, 2ч, 4ч, 8ч...).
# bantime_maxtime — потолок: дольше этого срока бан не вырастет.
$inc_block

# --- Белый список ---------------------------------------------------------------
# Адреса и подсети (CIDR), которые не блокируются никогда.
# ВАЖНО: здесь должен быть ваш IP, иначе одна ошибка в пароле может закрыть доступ.
ignoreip = $IGN_TOML

# Автоматически добавлять в белый список адреса самого сервера.
ignoreself = true
${webhook_line:+
# Уведомления: на этот адрес уходит POST с JSON (event, ip, jail, ban_time,
# timestamp) при каждом бане и разбане. Нужна утилита curl, таймаут 10 секунд.
# Сбой уведомления никогда не мешает блокировкам.
$webhook_line}
${geo_jail:+
# Какие данные GeoIP добавлять к записям о банах.
$geo_jail}
EOF
}

extra_jails_wizard() {
  echo
  ui_title "Дополнительные готовые фильтры"
  ui_hint "В fail2ban-rs встроено около 90 фильтров: nginx, apache, postfix, dovecot..."
  ask_yn "Подключить ещё сервисы (по каждому будет создан файл в config.d/)?" n || return 0
  ui_info "Список фильтров откроется в less (выход — q). Запомните нужные имена."
  ui_pause
  f2b list-filters 2>&1 | less
  ui_hint "Имена вводим через пробел, например: nginx-botsearch postfix"
  local names n
  printf ' %s?%s Имена фильтров (Enter — пропустить): ' "$C_YEL" "$C_RST"
  read -r names || exit 0
  [ -z "$names" ] && return 0
  for n in $names; do
    if ! v_name "$n"; then ui_warn "Пропускаем «$n»: недопустимое имя."; continue; fi
    ui_cmd "fail2ban-rs gen-config $n | sudo tee $F2B_CONFD/$n.toml"
    if "$F2B_BIN" gen-config "$n" 2>/dev/null | $SUDO tee "$F2B_CONFD/$n.toml" >/dev/null && $SUDO test -s "$F2B_CONFD/$n.toml"; then
      ui_ok "Создан $F2B_CONFD/$n.toml"
      local lp
      lp="$($SUDO grep -m1 '^log_path' "$F2B_CONFD/$n.toml" 2>/dev/null | sed 's/.*= *"\(.*\)".*/\1/')"
      if [ -n "$lp" ] && $SUDO test -f "$lp"; then
        ui_info "Пробный прогон: $lp"
        f2b dry-run "$lp" --jail "$n" || ui_warn "dry-run для $n завершился с ошибкой."
      else
        ui_warn "Журнал ${lp:-не указан} не найден — проверьте путь в файле."
      fi
    else
      ui_err "Не удалось создать настройки для «$n» (проверьте имя через list-filters)."
      $SUDO rm -f "$F2B_CONFD/$n.toml"
    fi
  done
}

apply_config() {
  ui_title "Запуск службы"
  ui_warn "Перед запуском убедитесь, что ваш IP в белом списке и открыта вторая SSH-сессия."
  if svc_active; then
    if ask_yn "Перезапустить службу, чтобы применить настройки?" y; then
      run $SUDO systemctl restart "$F2B_SERVICE"
    else
      return 0
    fi
  else
    ask_yn "Включить автозапуск и запустить службу сейчас?" y || { ui_info "Службу можно запустить пунктом 8."; return 0; }
    run $SUDO systemctl enable --now "$F2B_SERVICE"
  fi
  sleep 2
  if svc_active; then
    ui_ok "Служба работает."
  else
    ui_err "Служба не запустилась. Последние строки журнала:"
    $SUDO journalctl -u "$F2B_SERVICE" -n 15 --no-pager 2>/dev/null
    if [ -n "$LAST_BACKUP" ] && ask_yn "Вернуть прежний config.toml из резервной копии?" y; then
      $SUDO tee "$F2B_CONF" <"$LAST_BACKUP" >/dev/null && ui_ok "Файл восстановлен."
      state_set config_done 0
    fi
  fi
}

# ------------------------------------------------------------------------------
#  ПУНКТ 3. Забаненные IP (таблица)
# ------------------------------------------------------------------------------
BAN_SORT="time"
BAN_FILTER=""
declare -a BAN_IP=() BAN_JAIL=()

bans_raw() { # TSV: jail ip banned_at expires
  f2b list-bans --json 2>/dev/null | jq -r -s '
    map(if type=="array" then .[] else . end) | .[] |
    [(.jail // "-"), (.ip // "-"), ((.banned_at // 0)|tostring), ((.expires_at // 9999999999)|tostring)] | @tsv' 2>/dev/null
}

bans_sorted() {
  local raw="$1"
  [ -n "$BAN_FILTER" ] && raw="$(printf '%s\n' "$raw" | awk -F'\t' -v j="$BAN_FILTER" '$1==j')"
  case "$BAN_SORT" in
    ip)      printf '%s\n' "$raw" | sort -t$'\t' -k2,2V ;;
    jail)    printf '%s\n' "$raw" | sort -t$'\t' -k1,1 -k3,3nr ;;
    expires) printf '%s\n' "$raw" | sort -t$'\t' -k4,4n ;;
    *)       printf '%s\n' "$raw" | sort -t$'\t' -k3,3nr ;;
  esac
}

draw_table() { # читает строки TSV из $1
  local data="$1" now n=0 jail ip b e left
  local -a R_N=() R_IP=() R_J=() R_B=() R_E=() R_L=()
  now="$(date +%s)"
  BAN_IP=(); BAN_JAIL=()
  while IFS=$'\t' read -r jail ip b e; do
    [ -z "$ip" ] && continue
    n=$((n + 1))
    BAN_IP+=("$ip"); BAN_JAIL+=("$jail")
    R_N+=("$n"); R_IP+=("$ip"); R_J+=("$(trunc "$jail" 18)")
    R_B+=("$([ "$b" = "0" ] && echo '—' || fmt_time "$b")")
    if [[ "$e" =~ ^[0-9]+$ ]] && ((e >= 9999999999)); then
      R_E+=("навсегда"); R_L+=("∞")
      [ "$UTF" -eq 0 ] && R_L[-1]="-"
    else
      R_E+=("$(fmt_time "$e")")
      if [[ "$e" =~ ^[0-9]+$ ]]; then left=$((e - now)); R_L+=("$(human_dur "$left")"); else R_L+=("—"); fi
    fi
  done <<<"$data"

  if ((n == 0)); then
    echo
    ui_ok "Сейчас нет заблокированных адресов${BAN_FILTER:+ в jail $BAN_FILTER}."
    return 0
  fi

  local -a H=("№" "IP-адрес" "Jail" "Забанен" "Истекает" "Осталось")
  local -a W=(${#H[0]} ${#H[1]} ${#H[2]} ${#H[3]} ${#H[4]} ${#H[5]})
  local i
  for ((i = 0; i < n; i++)); do
    ((${#R_N[i]} > W[0])) && W[0]=${#R_N[i]}
    ((${#R_IP[i]} > W[1])) && W[1]=${#R_IP[i]}
    ((${#R_J[i]} > W[2])) && W[2]=${#R_J[i]}
    ((${#R_B[i]} > W[3])) && W[3]=${#R_B[i]}
    ((${#R_E[i]} > W[4])) && W[4]=${#R_E[i]}
    ((${#R_L[i]} > W[5])) && W[5]=${#R_L[i]}
  done

  tline() { # tline ЛЕВ СЕР ПРАВ
    local k s="$1"
    for k in 0 1 2 3 4 5; do
      s+="$(rep "$T_H" $((W[k] + 2)))"
      if ((k < 5)); then s+="$2"; fi
    done
    printf ' %s%s%s\n' "$C_DIM" "$s$3" "$C_RST"
  }
  echo
  tline "$T_TL" "$T_MT" "$T_TR"
  printf ' %s%s%s' "$C_DIM" "$T_V" "$C_RST"
  for i in 0 1 2 3 4 5; do printf ' %s%s%s %s%s%s' "$C_BLD" "$(padr "${H[$i]}" "${W[$i]}")" "$C_RST" "$C_DIM" "$T_V" "$C_RST"; done
  echo
  tline "$T_ML" "$T_X" "$T_MR"
  for ((i = 0; i < n; i++)); do
    printf ' %s%s%s' "$C_DIM" "$T_V" "$C_RST"
    printf ' %s %s%s%s' "$(padr "${R_N[i]}" "${W[0]}")" "$C_DIM" "$T_V" "$C_RST"
    printf ' %s%s%s %s%s%s' "$C_CYN" "$(padr "${R_IP[i]}" "${W[1]}")" "$C_RST" "$C_DIM" "$T_V" "$C_RST"
    printf ' %s %s%s%s' "$(padr "${R_J[i]}" "${W[2]}")" "$C_DIM" "$T_V" "$C_RST"
    printf ' %s %s%s%s' "$(padr "${R_B[i]}" "${W[3]}")" "$C_DIM" "$T_V" "$C_RST"
    if [ "${R_E[i]}" = "навсегда" ]; then printf ' %s%s%s' "$C_RED" "$(padr "${R_E[i]}" "${W[4]}")" "$C_RST"
    else printf ' %s' "$(padr "${R_E[i]}" "${W[4]}")"; fi
    printf ' %s%s%s' "$C_DIM" "$T_V" "$C_RST"
    printf ' %s %s%s%s\n' "$(padr "${R_L[i]}" "${W[5]}")" "$C_DIM" "$T_V" "$C_RST"
  done
  tline "$T_BL" "$T_MB" "$T_BR"

  echo
  printf ' Всего банов: %s%s%s' "$C_BLD" "$n" "$C_RST"
  local summary
  summary="$(printf '%s\n' "${BAN_JAIL[@]}" | sort | uniq -c | awk '{printf "%s: %s  ", $2, $1}')"
  printf '   (%s)\n' "${summary% }"
}

do_bans() {
  have_f2b || { ui_screen "3. Забаненные IP"; ui_err "fail2ban-rs не установлен."; ui_pause; return 0; }
  ensure_sudo || { ui_pause; return 0; }
  local choice raw data rc
  while true; do
    ui_screen "3. Забаненные IP"
    if ! svc_active; then
      echo; ui_warn "Служба не запущена — список банов недоступен."
      ui_pause; return 0
    fi
    raw="$(bans_raw)"; rc=$?
    if [ "$rc" -ne 0 ]; then
      ui_warn "Не удалось разобрать JSON. Показываем вывод list-bans как есть:"
      f2b list-bans
    else
      data="$(bans_sorted "$raw")"
      draw_table "$data"
    fi
    echo
    ui_hint "Сортировка: $BAN_SORT${BAN_FILTER:+, фильтр jail: $BAN_FILTER}"
    echo "   1. Разбанить IP по номеру      4. Сохранить список в файл"
    echo "   2. Сортировка                  5. Обновить"
    echo "   3. Фильтр по jail              0. Назад"
    printf '\n Ваш выбор (одна клавиша): '
    read_one choice
    case "$choice" in
      1)
        if ((${#BAN_IP[@]} == 0)); then ui_warn "Список пуст."; ui_pause; continue; fi
        ask_value "Номер строки" "" v_int "Введите номер из таблицы."
        local idx=$((VAL - 1))
        if ((idx < 0 || idx >= ${#BAN_IP[@]})); then ui_warn "Нет такой строки."; ui_pause; continue; fi
        if ask_yn "Разбанить ${BAN_IP[$idx]} в jail ${BAN_JAIL[$idx]}?" y; then
          run f2b unban "${BAN_IP[$idx]}" --jail "${BAN_JAIL[$idx]}" && ui_ok "Адрес разбанен."
          ui_pause
        fi
        ;;
      2)
        echo "   1. Сначала новые   2. По IP   3. По jail   4. По сроку окончания"
        ask_value "Выберите" "1" v_any
        case "$VAL" in 2) BAN_SORT="ip" ;; 3) BAN_SORT="jail" ;; 4) BAN_SORT="expires" ;; *) BAN_SORT="time" ;; esac
        ;;
      3)
        printf ' %s?%s Имя jail (Enter — показать все): ' "$C_YEL" "$C_RST"
        read -r BAN_FILTER || exit 0
        ;;
      4)
        local out="$RAF_DIR/bans-$(date '+%F_%H-%M').txt"
        { printf '%s\n' "jail ip banned_at expires_at"; printf '%s\n' "$raw" | tr '\t' ' '; } >"$out"
        ui_ok "Сохранено: $out"; ui_pause
        ;;
      5|"") ;;
      0|q|Q|й|Й) return 0 ;;
      *) ui_warn "Неизвестный пункт." ;;
    esac
  done
}

# ------------------------------------------------------------------------------
#  ПУНКТЫ 4–7. Состояние, ручной бан, проверка фильтра, журнал
# ------------------------------------------------------------------------------
need_f2b() { have_f2b || { ui_err "fail2ban-rs не установлен. Сначала выполните пункт 1."; ui_pause; return 1; }; }

do_status() {
  ui_screen "4. Состояние и статистика"
  need_f2b || return 0
  ensure_sudo || return 0
  ui_title "Служба systemd"
  if svc_active; then ui_ok "Служба работает."; else ui_err "Служба не работает."; fi
  svc_enabled && ui_ok "Автозапуск включён." || ui_warn "Автозапуск выключен."
  $SUDO systemctl show "$F2B_SERVICE" -p ActiveEnterTimestamp 2>/dev/null | sed 's/^/        /'
  if svc_active; then
    ui_title "Статус (fail2ban-rs status)"
    ui_hint "Показывает jail и число активных банов."
    f2b status
    ui_title "Статистика (fail2ban-rs stats)"
    ui_hint "Счётчики обработанных строк, совпадений и банов."
    f2b stats
  fi
  ui_title "Правила файрвола (таблица $F2B_NFT_TABLE)"
  # shellcheck disable=SC2086
  if ! $SUDO nft list table $F2B_NFT_TABLE 2>/dev/null; then ui_hint "Таблицы нет: служба остановлена или используется iptables."; fi
  ui_pause
}

list_jails() { # имена jail из config.toml и config.d/*.toml
  $SUDO sh -c "cat '$F2B_CONF' '$F2B_CONFD'/*.toml 2>/dev/null" |
    sed -n 's/^\[jail\.\([A-Za-z0-9_-]*\)\].*/\1/p' | sort -u
}

pick_jail() { # результат в VAL; выбор только из существующих jail
  local -a js=()
  local i
  mapfile -t js < <(list_jails)
  if ((${#js[@]} == 0)); then
    ui_warn "Не удалось прочитать список jail из конфига."
    ask_value "Имя jail" "sshd" v_name "Только латиница, цифры, дефис, подчёркивание."
    return 0
  fi
  if ((${#js[@]} == 1)); then
    VAL="${js[0]}"
    ui_info "Jail: ${C_BLD}$VAL${C_RST}"
    return 0
  fi
  echo
  for i in "${!js[@]}"; do printf '   %s%d.%s %s\n' "$C_CYN" $((i + 1)) "$C_RST" "${js[$i]}"; done
  while true; do
    ask_value "Номер jail" "1" v_int "Введите номер из списка."
    if ((VAL >= 1 && VAL <= ${#js[@]})); then VAL="${js[$((VAL - 1))]}"; return 0; fi
    ui_warn "Нет такого номера."
  done
}

do_manual_ban() {
  ui_screen "5. Ручной бан и разбан"
  need_f2b || return 0
  ensure_sudo || return 0
  svc_active || { ui_err "Служба не запущена — команды бана работают через неё."; ui_pause; return 0; }
  echo "   1. Забанить IP"
  echo "   2. Разбанить IP"
  echo "   0. Назад"
  local c; printf '\n Ваш выбор (одна клавиша): '; read_one c
  [ "$c" = "1" ] || [ "$c" = "2" ] || return 0
  ask_value "IP-адрес (например 203.0.113.5)" "" v_ip "Нужен корректный IP без маски."
  local ip="$VAL"
  pick_jail
  local jail="$VAL"
  if [ "$c" = "1" ]; then
    if [ -n "$CLIENT_IP" ] && [ "$ip" = "$CLIENT_IP" ]; then
      ui_warn "Это IP вашей текущей SSH-сессии. Бан отрежет вас от сервера!"
      ask_yn "Всё равно забанить?" n || return 0
    elif conf_has_ip && grep -q "\"$ip\"" "$F2B_CONF" 2>/dev/null; then
      ui_warn "Адрес в белом списке (ignoreip)."
      ask_yn "Всё равно продолжить?" n || return 0
    fi
    ask_yn "Забанить $ip в jail $jail?" y && run f2b ban "$ip" --jail "$jail" && ui_ok "Готово."
  else
    ask_yn "Разбанить $ip в jail $jail?" y && run f2b unban "$ip" --jail "$jail" && ui_ok "Готово."
  fi
  ui_pause
}

do_check_filter() {
  ui_screen "6. Проверка фильтра (ничего не блокируется)"
  need_f2b || return 0
  ensure_sudo || return 0
  echo "   1. Проверить один шаблон на одной строке журнала"
  echo "   2. Прогнать файл журнала через jail (dry-run)"
  echo "   0. Назад"
  local c; printf '\n Ваш выбор (одна клавиша): '; read_one c
  case "$c" in
    1)
      ui_hint "Шаблон должен содержать метку <HOST>. Пример строки:"
      ui_hint '203.0.113.5 - - [20/Dec/2026:09:00:00 +0300] "POST /wp-login.php HTTP/1.1" 200 5000'
      local pat line
      printf ' %s?%s Шаблон (regex): ' "$C_YEL" "$C_RST"; read -r pat || exit 0
      printf ' %s?%s Строка журнала: ' "$C_YEL" "$C_RST"; read -r line || exit 0
      if [ -z "$pat" ] || [ -z "$line" ]; then ui_warn "Нужны и шаблон, и строка."; ui_pause; return 0; fi
      run f2b regex --pattern "$pat" --line "$line"
      ;;
    2)
      local def_log="/var/log/auth.log"
      if ! $SUDO test -f "$def_log"; then
        def_log="$RAF_DIR/.journal-sample.log"
        local u="ssh.service"
        systemctl list-unit-files 2>/dev/null | grep -q '^sshd\.service' && u="sshd.service"
        $SUDO journalctl "_SYSTEMD_UNIT=$u" -o short --no-pager -n 5000 >"$def_log" 2>/dev/null
        ui_info "auth.log нет — взяли записи SSH из journald: $def_log"
      fi
      ask_value "Путь к журналу" "$def_log" v_any
      local lp="$VAL"
      ask_value "Имя jail" "sshd" v_name "Только латиница, цифры, дефис, подчёркивание."
      if run f2b dry-run "$lp" --jail "$VAL"; then
        ui_ok "Прогон завершён."
        [ "$VAL" = "sshd" ] && state_set config_checked 1
      else
        ui_err "Прогон завершился с ошибкой."
      fi
      ;;
    *) return 0 ;;
  esac
  ui_pause
}

FOLLOWING=0
do_journal() {
  ui_screen "7. Журнал службы"
  ui_hint "Отдельного файла журнала у fail2ban-rs нет: записи хранит journald."
  ui_hint "Команда для просмотра:  journalctl -u fail2ban-rs"
  echo
  echo "   1. Последние 50 строк"
  echo "   2. Следить в реальном времени (выход — Ctrl+C)"
  echo "   3. Записи за сегодня"
  echo "   4. Только ошибки и предупреждения"
  echo "   0. Назад"
  local c; printf '\n Ваш выбор (одна клавиша): '; read_one c
  ensure_sudo || return 0
  case "$c" in
    1) $SUDO journalctl -u "$F2B_SERVICE" -n 50 --no-pager ;;
    2) FOLLOWING=1; $SUDO journalctl -u "$F2B_SERVICE" -f -n 20; FOLLOWING=0 ;;
    3) $SUDO journalctl -u "$F2B_SERVICE" --since today --no-pager ;;
    4) $SUDO journalctl -u "$F2B_SERVICE" -p warning --no-pager ;;
    *) return 0 ;;
  esac
  ui_pause
}

# ------------------------------------------------------------------------------
#  ПУНКТ 8. Отключить / включить fail2ban-rs
# ------------------------------------------------------------------------------
do_toggle() {
  ui_screen "8. Отключить / включить fail2ban-rs"
  need_f2b || return 0
  ensure_sudo || return 0
  echo
  ui_info "Сейчас: $(status_text)   Автозапуск: $(svc_enabled && echo включён || echo выключен)"
  echo
  echo "   1. Остановить временно (до перезагрузки или ручного запуска)"
  echo "   2. Остановить и убрать из автозапуска (файлы остаются)"
  echo "   3. Остановить, убрать из автозапуска и снять ВСЕ блокировки"
  echo "   4. Включить и запустить"
  echo "   5. Перезапустить"
  echo "   0. Назад"
  local c; printf '\n Ваш выбор (одна клавиша): '; read_one c
  case "$c" in
    1|2|3)
      ui_warn "Сервер останется без защиты от подбора паролей."
      ask_yn "Продолжить?" n || return 0
      case "$c" in
        1) run $SUDO systemctl stop "$F2B_SERVICE" ;;
        2) run $SUDO systemctl disable --now "$F2B_SERVICE" ;;
        3)
          run $SUDO systemctl disable --now "$F2B_SERVICE"
          # shellcheck disable=SC2086
          if $SUDO nft list table $F2B_NFT_TABLE >/dev/null 2>&1; then
            ui_info "Таблица nftables осталась — удаляем."
            # shellcheck disable=SC2086
            run $SUDO nft delete table $F2B_NFT_TABLE
          else
            ui_ok "Таблицы nftables нет: блокировки сняты вместе с остановкой службы."
          fi
          $SUDO iptables -S 2>/dev/null | grep -qi fail2ban && ui_warn "В iptables остались цепочки fail2ban — удалите их вручную."
          ;;
      esac
      sleep 1
      svc_active && ui_warn "Служба всё ещё работает." || ui_ok "Служба остановлена."
      ;;
    4) run $SUDO systemctl enable --now "$F2B_SERVICE"; sleep 1; svc_active && ui_ok "Служба работает." || ui_err "Не запустилась: sudo journalctl -u fail2ban-rs -n 30" ;;
    5) run $SUDO systemctl restart "$F2B_SERVICE"; sleep 1; svc_active && ui_ok "Служба работает." || ui_err "Не запустилась: sudo journalctl -u fail2ban-rs -n 30" ;;
    *) return 0 ;;
  esac
  ui_pause
}

# ------------------------------------------------------------------------------
#  ПУНКТ 9. Резервные копии
# ------------------------------------------------------------------------------
do_backups() {
  while true; do
    ui_screen "9. Резервные копии config.toml"
    echo
    local -a files=()
    mapfile -t files < <(ls -1t "$BACKUP_DIR"/config.toml.* 2>/dev/null)
    if ((${#files[@]} == 0)); then ui_info "Копий пока нет."; else
      local i
      for i in "${!files[@]}"; do
        printf '   %s%2d.%s %s  %s(%s)%s\n' "$C_CYN" $((i + 1)) "$C_RST" "$(basename "${files[$i]}")" "$C_DIM" "$(du -h "${files[$i]}" | cut -f1)" "$C_RST"
      done
    fi
    echo
    echo "   a. Создать копию сейчас        d. Показать отличия копии от текущего"
    echo "   r. Восстановить копию          c. Удалить старые (оставить 10)"
    echo "   0. Назад"
    local c; printf '\n Ваш выбор (одна клавиша): '; read_one c
    case "$c" in
      a) ensure_sudo && [ -f "$F2B_CONF" ] && backup_conf manual; ui_pause ;;
      d|r)
        if ((${#files[@]} == 0)); then ui_warn "Копий нет."; ui_pause; continue; fi
        ask_value "Номер копии" "1" v_int
        local f="${files[$((VAL - 1))]:-}"
        if [ -z "$f" ]; then ui_warn "Нет такой копии."; ui_pause; continue; fi
        if [ "$c" = "d" ]; then
          diff -u "$f" "$F2B_CONF" 2>/dev/null | less -R || true
        else
          ui_warn "Текущий файл будет заменён копией $(basename "$f")."
          if ask_yn "Восстановить?" n; then
            ensure_sudo && backup_conf before-restore && $SUDO tee "$F2B_CONF" <"$f" >/dev/null && ui_ok "Восстановлено."
            svc_active && ask_yn "Перезапустить службу?" y && run $SUDO systemctl restart "$F2B_SERVICE"
          fi
          ui_pause
        fi
        ;;
      c)
        if ((${#files[@]} > 10)); then
          ask_yn "Удалить $((${#files[@]} - 10)) старых копий?" n && printf '%s\n' "${files[@]:10}" | xargs -r rm -f -- && ui_ok "Готово."
        else ui_info "Удалять нечего."; fi
        ui_pause
        ;;
      0|q|Q|й|Й) return 0 ;;
    esac
  done
}

# ------------------------------------------------------------------------------
#  ПУНКТ 10. Обновление
# ------------------------------------------------------------------------------
do_update() {
  ui_screen "10. Обновление fail2ban-rs"
  need_f2b || return 0
  ensure_sudo || return 0
  ui_info "Текущая версия: $("$F2B_BIN" --version 2>/dev/null | head -1)"
  ask_value "Нужная версия (Enter — последняя, пример 1.2.1)" "" v_any
  local ver="$VAL"
  backup_conf before-update
  run curl -sSfL "$INSTALL_URL" -o "$INSTALLER" || { ui_err "Не удалось скачать установщик."; ui_pause; return 0; }
  chmod 600 "$INSTALLER"
  ask_yn "Открыть установщик для просмотра?" n && less "$INSTALLER"
  ask_yn "Запустить обновление?" y || return 0
  if [ -n "$ver" ]; then run $SUDO env FAIL2BAN_VERSION="$ver" bash "$INSTALLER"; else run $SUDO bash "$INSTALLER"; fi
  ui_info "Версия после: $("$F2B_BIN" --version 2>/dev/null | head -1)"
  svc_active && ask_yn "Перезапустить службу?" y && run $SUDO systemctl restart "$F2B_SERVICE"
  ui_pause
}

# ------------------------------------------------------------------------------
#  ПУНКТ 11. Полное удаление fail2ban-rs
# ------------------------------------------------------------------------------
do_uninstall() {
  ui_screen "11. Удаление fail2ban-rs и данных"
  ensure_sudo || return 0
  echo
  ui_title "Что будет удалено"
  echo "   • программа            $F2B_BIN"
  echo "   • служба               /etc/systemd/system/fail2ban-rs.service"
  echo "   • настройки            $F2B_CONF_DIR/  (config.toml, config.d/)"
  echo "   • список банов         $F2B_STATE_DIR/"
  echo "   • сокет                /var/run/fail2ban-rs/"
  echo "   • таблица nftables     $F2B_NFT_TABLE"
  ui_hint "Журнал службы хранит journald (journalctl -u fail2ban-rs), отдельного файла нет."
  ui_hint "Файлы /var/log/auth.log и журналы веб-сервера программа только читает — их не трогаем."
  echo
  ask_yn "Продолжить удаление?" n || return 0
  [ -f "$F2B_CONF" ] && ask_yn "Сделать итоговую копию config.toml в $BACKUP_DIR?" y && backup_conf final

  run $SUDO systemctl disable --now "$F2B_SERVICE" 2>/dev/null
  if [ ! -f "$INSTALLER" ]; then
    run curl -sSfL "$INSTALL_URL" -o "$INSTALLER" && chmod 600 "$INSTALLER"
  fi
  if [ -f "$INSTALLER" ]; then
    run $SUDO bash "$INSTALLER" --uninstall || ui_warn "Установщик с ключом --uninstall вернул ошибку."
  else
    ui_warn "Установщика нет — удаляем бинарник и службу вручную."
    run $SUDO rm -f "$F2B_BIN" /etc/systemd/system/fail2ban-rs.service
    run $SUDO systemctl daemon-reload
  fi

  if ask_yn "Удалить также настройки и список банов ($F2B_CONF_DIR, $F2B_STATE_DIR)?" y; then
    run $SUDO rm -rf "$F2B_CONF_DIR" "$F2B_STATE_DIR"
  else
    ui_info "Настройки и состояние оставлены."
  fi

  # shellcheck disable=SC2086
  if $SUDO nft list table $F2B_NFT_TABLE >/dev/null 2>&1; then
    ui_warn "Таблица $F2B_NFT_TABLE всё ещё есть."
    # shellcheck disable=SC2086
    ask_yn "Удалить её?" y && run $SUDO nft delete table $F2B_NFT_TABLE
  else
    ui_ok "Таблицы nftables нет."
  fi

  echo
  ui_warn "Журнал службы лежит в общем журнале systemd (/var/log/journal/ или /run/log/journal/)."
  ui_hint "Его очистка затрагивает записи ВСЕХ служб."
  if ask_yn "Очистить журнал systemd (оставить записи за последний 1 день)?" n; then
    run $SUDO journalctl --rotate
    run $SUDO journalctl --vacuum-time=1d
  fi

  state_set installed 0; state_set config_done 0; state_set config_checked 0
  have_f2b && ui_warn "Бинарник всё ещё найден: $(command -v fail2ban-rs)" || ui_ok "fail2ban-rs удалён."
  ui_hint "Если ставили через Cargo:  cargo uninstall fail2ban-rs"
  ui_hint "Базы GeoIP, свои скрипты и записи на стороне webhook удаляются вручную."
  log_action "uninstall done"
  ui_pause
}

# ------------------------------------------------------------------------------
#  ПУНКТ 12. Удаление скрипта
# ------------------------------------------------------------------------------
do_self_delete() {
  ui_screen "12. Удаление этого скрипта"
  echo
  ui_title "Будет удалено"
  echo "   • $RAF_DIR/$SCRIPT_NAME"
  echo "   • $INSTALLER"
  echo "   • $LOG_FILE и служебный файл состояния"
  ui_hint "fail2ban-rs останется на сервере и продолжит работать (удаляется пунктом 11)."
  echo
  local keep=1
  if ls "$BACKUP_DIR"/config.toml.* >/dev/null 2>&1; then
    ask_yn "Сохранить резервные копии конфига в $BACKUP_DIR?" y || keep=0
  fi
  printf ' %s?%s Для подтверждения введите слово %sУДАЛИТЬ%s (или DELETE): ' "$C_YEL" "$C_RST" "$C_BLD" "$C_RST"
  local w; read -r w || exit 0
  if [ "$w" != "УДАЛИТЬ" ] && [ "$w" != "DELETE" ]; then ui_info "Отменено."; ui_pause; return 0; fi

  rm -f -- "$INSTALLER" "$LOG_FILE" "$STATE_FILE" "$RAF_DIR/.config.toml.new"
  [ "$keep" -eq 0 ] && rm -rf -- "$BACKUP_DIR"
  rm -f -- "$RAF_DIR/$SCRIPT_NAME" "$SELF_PATH"
  rmdir "$BACKUP_DIR" 2>/dev/null
  rmdir "$RAF_DIR" 2>/dev/null
  echo
  ui_ok "Скрипт удалён."
  [ -d "$RAF_DIR" ] && ui_hint "В папке $RAF_DIR остались файлы (например, копии конфига)."
  exit 0
}

# ------------------------------------------------------------------------------
#  Главный цикл
# ------------------------------------------------------------------------------
on_int() {
  stty sane 2>/dev/null
  tput cnorm 2>/dev/null
  if [ "$FOLLOWING" -eq 1 ]; then return 0; fi
  echo; ui_warn "Прервано. Возврат в главное меню."
  sleep 1
  exec bash "$SELF_PATH"
}
trap on_int INT

main() {
  if [ ! -t 0 ] || [ ! -t 1 ]; then
    echo "Запустите скрипт в интерактивном терминале:  bash $SELF_PATH" >&2
    exit 1
  fi
  trap 'tput cnorm 2>/dev/null; stty sane 2>/dev/null' EXIT

  local n=${#MENU_NUM[@]} act k2 i
  while true; do
    render_main
    printf '\n %s↑↓%s выбор · %sEnter%s открыть · %sцифра%s быстрый переход · %sq%s выход\n' \
      "$C_CYN" "$C_RST" "$C_CYN" "$C_RST" "$C_CYN" "$C_RST" "$C_CYN" "$C_RST"
    tput civis 2>/dev/null
    read_key || exit 0
    tput cnorm 2>/dev/null
    act=""
    case "$KEY" in
      up|k)   SEL=$(((SEL + n - 1) % n)) ;;
      down|j) SEL=$(((SEL + 1) % n)) ;;
      home)   SEL=0 ;;
      end)    SEL=$((n - 1)) ;;
      enter|" ") act="${MENU_NUM[$SEL]}" ;;
      q|Q|й|Й) act=0 ;;
      [0-9])
        act="$KEY"
        if [ "$KEY" = "1" ]; then
          k2=""
          IFS= read -rsn1 -t 0.8 k2 || true
          case "$k2" in 0|1|2) act="1$k2" ;; esac
        fi
        ;;
    esac
    [ -z "$act" ] && continue
    for i in "${!MENU_NUM[@]}"; do
      [ "${MENU_NUM[$i]}" = "$act" ] && SEL=$i
    done
    case "$act" in
      1) do_install ;;
      2) do_wizard ;;
      3) do_bans ;;
      4) do_status ;;
      5) do_manual_ban ;;
      6) do_check_filter ;;
      7) do_journal ;;
      8) do_toggle ;;
      9) do_backups ;;
      10) do_update ;;
      11) do_uninstall ;;
      12) do_self_delete ;;
      0) clear 2>/dev/null; echo " До встречи!"; exit 0 ;;
    esac
  done
}

main "$@"
