#!/usr/bin/env bash
# ssh-harden.sh v2 — интерактивное усиление безопасности SSH (Debian/Ubuntu + ufw)
# Запуск:  sudo ./ssh-harden.sh            (интерактивно)
#          sudo ./ssh-harden.sh --defaults (рекомендуемые значения, без вопросов)
# Бэкапы и отчёт: /root/ssh-harden-backup/<дата-время>/

set -u
export LC_ALL=C.UTF-8
export PATH="$PATH:/usr/sbin:/sbin"

DEFAULTS=0
for a in "$@"; do
  case $a in
    --defaults) DEFAULTS=1 ;;
    -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
    *) echo "Неизвестный параметр: $a"; exit 1 ;;
  esac
done

# ───────────────────────── Оформление ─────────────────────────
if [[ -t 1 ]]; then
  R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; C=$'\e[36m'; B=$'\e[1m'; D=$'\e[2m'; N=$'\e[0m'
  BGR=$'\e[41;97;1m'; BGG=$'\e[42;30;1m'
else
  R=''; G=''; Y=''; C=''; B=''; D=''; N=''; BGR=''; BGG=''
fi
W=64
rep()  { local s="" i; for ((i=0;i<$2;i++)); do s+="$1"; done; printf '%s' "$s"; }
pad()  { local s=$1 w=$2 n=${#1}; printf '%s%*s' "$s" $((w>n?w-n:0)) ''; }
step() { echo; echo -e "${C}${B}▌ Шаг $1 из 7 · $2${N}"; echo -e "${D}$(rep ─ $W)${N}"; }
section() { echo; echo -e "${B}${C}■ $1${N}"; echo -e "${D}$(rep ─ $W)${N}"; }
kv()   { printf "  ${D}%s${N} %s\n" "$(pad "$1" 26)" "$2"; }
note() { echo -e "  ${D}ℹ $*${N}"; }
bar()  { echo -e "$1$(pad "  $2" $W)${N}"; }   # цветная плашка на всю ширину

DONE=(); WARNS=(); KEYS_ADDED=(); DROP_CHANGED=()
STAMP=$(date +%Y%m%d-%H%M%S)
CONF=/etc/ssh/sshd_config
BAK="$CONF.bak.$STAMP"
DROPDIR=/etc/ssh/sshd_config.d
BACKUP_ROOT=/root/ssh-harden-backup
BACKUP_DIR=""
declare -A NEW OLD

ok()       { DONE+=("$*"); echo -e "  ${G}✔${N} $*"; }
warn()     { WARNS+=("$*"); echo -e "  ${Y}⚠ [ВНИМАНИЕ]${N} $*"; }
say_warn() { echo -e "  ${Y}⚠ [ВНИМАНИЕ]${N} $*"; }
die()      {
  echo -e "\n${R}${B}✖ ОШИБКА:${N} $*" >&2
  [[ -n $BACKUP_DIR && -d $BACKUP_DIR ]] && echo -e "${D}  Бэкапы лежат здесь: $BACKUP_DIR${N}" >&2
  exit 1
}

ask_yn() { # ask_yn "вопрос" y|n
  local q=$1 d=$2 a hint
  if ((DEFAULTS)); then [[ $d == y ]]; return; fi
  [[ $d == y ]] && hint="Y/n" || hint="y/N"
  while true; do
    read -r -p "  ? $q [$hint]: " a
    a=${a:-$d}
    case ${a,,} in y|yes|д|да) return 0 ;; n|no|н|нет) return 1 ;; esac
  done
}

cur_val() { sshd -T 2>/dev/null | awk -v k="${1,,}" '$1==k{$1="";sub(/^ /,"");print;exit}'; }

# ───────────────────────── Заголовок ─────────────────────────
echo -e "${C}${B}$(rep ━ $W)${N}"
echo -e "${B}  🔐  SSH HARDENING · усиление безопасности SSH${N}"
echo -e "${D}  смена порта · вход только по ключам · ufw · бэкапы${N}"
echo -e "${C}${B}$(rep ━ $W)${N}"
((DEFAULTS)) && note "Режим --defaults: рекомендуемые значения, без вопросов"

# ───────────────────────── Шаг 1. Проверки и бэкап ─────────────────────────
step 1 "Проверки и бэкап"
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

# Бэкапы: 1) рядом с конфигом (sshd_config.bak.<дата>), 2) единый каталог со всем нужным для отката
mkdir -p "$BACKUP_ROOT" && chmod 700 "$BACKUP_ROOT"
BACKUP_DIR="$BACKUP_ROOT/$STAMP"
mkdir -p "$BACKUP_DIR/sshd_config.d" "$BACKUP_DIR/ufw" && chmod 700 "$BACKUP_DIR"
cp -p "$CONF" "$BAK" || die "Не удалось создать бэкап конфига."
cp -p "$CONF" "$BACKUP_DIR/sshd_config"
[[ -d $DROPDIR ]] && cp -pr "$DROPDIR/." "$BACKUP_DIR/sshd_config.d/" 2>/dev/null
cp -p /etc/ufw/*.rules /etc/ufw/ufw.conf "$BACKUP_DIR/ufw/" 2>/dev/null
ufw status numbered >"$BACKUP_DIR/ufw-status-before.txt" 2>&1
ok "Бэкап конфига: $BAK"
ok "Каталог бэкапов (sshd_config, drop-in, ufw): $BACKUP_DIR"

OLD_PORT=$(cur_val port); OLD_PORT=${OLD_PORT:-22}
SVC=ssh; systemctl list-unit-files 2>/dev/null | grep -q '^ssh\.service' || SVC=sshd
SOCKET=0
if systemctl is-enabled ssh.socket >/dev/null 2>&1 || systemctl is-active ssh.socket >/dev/null 2>&1; then SOCKET=1; fi
UFW_WAS=$(ufw status | head -1)

echo; echo -e "  ${B}Текущее состояние${N}"
kv "Порт SSH"               "$OLD_PORT"
kv "PasswordAuthentication" "$(cur_val passwordauthentication)"
kv "PermitRootLogin"        "$(cur_val permitrootlogin)"
kv "Служба"                 "$SVC (socket-активация: $([[ $SOCKET -eq 1 ]] && echo да || echo нет))"
kv "ufw"                    "$UFW_WAS"

rollback() {
  cp -p "$BAK" "$CONF"
  [[ -d $BACKUP_DIR/sshd_config.d ]] && cp -pr "$BACKUP_DIR/sshd_config.d/." "$DROPDIR/" 2>/dev/null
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
echo -e "\n  ${B}Обычные пользователи${N}"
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
    ans=${ans:-$DEF_ALLOW}
  fi
  bad=0
  for u in $ans; do [[ " ${USERS[*]} " == *" $u "* ]] || { echo "  Нет такого пользователя: $u"; bad=1; }; done
  ((bad)) && { ((DEFAULTS)) && die "Некорректный список пользователей."; continue; }
  [[ -n $ans ]] && break
done
read -ra ALLOWED <<<"$ans"
ok "Вход разрешён пользователям: ${ALLOWED[*]}"

# ───────────────────────── Шаг 3. Порт ─────────────────────────
step 3 "Порт SSH"

port_busy() { ss -H -tln 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1$"; }
check_port() {
  local p=$1
  [[ $p =~ ^[0-9]+$ ]] || { echo "  Нужно число."; return 1; }
  if ((p < 1024)); then say_warn "Порты < 1024 привилегированные и часто заняты системными службами."; return 1; fi
  ((p == 1024)) && { echo "  Порт должен быть больше 1024."; return 1; }
  ((p > 65535)) && { echo "  Максимум 65535."; return 1; }
  ((p == 22)) && { echo "  Порт 22 не подходит: цель — сменить порт."; return 1; }
  if [[ $p != "$OLD_PORT" ]] && port_busy "$p"; then echo "  Порт $p уже занят."; return 1; fi
  return 0
}
random_port() { local p; while true; do p=$(shuf -i 10000-65000 -n1); port_busy "$p" || { echo "$p"; return; }; done; }

if [[ $OLD_PORT != 22 ]] && check_port "$OLD_PORT" >/dev/null 2>&1; then DEF_PORT=$OLD_PORT; else DEF_PORT=$(random_port); fi

echo -e "\n  ${B}${C}▸ Port${N}"
echo -e "    ${D}Что делает${N}   TCP-порт, на котором слушает SSH"
echo -e "    ${D}Значения${N}     1025–65535 (не 22, не занят)"
echo -e "    ${D}Рекомендую${N}   ${G}$DEF_PORT${N} (нестандартный порт отсеивает массовые сканеры)"
echo -e "    ${D}Сейчас${N}       $OLD_PORT"
while true; do
  if ((DEFAULTS)); then p=$DEF_PORT; else read -r -p "  ? Ваш выбор [$DEF_PORT]: " p; p=${p:-$DEF_PORT}; fi
  check_port "$p" && break
  ((DEFAULTS)) && die "Порт $p не подходит."
done
NEW[Port]=$p
PORT=$p
ok "Выбран порт SSH: $PORT"

# ───────────────────────── Шаг 4. Публичные ключи ─────────────────────────
step 4 "Публичные ключи"

add_key() { # 0 добавлен, 1 ошибка/отмена, 2 дубликат
  local u=$1 af key tmp blob home grp fp
  af=$(user_af "$u"); home=$(dirname "$(dirname "$af")"); grp=$(id -gn "$u")
  read -r -p "  ? Вставьте публичный ключ (ssh-ed25519 AAAA... comment), пусто = отмена: " key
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
  ok "Пользователю $u добавлен ключ: $fp"
  return 0
}

for u in "${ALLOWED[@]}"; do
  echo -e "\n  ${B}Пользователь $u${N}"
  af=$(user_af "$u")
  n=$(key_count "$u")
  if ((n > 0)); then
    echo -e "  ${D}Отпечатки ключей:${N}"; ssh-keygen -l -f "$af" | sed 's/^/     /'
    if ! ((DEFAULTS)) && ask_yn "Добавить ещё один ключ?" n; then add_key "$u"; fi
  else
    ((DEFAULTS)) && die "У $u нет ключей, а в режиме --defaults их не добавить. Остановка: пароли не трогаю."
    say_warn "У $u нет ни одного ключа."
    until add_key "$u"; do
      read -r -p "  ? Повторить ввод ключа? [Y/n]: " r
      [[ ${r,,} == n ]] && die "У $u нет ключа. Остановка: вход по паролю не отключаю."
    done
  fi
  [[ $(key_count "$u") -gt 0 ]] || die "У $u нет рабочего ключа. Остановка."
  ok "У $u есть рабочий ключ (всего: $(key_count "$u"))"
done

# ───────────────────────── Шаг 5. Параметры sshd ─────────────────────────
step 5 "Параметры sshd"

ask_param() { # name desc values rec why valid_regex unsafe_regex
  local name=$1 desc=$2 vals=$3 rec=$4 why=$5 valid=$6 unsafe=$7 cur ans
  cur=$(cur_val "$name"); cur=${cur:--}
  while true; do
    if ((DEFAULTS)); then ans=$rec
    else
      echo -e "\n  ${B}${C}▸ $name${N}"
      echo -e "    ${D}Что делает${N}   $desc"
      echo -e "    ${D}Значения${N}"; echo -e "$vals" | sed 's/^/                 /'
      echo -e "    ${D}Рекомендую${N}   ${G}$rec${N} ($why)"
      echo -e "    ${D}Сейчас${N}       $cur"
      read -r -p "  ? Ваш выбор [$rec]: " ans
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
    echo -e "  ${R}✖ [ОТКАЗ]${N} Нельзя отключить и ключи, и пароли — доступа не останется. Выберите заново."
    ((DEFAULTS)) && die "Конфликт параметров."
    continue
  fi
  break
done

ask_param PermitEmptyPasswords "вход с пустым паролем" \
  "yes - пустой пароль допустим\nno  - запрещён" no "пустой пароль — открытая дверь" '^(yes|no)$' '^yes$'

while true; do
  ask_param PermitRootLogin "вход под root" \
    "yes - разрешён (в т.ч. по паролю)\nno  - запрещён полностью\nprohibit-password - только по ключу\nforced-commands-only - только ключ с заданной командой" \
    no "если есть обычный пользователь с sudo" '^(yes|no|prohibit-password|forced-commands-only)$' '^yes$'
  if [[ ${NEW[PermitRootLogin]} == no ]]; then
    if ((${#ALLOWED[@]} == 0)); then echo "  Нет пользователей в AllowUsers — запрещено."; ((DEFAULTS)) && die "Нет AllowUsers."; continue; fi
    has_sudo=0
    for u in "${ALLOWED[@]}"; do id -nG "$u" | grep -qwE 'sudo|wheel|admin' && has_sudo=1; done
    ((has_sudo)) || warn "Ни у одного из разрешённых пользователей нет sudo — администрировать будет нечем."
  fi
  break
done

ask_param X11Forwarding "проброс графических приложений через SSH" \
  "yes - разрешён\nno  - запрещён" no "если на сервере нет GUI" '^(yes|no)$' '^yes$'
ask_param LogLevel "подробность логов sshd" \
  "QUIET, FATAL, ERROR - минимум\nINFO - стандартный\nVERBOSE - плюс отпечатки ключей при входе\nDEBUG - отладка (в логах лишние данные)" \
  INFO "VERBOSE удобен для аудита" '^(QUIET|FATAL|ERROR|INFO|VERBOSE|DEBUG|DEBUG1|DEBUG2|DEBUG3)$' '^(QUIET|FATAL|DEBUG.*)$'
ask_param MaxAuthTries "число попыток входа за одно соединение" \
  "число ≥ 1 (чем меньше, тем жёстче; 3–4 — разумно)" 3 "хватает на опечатки и перебор ключей агента" '^[1-9][0-9]*$' '^([7-9]|[1-9][0-9]+)$'

NEW[AllowUsers]="${ALLOWED[*]}"
echo -e "\n  ${B}${C}▸ AllowUsers${N} = ${NEW[AllowUsers]}  ${D}(выбрано в Шаге 2)${N}"

ORDER=(Port PubkeyAuthentication PasswordAuthentication PermitEmptyPasswords PermitRootLogin X11Forwarding LogLevel MaxAuthTries AllowUsers)
echo; echo -e "  ${B}Сводка: было → станет${N}"
echo -e "  ${D}$(pad Параметр 24)$(pad Было 24)Станет${N}"
for k in "${ORDER[@]}"; do
  o=$(cur_val "$k"); OLD[$k]=$o
  if [[ ${o,,} == "${NEW[$k],,}" ]]; then mark="${D}(без изменений)${N}"; else mark="${Y}← изменится${N}"; fi
  echo -e "  $(pad "$k" 24)$(pad "${o:--}" 24)${B}${NEW[$k]}${N} $mark"
done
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
      ok "Drop-in переопределял параметры — строки закомментированы: $f"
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
  [[ ${eff,,} == "${NEW[$k],,}" ]] || warn "Фактическое значение $k = '${eff}', ожидалось '${NEW[$k]}' (переопределено где-то ещё?)"
done

# ───────────────────────── Шаг 6. ufw ─────────────────────────
step 6 "Фаервол ufw и перезапуск sshd"
ufw allow "${PORT}/tcp" >/dev/null || { rollback; die "Не удалось добавить правило ufw."; }
ok "ufw: разрешён порт ${PORT}/tcp (до перезапуска sshd)"

if ((SOCKET)); then
  note "Обнаружена socket-активация (ssh.socket): отключаю, чтобы порт брался из sshd_config."
  systemctl disable --now ssh.socket >/dev/null 2>&1
  rm -f /etc/systemd/system/ssh.service.d/00-socket.conf
  systemctl daemon-reload
  systemctl enable "$SVC" >/dev/null 2>&1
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
ok "Служба $SVC перезапущена и слушает порт $PORT"

for old in 22 "$OLD_PORT"; do
  [[ $old == "$PORT" ]] && continue
  ufw delete allow "$old/tcp" >/dev/null 2>&1
done
ufw delete allow OpenSSH >/dev/null 2>&1
ok "ufw: старые правила SSH (22/tcp, OpenSSH) удалены, если были"

UFW_ENABLED_NOW=0
if ufw status | head -1 | grep -q 'Status: active'; then
  ok "ufw активен"
else
  say_warn "ufw выключен. Правило для порта $PORT уже добавлено."
  say_warn "При включении закроются все входящие порты, кроме разрешённых (веб-сервер и др. — добавьте правила!)."
  if ((DEFAULTS)); then
    warn "ufw не включён (режим --defaults). Включите вручную: ufw enable"
  elif ask_yn "Включить ufw сейчас?" n; then
    if ufw --force enable >/dev/null; then ok "ufw включён"; UFW_ENABLED_NOW=1; else warn "Не удалось включить ufw"; fi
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
cp -p "$BACKUP_DIR/sshd_config" "$CONF"
[ -d "$BACKUP_DIR/sshd_config.d" ] && cp -pr "$BACKUP_DIR/sshd_config.d/." "$DROPDIR/"
ufw allow "$OLD_PORT/tcp"
$( ((SOCKET)) && echo 'systemctl enable --now ssh.socket || true' )
sshd -t
systemctl restart "$SVC"
echo "Готово: SSH снова на порту $OLD_PORT. Правило нового порта $PORT оставлено, удалить: ufw delete allow $PORT/tcp"
EOF
chmod 700 "$BACKUP_DIR/restore.sh"
ok "Создан скрипт отката: $BACKUP_DIR/restore.sh"

# ───────────────────────── Шаг 7. Итоговый отчёт ─────────────────────────
step 7 "Итоговый отчёт"

print_report() {
  HOSTADDR=$(hostname -I 2>/dev/null | awk '{print $1}'); HOSTADDR=${HOSTADDR:-<host>}
  echo -e "${C}${B}$(rep ━ $W)${N}"
  echo -e "${B}  ОТЧЁТ SSH HARDENING · $(date '+%Y-%m-%d %H:%M:%S') · $(hostname)${N}"
  echo -e "${C}${B}$(rep ━ $W)${N}"

  section "1. Что было сделано"
  for d in "${DONE[@]}"; do echo -e "  ${G}[OK]${N} $d"; done

  section "2. Параметры sshd (применённые значения)"
  echo -e "  ${D}$(pad Параметр 24)$(pad Было 22)$(pad Стало 22)Статус${N}"
  for k in "${ORDER[@]}"; do
    eff=$(cur_val "$k")
    if [[ ${OLD[$k],,} == "${eff,,}" && $k != Port ]] || [[ $k == Port && $OLD_PORT == "$eff" ]]; then st="${D}без изменений${N}"; else st="${G}изменено${N}"; fi
    [[ $k == Port ]] && o=$OLD_PORT || o=${OLD[$k]}
    echo -e "  $(pad "$k" 24)$(pad "${o:--}" 22)$(pad "${eff:--}" 22)$st"
  done

  section "3. Пользователи и ключи"
  for u in "${ALLOWED[@]}"; do
    sudo_mark="без sudo"; id -nG "$u" | grep -qwE 'sudo|wheel|admin' && sudo_mark="sudo"
    echo -e "  ${B}$u${N} ${D}($sudo_mark, ключей: $(key_count "$u"))${N}"
    ssh-keygen -l -f "$(user_af "$u")" 2>/dev/null | sed 's/^/      /'
  done
  if ((${#KEYS_ADDED[@]})); then
    echo -e "  ${D}Добавлено в этом запуске:${N}"
    for k in "${KEYS_ADDED[@]}"; do echo "      + $k"; done
  fi

  section "4. Фаервол ufw"
  kv "Было" "$UFW_WAS"
  kv "Стало" "$(ufw status | head -1)"
  echo -e "  ${D}Текущие правила:${N}"
  ufw status numbered | sed '1,/^$/d' | sed 's/^/    /'

  section "5. Где лежат бэкапы"
  kv "Конфиг sshd (рядом)"   "$BAK"
  kv "Каталог бэкапов"       "$BACKUP_DIR/"
  kv "  ├ sshd_config"       "копия конфига до изменений"
  kv "  ├ sshd_config.d/"    "копии drop-in файлов до изменений"
  kv "  ├ ufw/"              "правила ufw до изменений (*.rules, ufw.conf)"
  kv "  ├ ufw-status-before.txt" "вывод ufw status до изменений"
  kv "  ├ restore.sh"        "скрипт автоматического отката"
  kv "  └ report.txt"        "этот отчёт"
  if ((${#DROP_CHANGED[@]})); then
    echo -e "  ${D}Изменённые drop-in файлы (оригиналы — в $BACKUP_DIR/sshd_config.d/):${N}"
    for f in "${DROP_CHANGED[@]}"; do echo "      $f"; done
  fi

  section "6. Предупреждения"
  if ((${#WARNS[@]})); then
    for w in "${WARNS[@]}"; do echo -e "  ${Y}[ВНИМАНИЕ]${N} $w"; done
  else
    echo -e "  ${G}Предупреждений нет${N}"
  fi

  section "7. Как откатиться"
  echo "  Автоматически:"
  echo -e "    ${B}sudo bash $BACKUP_DIR/restore.sh${N}"
  echo "  Вручную:"
  echo "    cp $BAK $CONF && systemctl restart $SVC"
  echo "  Если нет доступа по SSH — зайдите через консоль хостинга (VNC/KVM) и выполните команды выше."
  echo
  bar "$BGR" "⚠  НЕ ЗАКРЫВАЙТЕ ТЕКУЩУЮ СЕССИЮ!"
  bar "$BGR" "Откройте НОВОЕ окно терминала и проверьте вход:"
  bar "$BGG" "ssh -p $PORT ${ALLOWED[0]}@$HOSTADDR"
  echo
}

TMP_REPORT=$(mktemp)
print_report >"$TMP_REPORT"
cat "$TMP_REPORT"
sed 's/\x1b\[[0-9;]*m//g' "$TMP_REPORT" >"$BACKUP_DIR/report.txt"
chmod 600 "$BACKUP_DIR/report.txt"
rm -f "$TMP_REPORT"
echo -e "${D}  Отчёт сохранён: $BACKUP_DIR/report.txt${N}"
