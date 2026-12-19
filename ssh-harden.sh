#!/usr/bin/env bash
# ssh-harden.sh v4 — интерактивное усиление безопасности SSH (Debian/Ubuntu + ufw)
# Запуск:  sudo ./ssh-harden.sh            (интерактивно)
#          sudo ./ssh-harden.sh --defaults (рекомендуемые значения, без вопросов)
# Папка запусков: /root/ssh-harden-backup/<дата-время>/ (backup/, after/, changes.diff, report.txt, restore.sh)
# Индекс всех запусков: /root/ssh-harden-backup/history.log
# Экран очищается на каждом шаге, справа — живая панель: бэкап, прогресс, выбранные параметры.
# Панель включается при ширине терминала от 116 колонок и высоте от 24 строк.

set -u
export LC_ALL=C.UTF-8
export PATH="$PATH:/usr/sbin:/sbin"

DEFAULTS=0
for a in "$@"; do
  case $a in
    --defaults) DEFAULTS=1 ;;
    -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
    *) echo "Неизвестный параметр: $a"; exit 1 ;;
  esac
done

# ───────────────────────── Оформление и раскладка экрана ─────────────────────────
if [[ -t 1 ]]; then
  R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; C=$'\e[36m'; B=$'\e[1m'; D=$'\e[2m'; N=$'\e[0m'
  BGR=$'\e[41;97;1m'; BGG=$'\e[42;30;1m'
else
  R=''; G=''; Y=''; C=''; B=''; D=''; N=''; BGR=''; BGG=''
fi

COLS=$(tput cols 2>/dev/null); COLS=${COLS:-80}
ROWS=$(tput lines 2>/dev/null); ROWS=${ROWS:-24}
PW=44            # ширина панели
PIN=40           # ширина текста внутри панели
WIDE=0
if [[ -t 1 ]] && ((COLS >= 116)) && ((ROWS >= 24)); then WIDE=1; fi
PCOL=$((COLS - PW))
if ((WIDE)); then LW=$((PCOL - 3)); else LW=$((COLS - 2)); fi   # ширина левой области
W=$((LW < 72 ? LW : 72))                                         # ширина линий/плашек
CLIPW=$LW

rep()  { local s="" i; for ((i=0;i<$2;i++)); do s+="$1"; done; printf '%s' "$s"; }
pad()  { local s=$1 w=$2 n=${#1}; printf '%s%*s' "$s" $((w>n?w-n:0)) ''; }
clip() { local l; while IFS= read -r l; do echo "${l:0:$CLIPW}"; done; }
section() { echo; echo -e "${B}${C}■ $1${N}"; echo -e "${D}$(rep ─ $W)${N}"; }
kv()   { printf "  ${D}%s${N} %s\n" "$(pad "$1" 26)" "$2"; }
note() { echo -e "  ${D}ℹ $*${N}"; }
bar()  { echo -e "$1$(pad "  $2" $W)${N}"; }
clear_screen() { [[ -t 1 ]] && printf '\e[2J\e[H'; return 0; }

DONE=(); WARNS=(); KEYS_ADDED=(); DROP_CHANGED=()
STAMP=$(date +%Y%m%d-%H%M%S)
CONF=/etc/ssh/sshd_config
BAK="$CONF.bak.$STAMP"
DROPDIR=/etc/ssh/sshd_config.d
BACKUP_ROOT=/root/ssh-harden-backup
BACKUP_DIR=""
BK=""                      # подпапка с копиями оригиналов
HISTORY="$BACKUP_ROOT/history.log"
PREV=(); PREV_COUNT=0
CREATED_USERS=(); SVC_CHANGES=(); DRIFT_NOTE=""
UNREAD=0
CUR_STEP=0; CUR_TITLE=""
declare -A NEW OLD
ORDER=(Port PubkeyAuthentication PasswordAuthentication PermitEmptyPasswords PermitRootLogin X11Forwarding LogLevel MaxAuthTries AllowUsers)
STEP_NAMES=("" "Проверки и бэкап" "Пользователи" "Порт SSH" "Публичные ключи" "Параметры sshd" "ufw и перезапуск" "Итоговый отчёт")
STEP_ST=("" pending pending pending pending pending pending pending)

# ───────────────────────── Правая панель ─────────────────────────
ptop()  { printf '%s┌%s┐%s\n' "$D" "$(rep ─ $((PW-2)))" "$N"; }
psep()  { printf '%s├%s┤%s\n' "$D" "$(rep ─ $((PW-2)))" "$N"; }
pbot()  { printf '%s└%s┘%s\n' "$D" "$(rep ─ $((PW-2)))" "$N"; }
pl()    { local t=${1:0:$PIN} c=${2:-}; printf '%s│%s %s%s%s %s│%s\n' "$D" "$N" "$c" "$(pad "$t" $PIN)" "$N" "$D" "$N"; }
wrap_pl() { local s=$1 c=${2:-}; while [[ -n $s ]]; do pl "${s:0:$PIN}" "$c"; s=${s:$PIN}; done; }

panel_lines() {
  local i k v sym col
  ptop
  if [[ -n $BACKUP_DIR && -d $BACKUP_DIR ]]; then
    pl "▣ БЭКАП СОЗДАН" "$BGG"
    pl "Каталог бэкапов:" "$D"
    wrap_pl "$BACKUP_DIR/" "$G$B"
    pl "Конфиг sshd (рядом):" "$D"
    wrap_pl "$BAK" "$G$B"
    pl "Внутри: backup/ report.txt restore.sh" "$D"
    pl "Прошлых запусков: $PREV_COUNT" "$D"
  else
    pl "▣ БЭКАП" "$Y$B"
    pl "будет создан на шаге 1" "$D"
  fi
  psep
  if ((ROWS >= 32)); then
    pl "ПРОГРЕСС" "$B"
    for i in 1 2 3 4 5 6 7; do
      case ${STEP_ST[$i]} in
        done)   sym="✔"; col=$G ;;
        active) sym="▶"; col="$Y$B" ;;
        *)      sym="○"; col=$D ;;
      esac
      pl "$sym $i. ${STEP_NAMES[$i]}" "$col"
    done
  else
    local pb=""
    for i in 1 2 3 4 5 6 7; do
      case ${STEP_ST[$i]} in done) pb+="▰" ;; active) pb+="▶" ;; *) pb+="▱" ;; esac
    done
    pl "Шаг $CUR_STEP из 7  $pb" "$B"
  fi
  psep
  pl "ПАРАМЕТРЫ" "$B"
  for k in "${ORDER[@]}"; do
    if [[ -n ${NEW[$k]:-} ]]; then sym="✔"; col=$G; v=${NEW[$k]}; else sym="○"; col=$D; v="…"; fi
    pl "$sym $(pad "$k" 22) ${v:0:14}" "$col"
  done
  psep
  pl "⚠ предупр.: ${#WARNS[@]} · ключей добавлено: ${#KEYS_ADDED[@]}" "$D"
  pbot
}

draw_panel() {
  ((WIDE)) || return 0
  local row=1 line max=$((ROWS-1))
  printf '\e7'
  while IFS= read -r line; do
    ((row > max)) && break
    printf '\e[%d;%dH%s' "$row" "$PCOL" "$line"
    row=$((row+1))
  done < <(panel_lines)
  printf '\e8'
  return 0
}

compact_panel() {
  [[ -t 1 ]] || return 0
  local i pb=""
  for i in 1 2 3 4 5 6 7; do
    case ${STEP_ST[$i]} in done) pb+="${G}✔${N} " ;; active) pb+="${Y}${B}▶${N} " ;; *) pb+="${D}○${N} " ;; esac
  done
  echo -e "  ${D}Прогресс:${N} $pb"
  if [[ -n $BACKUP_DIR && -d $BACKUP_DIR ]]; then
    echo -e "  ${G}${B}▣ Бэкап:${N} ${G}$BACKUP_DIR/${N}"
    echo -e "  ${G}${B}▣ Рядом:${N} ${G}$BAK${N}"
  fi
  echo
}

refresh() { # очистка экрана, шапка шага и обновление панели
  if ((UNREAD)) && ! ((DEFAULTS)); then read -r -p "  ⏎ Enter — продолжить... " _; fi
  UNREAD=0
  clear_screen
  echo -e "${C}${B}🔐 SSH HARDENING${N} ${D}· шаг $CUR_STEP из 7 · $CUR_TITLE${N}"
  echo -e "${D}$(rep ─ $W)${N}"
  if ((WIDE)); then draw_panel; else compact_panel; fi
}

step() { # step N "название"
  local i
  CUR_STEP=$1; CUR_TITLE=$2
  for i in 1 2 3 4 5 6 7; do
    if ((i < CUR_STEP)); then STEP_ST[$i]=done
    elif ((i == CUR_STEP)); then STEP_ST[$i]=active
    else STEP_ST[$i]=pending; fi
  done
  refresh
}

# ───────────────────────── Вывод статусов ─────────────────────────
ok()       { DONE+=("$*"); echo -e "  ${G}✔${N} $*"; draw_panel; }
warn()     { WARNS+=("$*"); UNREAD=1; echo -e "  ${Y}⚠ [ВНИМАНИЕ]${N} $*"; draw_panel; }
say_warn() { UNREAD=1; echo -e "  ${Y}⚠ [ВНИМАНИЕ]${N} $*"; }
die()      {
  echo -e "\n${R}${B}✖ ОШИБКА:${N} $*" >&2
  [[ -n $BACKUP_DIR && -d $BACKUP_DIR ]] && echo -e "${D}  Бэкапы лежат здесь: $BACKUP_DIR${N}" >&2
  exit 1
}

ask_yn() { # ask_yn "вопрос" y|n
  local q=$1 d=$2 a hint
  if ((DEFAULTS)); then [[ $d == y ]]; return; fi
  [[ $d == y ]] && hint="Y/n" || hint="y/N"
  UNREAD=0
  while true; do
    read -r -p "  ? $q [$hint]: " a
    a=${a:-$d}
    case ${a,,} in y|yes|д|да) return 0 ;; n|no|н|нет) return 1 ;; esac
  done
}

cur_val() { sshd -T 2>/dev/null | awk -v k="${1,,}" '$1==k{$1="";sub(/^ /,"");print;exit}'; }

# ───────────────────────── История запусков ─────────────────────────
fmt_stamp() { local n=$1; echo "${n:0:4}-${n:4:2}-${n:6:2} ${n:9:2}:${n:11:2}:${n:13:2}"; }
run_summary() { if [[ -s $1/summary.txt ]]; then head -1 "$1/summary.txt"; else echo "не завершён (прерван)"; fi; }
list_prev() { # последние 5 запусков
  local i d start=$((PREV_COUNT > 5 ? PREV_COUNT - 5 : 0))
  for ((i=start; i<PREV_COUNT; i++)); do
    d=${PREV[$i]}
    echo "    $(fmt_stamp "${d##*/}")  $(run_summary "$d")"
  done
}

# ───────────────────────── Шаг 1. Проверки и бэкап ─────────────────────────
step 1 "Проверки и бэкап"
note "Скрипт сменит порт SSH, отключит вход по паролю и настроит ufw."
note "Перед любыми изменениями будут сделаны бэкапы (путь — в панели справа)."
((DEFAULTS)) && note "Режим --defaults: рекомендуемые значения, без вопросов"
echo
[[ $EUID -eq 0 ]] || die "Запустите от root (или через sudo)."
[[ -t 0 || $DEFAULTS -eq 1 ]] || die "Нужен интерактивный терминал (или флаг --defaults)."
command -v sshd >/dev/null || die "sshd не найден. Установите openssh-server."
command -v ssh-keygen >/dev/null || die "ssh-keygen не найден."
mkdir -p /run/sshd

if ! command -v ufw >/dev/null; then
  say_warn "ufw не установлен."
  if ask_yn "Установить ufw?" y; then
    apt-get update -qq && apt-get install -y ufw >/dev/null || die "Не удалось установить ufw."
    ok "Установлен ufw"
  else
    die "Без ufw скрипт не продолжает."
  fi
fi

# Папка бэкапов: проверяем наличие, смотрим прошлые запуски, создаём новую подпапку с датой и временем
if [[ -d $BACKUP_ROOT ]]; then
  mapfile -t PREV < <(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*-[0-9]*' | sort)
  PREV_COUNT=${#PREV[@]}
  ok "Папка бэкапов найдена, прошлых запусков: $PREV_COUNT"
else
  mkdir -p "$BACKUP_ROOT"
  ok "Папка бэкапов создана (это первый запуск)"
fi
chmod 700 "$BACKUP_ROOT"
BACKUP_DIR="$BACKUP_ROOT/$STAMP"
BK="$BACKUP_DIR/backup"
mkdir -p "$BK/sshd_config.d" "$BK/ufw" "$BACKUP_DIR/after" && chmod 700 "$BACKUP_DIR"
cp -p "$CONF" "$BAK" || die "Не удалось создать бэкап конфига."
cp -p "$CONF" "$BK/sshd_config"
[[ -d $DROPDIR ]] && cp -pr "$DROPDIR/." "$BK/sshd_config.d/" 2>/dev/null
cp -p /etc/ufw/*.rules /etc/ufw/ufw.conf "$BK/ufw/" 2>/dev/null
ufw status >"$BK/ufw-status-before.txt" 2>&1
sshd -T 2>/dev/null | sort >"$BK/effective-before.txt"
ok "Создана папка запуска: $STAMP"
ok "Бэкап конфига рядом: $BAK"

# Сверка с прошлым запуском: не менялся ли конфиг вручную после него
if ((PREV_COUNT > 0)); then
  LAST=${PREV[$((PREV_COUNT-1))]}
  if [[ -f $LAST/after/sshd_config ]]; then
    if ! cmp -s "$LAST/after/sshd_config" "$BK/sshd_config" \
       || { [[ -d $LAST/after/sshd_config.d ]] && ! diff -rq "$LAST/after/sshd_config.d" "$BK/sshd_config.d" >/dev/null 2>&1; }; then
      { diff -u "$LAST/after/sshd_config" "$BK/sshd_config"
        diff -ruN "$LAST/after/sshd_config.d" "$BK/sshd_config.d"; } >"$BACKUP_DIR/drift-since-previous.diff" 2>/dev/null
      DRIFT_NOTE="Конфиг SSH менялся вне скрипта после запуска $(fmt_stamp "${LAST##*/}")"
      warn "$DRIFT_NOTE"
    else
      ok "Конфиг не менялся с прошлого запуска ($(fmt_stamp "${LAST##*/}"))"
    fi
  fi
fi

OLD_PORT=$(cur_val port); OLD_PORT=${OLD_PORT:-22}
SVC=ssh; systemctl list-unit-files 2>/dev/null | grep -q '^ssh\.service' || SVC=sshd
SOCKET=0
if systemctl is-enabled ssh.socket >/dev/null 2>&1 || systemctl is-active ssh.socket >/dev/null 2>&1; then SOCKET=1; fi
UFW_WAS=$(ufw status | head -1)

echo; echo -e "  ${B}Текущее состояние${N}"
kv "Порт SSH"               "$OLD_PORT"
kv "PasswordAuthentication" "$(cur_val passwordauthentication)"
kv "PermitRootLogin"        "$(cur_val permitrootlogin)"
kv "Служба"                 "$SVC (socket: $([[ $SOCKET -eq 1 ]] && echo да || echo нет))"
kv "ufw"                    "$UFW_WAS"
if ((PREV_COUNT > 0)); then
  echo; echo -e "  ${B}Предыдущие запуски${N} ${D}(последние 5 из $PREV_COUNT)${N}"
  list_prev | clip
else
  echo; note "Это первый запуск: истории пока нет."
fi
((DEFAULTS)) || { echo; read -r -p "  ⏎ Enter — продолжить... " _; }

rollback() {
  cp -p "$BAK" "$CONF"
  [[ -d $BK/sshd_config.d ]] && cp -pr "$BK/sshd_config.d/." "$DROPDIR/" 2>/dev/null
}

# ───────────────────────── Шаг 2. Пользователи ─────────────────────────
step 2 "Пользователи"

list_users() { awk -F: '$3>=1000 && $3<65534 && $7!="" && $7!~/(nologin|false)$/ {print $1}' /etc/passwd; }
user_af() { echo "$(getent passwd "$1" | cut -d: -f6)/.ssh/authorized_keys"; }
key_count() {
  local af; af=$(user_af "$1")
  if [[ -s $af ]]; then ssh-keygen -l -f "$af" 2>/dev/null | wc -l; else echo 0; fi
}

create_user() {
  local name
  while true; do
    read -r -p "  ? Имя нового пользователя: " name
    [[ $name =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { echo "  Допустимо: a-z, 0-9, _ и -, начинать с буквы."; continue; }
    id "$name" >/dev/null 2>&1 && { echo "  Пользователь уже существует."; continue; }
    break
  done
  adduser --disabled-password --gecos "" "$name" >/dev/null || die "Не удалось создать пользователя."
  if getent group sudo >/dev/null; then usermod -aG sudo "$name"; else usermod -aG wheel "$name" 2>/dev/null; fi
  CREATED_USERS+=("$name")
  ok "Создан пользователь $name (группа sudo)"
  note "Вход по паролю через SSH будет отключён; пароль нужен только для sudo."
  if ask_yn "Задать пароль для sudo сейчас?" y; then passwd "$name"; fi
}

mapfile -t USERS < <(list_users)
if ((${#USERS[@]} == 0)); then
  say_warn "Обычных пользователей нет. PermitRootLogin no без них = потеря доступа."
  ((DEFAULTS)) && die "В режиме --defaults пользователя создать нельзя. Создайте его вручную."
  ask_yn "Создать пользователя с sudo?" y || die "Без обычного пользователя продолжать нельзя."
  create_user
elif ! ((DEFAULTS)); then
  ask_yn "Создать ещё одного пользователя с sudo?" n && create_user
fi

mapfile -t USERS < <(list_users)
((${#USERS[@]})) || die "Пользователей нет."
((DEFAULTS)) || refresh
echo -e "  ${B}Обычные пользователи${N}"
for u in "${USERS[@]}"; do
  n=$(key_count "$u")
  if ((n > 0)); then echo -e "    ${G}●${N} $(pad "$u" 18) ключей: $n"
  else echo -e "    ${Y}○${N} $(pad "$u" 18) ключей: 0"; fi
done
echo

DEF_ALLOW=$(cur_val allowusers)
valid_def=1
for u in $DEF_ALLOW; do [[ " ${USERS[*]} " == *" $u "* ]] || valid_def=0; done
if [[ -z $DEF_ALLOW || $valid_def -eq 0 ]]; then DEF_ALLOW="${USERS[*]}"; fi

while true; do
  if ((DEFAULTS)); then ans=$DEF_ALLOW
  else
    read -r -p "  ? Кому разрешить вход (через пробел) [$DEF_ALLOW]: " ans
    UNREAD=0
    ans=${ans:-$DEF_ALLOW}
  fi
  bad=0
  for u in $ans; do [[ " ${USERS[*]} " == *" $u "* ]] || { echo "  Нет такого пользователя: $u"; bad=1; }; done
  ((bad)) && { ((DEFAULTS)) && die "Некорректный список пользователей."; continue; }
  [[ -n $ans ]] && break
done
read -ra ALLOWED <<<"$ans"
NEW[AllowUsers]="${ALLOWED[*]}"
ok "Вход разрешён пользователям: ${ALLOWED[*]}"
((DEFAULTS)) || sleep 1

# ───────────────────────── Шаг 3. Порт ─────────────────────────
step 3 "Порт SSH"

port_busy() { ss -H -tln 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1$"; }
check_port() {
  local p=$1
  [[ $p =~ ^[0-9]+$ ]] || { echo "  Нужно число."; return 1; }
  if ((p < 1024)); then say_warn "Порты < 1024 привилегированные, часто заняты системой."; return 1; fi
  ((p == 1024)) && { echo "  Порт должен быть больше 1024."; return 1; }
  ((p > 65535)) && { echo "  Максимум 65535."; return 1; }
  ((p == 22)) && { echo "  Порт 22 не подходит: цель — сменить порт."; return 1; }
  if [[ $p != "$OLD_PORT" ]] && port_busy "$p"; then echo "  Порт $p уже занят."; return 1; fi
  return 0
}
random_port() { local p; while true; do p=$(shuf -i 10000-65000 -n1); port_busy "$p" || { echo "$p"; return; }; done; }

if [[ $OLD_PORT != 22 ]] && check_port "$OLD_PORT" >/dev/null 2>&1; then DEF_PORT=$OLD_PORT; else DEF_PORT=$(random_port); fi
UNREAD=0

echo -e "  ${B}${C}▸ Port${N}"
echo -e "    ${D}Что делает${N}   TCP-порт, на котором слушает SSH"
echo -e "    ${D}Значения${N}     1025–65535 (не 22, не занят)"
echo -e "    ${D}Рекомендую${N}   ${G}$DEF_PORT${N} (нестандартный — меньше мусорных сканов)"
echo -e "    ${D}Сейчас${N}       $OLD_PORT"
while true; do
  if ((DEFAULTS)); then p=$DEF_PORT; else read -r -p "  ? Ваш выбор [$DEF_PORT]: " p; UNREAD=0; p=${p:-$DEF_PORT}; fi
  check_port "$p" && break
  ((DEFAULTS)) && die "Порт $p не подходит."
done
NEW[Port]=$p
PORT=$p
ok "Выбран порт SSH: $PORT"
((DEFAULTS)) || sleep 1

# ───────────────────────── Шаг 4. Публичные ключи ─────────────────────────
step 4 "Публичные ключи"

add_key() { # 0 добавлен, 1 ошибка/отмена, 2 дубликат
  local u=$1 af key tmp blob home grp fp
  af=$(user_af "$u"); home=$(dirname "$(dirname "$af")"); grp=$(id -gn "$u")
  note "Формат: ssh-ed25519 AAAA... comment (содержимое файла .pub)"
  read -r -p "  ? Публичный ключ (пусто = отмена): " key
  UNREAD=0
  key=$(sed 's/^[[:space:]]*//;s/[[:space:]]*$//' <<<"$key")
  [[ -z $key ]] && return 1
  [[ $key == *PRIVATE* ]] && { echo "  Это приватный ключ! Нужен публичный (.pub)."; return 1; }
  tmp=$(mktemp); echo "$key" >"$tmp"
  if ! fp=$(ssh-keygen -l -f "$tmp" 2>/dev/null); then rm -f "$tmp"; echo "  Неверный формат ключа."; return 1; fi
  rm -f "$tmp"
  blob=$(awk '{for(i=1;i<=NF;i++) if($i ~ /^(ssh-|ecdsa-|sk-)/){print $(i+1); exit}}' <<<"$key")
  if [[ -s $af ]] && grep -qF -- "$blob" "$af"; then note "Такой ключ уже есть — не добавляю."; return 2; fi
  install -d -m 700 -o "$u" -g "$grp" "$home/.ssh"
  [[ -f $af ]] || install -m 600 -o "$u" -g "$grp" /dev/null "$af"
  [[ -s $af && -n $(tail -c1 "$af") ]] && echo >>"$af"
  echo "$key" >>"$af"
  chmod 600 "$af"; chown "$u:$grp" "$af"
  KEYS_ADDED+=("$u: $fp")
  ok "Пользователю $u добавлен ключ"
  return 0
}

for u in "${ALLOWED[@]}"; do
  ((DEFAULTS)) || refresh
  echo -e "  ${B}Пользователь $u${N}"
  af=$(user_af "$u")
  n=$(key_count "$u")
  if ((n > 0)); then
    echo -e "  ${D}Отпечатки ключей:${N}"; ssh-keygen -l -f "$af" | sed 's/^/     /' | clip
    if ! ((DEFAULTS)) && ask_yn "Добавить ещё один ключ?" n; then add_key "$u"; fi
  else
    ((DEFAULTS)) && die "У $u нет ключей, а в режиме --defaults их не добавить. Остановка: пароли не трогаю."
    say_warn "У $u нет ни одного ключа."
    until add_key "$u"; do
      read -r -p "  ? Повторить ввод ключа? [Y/n]: " r
      UNREAD=0
      [[ ${r,,} == n ]] && die "У $u нет ключа. Остановка: вход по паролю не отключаю."
    done
  fi
  [[ $(key_count "$u") -gt 0 ]] || die "У $u нет рабочего ключа. Остановка."
  ok "У $u есть рабочий ключ (всего: $(key_count "$u"))"
  ((DEFAULTS)) || sleep 1
done

# ───────────────────────── Шаг 5. Параметры sshd ─────────────────────────
step 5 "Параметры sshd"

ask_param() { # name desc values rec why valid_regex unsafe_regex
  local name=$1 desc=$2 vals=$3 rec=$4 why=$5 valid=$6 unsafe=$7 cur ans
  cur=$(cur_val "$name"); cur=${cur:--}
  ((DEFAULTS)) || refresh
  while true; do
    if ((DEFAULTS)); then ans=$rec
    else
      echo -e "  ${B}${C}▸ $name${N}"
      echo -e "    ${D}Что делает${N}   $desc"
      echo -e "    ${D}Значения${N}"; echo -e "$vals" | sed 's/^/                 /'
      echo -e "    ${D}Рекомендую${N}   ${G}$rec${N} ($why)"
      echo -e "    ${D}Сейчас${N}       $cur"
      read -r -p "  ? Ваш выбор [$rec]: " ans
      UNREAD=0
      ans=${ans:-$rec}
    fi
    if [[ $name == LogLevel ]]; then ans=${ans^^}; else ans=${ans,,}; fi
    if ! [[ $ans =~ $valid ]]; then
      echo "  Недопустимое значение."; ((DEFAULTS)) && die "Некорректное значение $name."; continue
    fi
    if [[ -n $unsafe && $ans =~ $unsafe ]]; then
      say_warn "$name $ans — небезопасный выбор."
      ask_yn "Подтвердить небезопасное значение?" n || continue
      WARNS+=("Выбрано небезопасное значение: $name $ans")
    fi
    NEW[$name]=$ans
    draw_panel
    return
  done
}

while true; do
  ask_param PubkeyAuthentication "вход по публичному ключу" \
    "yes - вход по ключу разрешён\nno  - запрещён (без паролей доступа не будет)" \
    yes "иначе входить будет нечем" '^(yes|no)$' '^no$'
  ask_param PasswordAuthentication "вход по паролю" \
    "yes - вход по паролю разрешён\nno  - только по ключу" \
    no "пароли подбираются ботами" '^(yes|no)$' '^yes$'
  if [[ ${NEW[PubkeyAuthentication]} == no && ${NEW[PasswordAuthentication]} == no ]]; then
    echo -e "  ${R}✖ [ОТКАЗ]${N} Нельзя отключить и ключи, и пароли — доступа не останется."
    ((DEFAULTS)) && die "Конфликт параметров."
    unset 'NEW[PubkeyAuthentication]' 'NEW[PasswordAuthentication]'
    UNREAD=1
    continue
  fi
  break
done

ask_param PermitEmptyPasswords "вход с пустым паролем" \
  "yes - пустой пароль допустим\nno  - запрещён" no "пустой пароль — открытая дверь" '^(yes|no)$' '^yes$'

while true; do
  ask_param PermitRootLogin "вход под root" \
    "yes - разрешён (в т.ч. по паролю)\nno  - запрещён полностью\nprohibit-password - только по ключу\nforced-commands-only - ключ с фиксированной командой" \
    no "если есть обычный пользователь с sudo" '^(yes|no|prohibit-password|forced-commands-only)$' '^yes$'
  if [[ ${NEW[PermitRootLogin]} == no ]]; then
    has_sudo=0
    for u in "${ALLOWED[@]}"; do id -nG "$u" | grep -qwE 'sudo|wheel|admin' && has_sudo=1; done
    ((has_sudo)) || warn "Ни у кого из разрешённых нет sudo — администрировать будет нечем."
  fi
  break
done

ask_param X11Forwarding "проброс графических приложений через SSH" \
  "yes - разрешён\nno  - запрещён" no "если на сервере нет GUI" '^(yes|no)$' '^yes$'
ask_param LogLevel "подробность логов sshd" \
  "QUIET, FATAL, ERROR - минимум\nINFO - стандартный\nVERBOSE - плюс отпечатки ключей при входе\nDEBUG - отладка (лишние данные в логах)" \
  INFO "VERBOSE удобен для аудита" '^(QUIET|FATAL|ERROR|INFO|VERBOSE|DEBUG|DEBUG1|DEBUG2|DEBUG3)$' '^(QUIET|FATAL|DEBUG.*)$'
ask_param MaxAuthTries "число попыток входа за одно соединение" \
  "число ≥ 1 (чем меньше, тем жёстче; 3–4 — разумно)" 3 "хватает на опечатки" '^[1-9][0-9]*$' '^([7-9]|[1-9][0-9]+)$'

# Подтверждение: сводка было → станет
((DEFAULTS)) || refresh
echo -e "  ${B}Сводка: было → станет${N}"
echo -e "  ${D}$(pad Параметр 24)$(pad Было 20)Станет${N}"
for k in "${ORDER[@]}"; do
  o=$(cur_val "$k"); OLD[$k]=$o
  if [[ ${o,,} == "${NEW[$k],,}" ]]; then mark="${D}=${N}"; else mark="${Y}●${N}"; fi
  echo -e "  $(pad "$k" 24)$(pad "${o:--}" 20)${B}$(pad "${NEW[$k]:0:18}" 18)${N} $mark"
done
echo -e "  ${D}● — изменится, = — без изменений${N}"
echo
ask_yn "Записать изменения в $CONF?" y || { echo "  Отменено, ничего не изменено. Бэкап: $BACKUP_DIR"; exit 0; }

set_opt() { # set_opt key value : замена на месте (в т.ч. #Key), иначе добавление до первого Match
  local k=$1 v=$2 t; t=$(mktemp)
  awk -v k="$k" -v v="$v" '
  BEGIN{lk=tolower(k); done=0; inm=0}
  {
    line=$0
    if(!inm && line ~ /^[[:space:]]*[Mm]atch[[:space:]]/){ if(!done){print k" "v; done=1}; inm=1 }
    if(!inm){
      iscom=(line ~ /^[[:space:]]*#/)
      cand=line
      if(iscom){ if(line ~ /^[[:space:]]*#[A-Za-z]/){ sub(/^[[:space:]]*#/,"",cand) } else { print line; next } }
      n=split(cand,a,/[[:space:]]+/)
      idx=1; if(a[1]=="") idx=2
      if(tolower(a[idx])==lk){
        if(!done){ print k" "v; done=1; next }
        if(!iscom){ print "#" line; next }
      }
    }
    print line
  }
  END{ if(!done) print k" "v }' "$CONF" >"$t" && cat "$t" >"$CONF"
  rm -f "$t"
}

fix_dropins() { # комментируем управляемые параметры в drop-in файлах
  local f t keys
  keys=$(printf '%s ' "${ORDER[@]}" | tr 'A-Z' 'a-z')
  shopt -s nullglob
  for f in "$DROPDIR"/*.conf; do
    t=$(mktemp)
    awk -v keys="$keys" '
    BEGIN{n=split(keys,K," "); for(i=1;i<=n;i++)S[K[i]]=1}
    /^[[:space:]]*[Mm]atch[[:space:]]/{inm=1}
    { if(!inm && $0 !~ /^[[:space:]]*#/ && NF>0 && (tolower($1) in S)){ print "# [ssh-harden] " $0; next } print }' "$f" >"$t"
    if ! cmp -s "$t" "$f"; then
      cat "$t" >"$f"
      DROP_CHANGED+=("$f")
      ok "Drop-in переопределял параметры (закомментировано): ${f##*/}"
    fi
    rm -f "$t"
  done
  shopt -u nullglob
}

for k in "${ORDER[@]}"; do set_opt "$k" "${NEW[$k]}"; done
ok "Параметры записаны в $CONF"
fix_dropins

if ! sshd -t 2>/tmp/sshd_test.err; then
  cat /tmp/sshd_test.err >&2
  rollback
  die "sshd -t нашёл ошибки. Конфиг восстановлен из бэкапа."
fi
ok "Конфиг проверен: sshd -t без ошибок"

for k in "${ORDER[@]}"; do
  eff=$(cur_val "$k")
  [[ ${eff,,} == "${NEW[$k],,}" ]] || warn "Фактическое значение $k = '${eff:0:30}', ожидалось '${NEW[$k]:0:30}'"
done
((DEFAULTS)) || { echo; read -r -p "  ⏎ Enter — продолжить к ufw... " _; UNREAD=0; }

# ───────────────────────── Шаг 6. ufw ─────────────────────────
step 6 "ufw и перезапуск sshd"
ufw allow "${PORT}/tcp" >/dev/null || { rollback; die "Не удалось добавить правило ufw."; }
ok "ufw: разрешён порт ${PORT}/tcp (до перезапуска sshd)"

if ((SOCKET)); then
  note "Найдена socket-активация (ssh.socket): отключаю, порт берётся из sshd_config."
  systemctl disable --now ssh.socket >/dev/null 2>&1
  rm -f /etc/systemd/system/ssh.service.d/00-socket.conf
  systemctl daemon-reload
  systemctl enable "$SVC" >/dev/null 2>&1
  SVC_CHANGES+=("ssh.socket: включён → отключён (порт задаёт sshd_config)")
  ok "ssh.socket отключён, используется $SVC.service"
fi

systemctl restart "$SVC" || { rollback; systemctl restart "$SVC"; die "Не удалось перезапустить $SVC. Конфиг восстановлен."; }

listening=0
for _ in $(seq 1 10); do
  if port_busy "$PORT"; then listening=1; break; fi
  sleep 1
done
if ((!listening)); then
  rollback; systemctl restart "$SVC"
  die "sshd не слушает порт $PORT. Конфиг восстановлен, правила порта 22 не тронуты."
fi
SVC_CHANGES+=("$SVC.service: перезапущен, слушает порт $PORT")
ok "Служба $SVC перезапущена и слушает порт $PORT"

for old in 22 "$OLD_PORT"; do
  [[ $old == "$PORT" ]] && continue
  ufw delete allow "$old/tcp" >/dev/null 2>&1
done
ufw delete allow OpenSSH >/dev/null 2>&1
ok "ufw: старые правила SSH (22/tcp, OpenSSH) удалены"

if ufw status | head -1 | grep -q 'Status: active'; then
  ok "ufw активен"
else
  say_warn "ufw выключен. Правило для порта $PORT уже добавлено."
  say_warn "После включения закроются все порты, кроме разрешённых!"
  if ((DEFAULTS)); then
    warn "ufw не включён (режим --defaults). Включите вручную: ufw enable"
  elif ask_yn "Включить ufw сейчас?" n; then
    if ufw --force enable >/dev/null; then SVC_CHANGES+=("ufw: выключен → включён"); ok "ufw включён"; else warn "Не удалось включить ufw"; fi
  else
    warn "ufw остаётся выключенным — фаервол не защищает сервер."
  fi
fi

# Скрипт отката в каталоге бэкапов
cat >"$BACKUP_DIR/restore.sh" <<EOF
#!/usr/bin/env bash
# Откат настроек SSH, сделанных ssh-harden.sh ($STAMP)
set -e
[[ \$EUID -eq 0 ]] || { echo "Запустите от root"; exit 1; }
cp -p "$BK/sshd_config" "$CONF"
[ -d "$BK/sshd_config.d" ] && cp -pr "$BK/sshd_config.d/." "$DROPDIR/"
ufw allow "$OLD_PORT/tcp"
$( ((SOCKET)) && echo 'systemctl enable --now ssh.socket || true' )
sshd -t
systemctl restart "$SVC"
echo "Готово: SSH снова на порту $OLD_PORT. Правило нового порта $PORT оставлено, удалить: ufw delete allow $PORT/tcp"
EOF
chmod 700 "$BACKUP_DIR/restore.sh"
ok "Создан скрипт отката: restore.sh"
((DEFAULTS)) || sleep 1

# ───────────────────────── Шаг 7. Итоговый отчёт ─────────────────────────
HOSTADDR=$(hostname -I 2>/dev/null | awk '{print $1}'); HOSTADDR=${HOSTADDR:-<host>}

CH_CONF_ADD=0; CH_CONF_DEL=0; CH_DROP=0; CH_UFW_ADD=0; CH_UFW_DEL=0; CH_PARAMS=0; CH_ANY=0
CH_LIST=()
TMPD=""

cnt() { local n; n=$(grep -c "$1" "$2" 2>/dev/null); echo "${n:-0}"; }

compute_changes() { # снимок «после», diff'ы и счётчики
  local k eff o
  TMPD=$(mktemp -d)
  mkdir -p "$BACKUP_DIR/after/sshd_config.d"
  cp -p "$CONF" "$BACKUP_DIR/after/sshd_config"
  [[ -d $DROPDIR ]] && cp -pr "$DROPDIR/." "$BACKUP_DIR/after/sshd_config.d/" 2>/dev/null
  ufw status >"$BACKUP_DIR/after/ufw-status-after.txt" 2>&1
  sshd -T 2>/dev/null | sort >"$BACKUP_DIR/after/effective-after.txt"

  diff -u --label "ДО    $CONF" --label "ПОСЛЕ $CONF" "$BK/sshd_config" "$CONF" >"$TMPD/conf.diff"
  diff -ruN "$BK/sshd_config.d" "$BACKUP_DIR/after/sshd_config.d" 2>/dev/null \
    | sed -E "/^diff /d; s#$BK/sshd_config.d#ДО:    $DROPDIR#; s#$BACKUP_DIR/after/sshd_config.d#ПОСЛЕ: $DROPDIR#; s#[[:space:]][0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:.]+ [+-][0-9]{4}\$##" >"$TMPD/drop.diff"
  diff -u --label "ufw ДО" --label "ufw ПОСЛЕ" "$BK/ufw-status-before.txt" "$BACKUP_DIR/after/ufw-status-after.txt" >"$TMPD/ufw.diff"
  diff -u --label "sshd -T ДО" --label "sshd -T ПОСЛЕ" "$BK/effective-before.txt" "$BACKUP_DIR/after/effective-after.txt" >"$TMPD/eff.diff"

  CH_CONF_ADD=$(cnt '^+[^+]' "$TMPD/conf.diff"); CH_CONF_DEL=$(cnt '^-[^-]' "$TMPD/conf.diff")
  CH_UFW_ADD=$(cnt '^+[^+]' "$TMPD/ufw.diff");   CH_UFW_DEL=$(cnt '^-[^-]' "$TMPD/ufw.diff")
  CH_DROP=${#DROP_CHANGED[@]}

  CH_LIST=(); CH_PARAMS=0
  for k in "${ORDER[@]}"; do
    eff=$(cur_val "$k"); o=${OLD[$k]:-}
    if [[ ${o,,} != "${eff,,}" ]]; then CH_PARAMS=$((CH_PARAMS+1)); CH_LIST+=("$k|${o:--}|${eff:--}"); fi
  done
  CH_ANY=$((CH_CONF_ADD + CH_CONF_DEL + CH_DROP + CH_UFW_ADD + CH_UFW_DEL + CH_PARAMS + ${#CREATED_USERS[@]} + ${#KEYS_ADDED[@]}))

  catd() { if [[ -s $1 ]]; then cat "$1"; else echo "(без изменений)"; fi; }
  {
    echo "# ssh-harden — изменения запуска $(fmt_stamp "$STAMP") на $(hostname)"
    echo "# Строки с '-' удалены, с '+' добавлены. Оригиналы: $BK/"
    echo; echo "##### 1. $CONF";            catd "$TMPD/conf.diff"
    echo; echo "##### 2. $DROPDIR/*.conf";  catd "$TMPD/drop.diff"
    echo; echo "##### 3. Правила ufw";      catd "$TMPD/ufw.diff"
    echo; echo "##### 4. Фактическая конфигурация (sshd -T)"; catd "$TMPD/eff.diff"
  } >"$BACKUP_DIR/changes.diff"
}

show_diff() { # show_diff файл — цветной diff
  local f=$1 l
  if [[ ! -s $f ]]; then echo -e "  ${D}(без изменений)${N}"; return; fi
  while IFS= read -r l; do
    l=${l:0:$CLIPW}
    case $l in
      '+++'*|'---'*) printf '  %s%s%s\n' "$D" "$l" "$N" ;;
      '@@'*)         printf '  %s%s%s\n' "$C" "$l" "$N" ;;
      '+'*)          printf '  %s%s%s\n' "$G" "$l" "$N" ;;
      '-'*)          printf '  %s%s%s\n' "$R" "$l" "$N" ;;
      *)             printf '  %s\n' "$l" ;;
    esac
  done <"$f"
}

chtag() { # chtag 1|0 "текст"
  if [[ $1 == 1 ]]; then echo -e "  ${Y}${B}$(pad "[ИЗМЕНЕНО]" 17)${N}$2"
  else echo -e "  ${D}$(pad "[БЕЗ ИЗМЕНЕНИЙ]" 17)$2${N}"; fi
}

changes_summary() { # сводка «что именно изменилось» — общая для экрана и отчёта
  local k o n
  chtag $((CH_CONF_ADD + CH_CONF_DEL > 0 ? 1 : 0)) "sshd_config: +$CH_CONF_ADD / −$CH_CONF_DEL строк"
  chtag $((CH_PARAMS > 0 ? 1 : 0))                 "параметры sshd: изменено $CH_PARAMS из ${#ORDER[@]}"
  chtag $((CH_DROP > 0 ? 1 : 0))                   "drop-in файлы: изменено ${CH_DROP}"
  chtag $((CH_UFW_ADD + CH_UFW_DEL > 0 ? 1 : 0))   "правила ufw: +$CH_UFW_ADD / −$CH_UFW_DEL строк"
  chtag 1                                          "служба $SVC перезапущена"
  chtag $((${#CREATED_USERS[@]} > 0 ? 1 : 0))      "созданные пользователи: ${#CREATED_USERS[@]}"
  chtag $((${#KEYS_ADDED[@]} > 0 ? 1 : 0))         "добавленные ключи: ${#KEYS_ADDED[@]}"
  if [[ -n $DRIFT_NOTE ]]; then
    echo -e "  ${Y}$(pad "[ВНИМАНИЕ]" 17)${N}$DRIFT_NOTE"
  fi
  if ((CH_ANY == 0)); then
    echo; echo -e "  ${G}${B}Конфигурация уже соответствовала выбранным значениям — изменений нет.${N}"
  fi
}

print_report() { # полный отчёт на всю ширину терминала
  local W=$((COLS-2 < 72 ? COLS-2 : 72)) k eff o st u sudo_mark d w f i e
  CLIPW=$((COLS-2))
  echo -e "${C}${B}$(rep ━ $W)${N}"
  echo -e "${B}  ОТЧЁТ SSH HARDENING · $(fmt_stamp "$STAMP") · $(hostname)${N}"
  echo -e "${C}${B}$(rep ━ $W)${N}"

  section "1. Что изменилось (сводка)"
  changes_summary

  section "2. Параметры sshd: было → стало"
  echo -e "  ${D}$(pad Параметр 24)$(pad Было 22)$(pad Стало 22)Статус${N}"
  for k in "${ORDER[@]}"; do
    eff=$(cur_val "$k"); o=${OLD[$k]:-}
    if [[ ${o,,} == "${eff,,}" ]]; then st="${D}без изменений${N}"; else st="${Y}${B}изменено${N}"; fi
    echo -e "  $(pad "$k" 24)$(pad "${o:--}" 22)$(pad "${eff:--}" 22)$st"
  done

  section "3. Точные изменения в файлах (diff)"
  echo -e "  ${B}3.1 $CONF${N}";  show_diff "$TMPD/conf.diff"
  echo; echo -e "  ${B}3.2 $DROPDIR/*.conf${N}"; show_diff "$TMPD/drop.diff"
  echo; echo -e "  ${B}3.3 Правила ufw${N}"; show_diff "$TMPD/ufw.diff"
  echo; echo -e "  ${D}Полный diff (включая sshd -T): $BACKUP_DIR/changes.diff${N}"

  section "4. Службы и фаервол"
  if ((${#SVC_CHANGES[@]})); then for e in "${SVC_CHANGES[@]}"; do echo -e "  ${G}•${N} $e"; done
  else echo -e "  ${D}Без изменений${N}"; fi
  kv "ufw до"    "$UFW_WAS"
  kv "ufw после" "$(ufw status | head -1)"
  echo -e "  ${D}Текущие правила:${N}"
  ufw status numbered | sed '1,/^$/d' | sed 's/^/    /' | clip

  section "5. Пользователи и ключи"
  if ((${#CREATED_USERS[@]})); then echo -e "  ${G}Создано:${N} ${CREATED_USERS[*]}"; fi
  for u in "${ALLOWED[@]}"; do
    sudo_mark="без sudo"; id -nG "$u" | grep -qwE 'sudo|wheel|admin' && sudo_mark="sudo"
    echo -e "  ${B}$u${N} ${D}($sudo_mark, ключей: $(key_count "$u"))${N}"
    ssh-keygen -l -f "$(user_af "$u")" 2>/dev/null | sed 's/^/      /' | clip
  done
  if ((${#KEYS_ADDED[@]})); then
    echo -e "  ${D}Добавлено в этом запуске:${N}"
    for k in "${KEYS_ADDED[@]}"; do echo "      + $k" | clip; done
  fi

  section "6. Журнал действий"
  for d in "${DONE[@]}"; do echo -e "  ${G}[OK]${N} $d"; done

  section "7. История запусков"
  if ((PREV_COUNT > 0)); then
    echo -e "  ${D}Предыдущие (последние 5 из $PREV_COUNT):${N}"; list_prev | clip
  else
    echo -e "  ${D}Это был первый запуск${N}"
  fi
  echo -e "  ${B}Этот запуск:${N} $(fmt_stamp "$STAMP")  $SUMMARY"
  [[ -n $DRIFT_NOTE ]] && echo -e "  ${Y}$DRIFT_NOTE${N}  ${D}(diff: drift-since-previous.diff)${N}"
  kv "Индекс всех запусков" "$HISTORY"

  section "8. Где лежат бэкапы"
  kv "Корневая папка"        "${G}${B}$BACKUP_ROOT/${N}"
  kv "Папка этого запуска"   "${G}${B}$BACKUP_DIR/${N}"
  kv "Конфиг sshd (рядом)"   "${G}${B}$BAK${N}"
  kv "  ├ backup/"           "оригиналы до изменений:"
  kv "  │   sshd_config, sshd_config.d/, ufw/" ""
  kv "  │   ufw-status-before.txt, effective-before.txt" ""
  kv "  ├ after/"            "состояние после изменений"
  kv "  ├ changes.diff"      "что именно изменилось"
  kv "  ├ report.txt"        "этот отчёт"
  kv "  ├ restore.sh"        "автоматический откат"
  kv "  └ summary.txt"       "краткий итог (для списка запусков)"

  section "9. Предупреждения"
  if ((${#WARNS[@]})); then
    for w in "${WARNS[@]}"; do echo -e "  ${Y}[ВНИМАНИЕ]${N} $w"; done
  else
    echo -e "  ${G}Предупреждений нет${N}"
  fi

  section "10. Как откатиться"
  echo "  Автоматически:"
  echo -e "    ${B}sudo bash $BACKUP_DIR/restore.sh${N}"
  echo "  Вручную:"
  echo "    cp $BAK $CONF && systemctl restart $SVC"
  echo "  Нет доступа по SSH — зайдите через консоль хостинга (VNC/KVM)."
  echo
  bar "$BGR" "⚠  НЕ ЗАКРЫВАЙТЕ ТЕКУЩУЮ СЕССИЮ!"
  bar "$BGR" "Откройте НОВОЕ окно терминала и проверьте вход:"
  bar "$BGG" "ssh -p $PORT ${ALLOWED[0]}@$HOSTADDR"
  echo
  echo -e "  ${B}Бэкап:${N} ${G}${B}$BACKUP_DIR/${N}"
  echo
}

summary_screen() { # краткая сводка слева, панель справа
  local item k o n
  section "Что изменилось"
  changes_summary
  if ((CH_PARAMS > 0)); then
    echo; echo -e "  ${D}$(pad Параметр 24)$(pad Было 20)Стало${N}"
    for item in "${CH_LIST[@]}"; do
      IFS='|' read -r k o n <<<"$item"
      echo -e "  $(pad "$k" 24)$(pad "${o:0:19}" 20)${B}${n:0:22}${N}"
    done
  fi
  section "Бэкап"
  echo -e "  ${G}${B}$BACKUP_DIR/${N}"
  echo -e "  ${G}${B}$BAK${N}"
  echo -e "  ${D}Что именно изменилось: changes.diff · откат: restore.sh${N}"
  echo
  bar "$BGR" "⚠  НЕ ЗАКРЫВАЙТЕ ТЕКУЩУЮ СЕССИЮ!"
  bar "$BGR" "Откройте НОВОЕ окно и проверьте вход:"
  bar "$BGG" "ssh -p $PORT ${ALLOWED[0]}@$HOSTADDR"
  echo
}

step 7 "Итоговый отчёт"
STEP_ST[7]=done
compute_changes
draw_panel

if ((CH_ANY == 0)); then
  SUMMARY="изменений нет (уже настроено)"
else
  SUMMARY="порт ${OLD[Port]:-$OLD_PORT}→${NEW[Port]} · изм. параметров: $CH_PARAMS · ключей +${#KEYS_ADDED[@]}"
fi
echo "$SUMMARY" >"$BACKUP_DIR/summary.txt"
printf '%s | %s | %s\n' "$(fmt_stamp "$STAMP")" "$STAMP" "$SUMMARY" >>"$HISTORY"
chmod 600 "$HISTORY" "$BACKUP_DIR/summary.txt" "$BACKUP_DIR/changes.diff"

TMP_REPORT=$(mktemp)
print_report >"$TMP_REPORT"
sed 's/\x1b\[[0-9;]*m//g' "$TMP_REPORT" >"$BACKUP_DIR/report.txt"
chmod 600 "$BACKUP_DIR/report.txt"

if ((DEFAULTS)); then
  cat "$TMP_REPORT"
else
  summary_screen
  read -r -p "  ⏎ Enter — показать полный отчёт... " _
  clear_screen
  cat "$TMP_REPORT"
fi
rm -rf "$TMP_REPORT" "$TMPD"
echo -e "${D}  Отчёт сохранён: $BACKUP_DIR/report.txt${N}"
