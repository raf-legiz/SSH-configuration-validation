#!/usr/bin/env bash
# ssh-harden.sh — интерактивное усиление безопасности SSH (Debian/Ubuntu + ufw)
# Запуск:  sudo ./ssh-harden.sh            (интерактивно)
#          sudo ./ssh-harden.sh --defaults (рекомендуемые значения, без вопросов)

set -u
export PATH="$PATH:/usr/sbin:/sbin"

DEFAULTS=0
for a in "$@"; do
  case $a in
    --defaults) DEFAULTS=1 ;;
    -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
    *) echo "Неизвестный параметр: $a"; exit 1 ;;
  esac
done

R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'
REPORT=()
STAMP=$(date +%Y%m%d-%H%M%S)
CONF=/etc/ssh/sshd_config
BAK="$CONF.bak.$STAMP"
DROPDIR=/etc/ssh/sshd_config.d
DROP_BAKS=()
declare -A NEW OLD

ok()    { REPORT+=("${G}[OK]${N} $*"); }
warn()  { REPORT+=("${Y}[ВНИМАНИЕ]${N} $*"); echo -e "${Y}[ВНИМАНИЕ]${N} $*"; }
say_warn() { echo -e "${Y}[ВНИМАНИЕ]${N} $*"; }
die()   { echo -e "${R}[ОШИБКА]${N} $*" >&2; exit 1; }

ask_yn() { # ask_yn "вопрос" y|n
  local q=$1 d=$2 a hint
  if ((DEFAULTS)); then [[ $d == y ]]; return; fi
  [[ $d == y ]] && hint="Y/n" || hint="y/N"
  while true; do
    read -r -p "$q [$hint]: " a
    a=${a:-$d}
    case ${a,,} in y|yes|д|да) return 0 ;; n|no|н|нет) return 1 ;; esac
  done
}

cur_val() { sshd -T 2>/dev/null | awk -v k="${1,,}" '$1==k{$1="";sub(/^ /,"");print;exit}'; }

# ───────────────────────── Шаг 1. Проверки и бэкап ─────────────────────────
echo -e "${B}═══ Шаг 1. Проверки и бэкап ═══${N}"
[[ $EUID -eq 0 ]] || die "Запустите от root (или через sudo)."
[[ -t 0 || $DEFAULTS -eq 1 ]] || die "Нужен интерактивный терминал (или флаг --defaults)."
command -v sshd >/dev/null || die "sshd не найден. Установите openssh-server."
command -v ssh-keygen >/dev/null || die "ssh-keygen не найден."
mkdir -p /run/sshd

if ! command -v ufw >/dev/null; then
  say_warn "ufw не установлен."
  if ask_yn "Установить ufw?" y; then
    apt-get update -qq && apt-get install -y ufw >/dev/null || die "Не удалось установить ufw."
  else
    die "Без ufw скрипт не продолжает."
  fi
fi

cp -p "$CONF" "$BAK" || die "Не удалось создать бэкап."
ok "Бэкап конфига: $BAK"

OLD_PORT=$(cur_val port); OLD_PORT=${OLD_PORT:-22}
SVC=ssh; systemctl list-unit-files 2>/dev/null | grep -q '^ssh\.service' || SVC=sshd
SOCKET=0
if systemctl is-enabled ssh.socket >/dev/null 2>&1 || systemctl is-active ssh.socket >/dev/null 2>&1; then SOCKET=1; fi

echo "Текущее состояние:"
echo "  Порт:                   $OLD_PORT"
echo "  PasswordAuthentication: $(cur_val passwordauthentication)"
echo "  PermitRootLogin:        $(cur_val permitrootlogin)"
echo "  Служба:                 $SVC  (socket-активация: $([[ $SOCKET -eq 1 ]] && echo да || echo нет))"
echo "  ufw:                    $(ufw status | head -1)"

rollback() {
  cp -p "$BAK" "$CONF"
  for f in "${DROP_BAKS[@]:-}"; do [[ -n $f ]] && cp -p "$f" "${f%.bak.*}"; done
}

# ───────────────────────── Шаг 2. Пользователи ─────────────────────────
echo; echo -e "${B}═══ Шаг 2. Пользователи ═══${N}"

list_users() { awk -F: '$3>=1000 && $3<65534 && $7!="" && $7!~/(nologin|false)$/ {print $1}' /etc/passwd; }
user_af() { echo "$(getent passwd "$1" | cut -d: -f6)/.ssh/authorized_keys"; }
key_count() {
  local af; af=$(user_af "$1")
  if [[ -s $af ]]; then ssh-keygen -l -f "$af" 2>/dev/null | wc -l; else echo 0; fi
}

create_user() {
  local name
  while true; do
    read -r -p "Имя нового пользователя: " name
    [[ $name =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { echo "Допустимо: a-z, 0-9, _ и -, начинать с буквы."; continue; }
    id "$name" >/dev/null 2>&1 && { echo "Пользователь уже существует."; continue; }
    break
  done
  adduser --disabled-password --gecos "" "$name" >/dev/null || die "Не удалось создать пользователя."
  if getent group sudo >/dev/null; then usermod -aG sudo "$name"; else usermod -aG wheel "$name" 2>/dev/null; fi
  ok "Создан пользователь $name (в группе sudo)"
  echo "Вход по паролю через SSH будет отключён; пароль нужен только для sudo."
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
echo "Обычные пользователи:"
for u in "${USERS[@]}"; do
  n=$(key_count "$u")
  echo "  - $u  [ключей: $n]$([[ $n -gt 0 ]] && echo ' ✓')"
done

DEF_ALLOW=$(cur_val allowusers)
valid_def=1
for u in $DEF_ALLOW; do [[ " ${USERS[*]} " == *" $u "* ]] || valid_def=0; done
if [[ -z $DEF_ALLOW || $valid_def -eq 0 ]]; then DEF_ALLOW="${USERS[*]}"; fi

while true; do
  if ((DEFAULTS)); then ans=$DEF_ALLOW
  else
    read -r -p "Каким пользователям разрешить вход (через пробел) [$DEF_ALLOW]: " ans
    ans=${ans:-$DEF_ALLOW}
  fi
  bad=0
  for u in $ans; do [[ " ${USERS[*]} " == *" $u "* ]] || { echo "Нет такого пользователя: $u"; bad=1; }; done
  ((bad)) && { ((DEFAULTS)) && die "Некорректный список пользователей."; continue; }
  [[ -n $ans ]] && break
done
read -ra ALLOWED <<<"$ans"
ok "AllowUsers: ${ALLOWED[*]}"

# ───────────────────────── Шаг 3. Порт ─────────────────────────
echo; echo -e "${B}═══ Шаг 3. Порт ═══${N}"

port_busy() { ss -H -tln 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1$"; }
check_port() {
  local p=$1
  [[ $p =~ ^[0-9]+$ ]] || { echo "Нужно число."; return 1; }
  if ((p < 1024)); then say_warn "Порты < 1024 привилегированные и часто заняты системными службами."; return 1; fi
  ((p == 1024)) && { echo "Порт должен быть больше 1024."; return 1; }
  ((p > 65535)) && { echo "Максимум 65535."; return 1; }
  ((p == 22)) && { echo "Порт 22 не подходит: цель — сменить порт."; return 1; }
  if [[ $p != "$OLD_PORT" ]] && port_busy "$p"; then echo "Порт $p уже занят."; return 1; fi
  return 0
}
random_port() { local p; while true; do p=$(shuf -i 10000-65000 -n1); port_busy "$p" || { echo "$p"; return; }; done; }

if [[ $OLD_PORT != 22 ]] && check_port "$OLD_PORT" >/dev/null 2>&1; then DEF_PORT=$OLD_PORT; else DEF_PORT=$(random_port); fi

echo -e "${B}─── Port ───${N}"
echo "Что делает: TCP-порт, на котором слушает SSH."
echo "Значения:   1025–65535"
echo "Рекомендую: $DEF_PORT (нестандартный порт отсеивает массовые сканеры)"
echo "Сейчас:     $OLD_PORT"
while true; do
  if ((DEFAULTS)); then p=$DEF_PORT; else read -r -p "Ваш выбор [$DEF_PORT]: " p; p=${p:-$DEF_PORT}; fi
  check_port "$p" && break
  ((DEFAULTS)) && die "Порт $p не подходит."
done
NEW[Port]=$p
PORT=$p

# ───────────────────────── Шаг 4. Публичные ключи ─────────────────────────
echo; echo -e "${B}═══ Шаг 4. Публичные ключи ═══${N}"

add_key() { # add_key user -> 0 добавлен, 1 ошибка/отмена, 2 дубликат
  local u=$1 af key tmp blob home grp
  af=$(user_af "$u"); home=$(dirname "$(dirname "$af")"); grp=$(id -gn "$u")
  read -r -p "Вставьте публичный ключ (ssh-ed25519 AAAA... comment), пусто = отмена: " key
  key=$(sed 's/^[[:space:]]*//;s/[[:space:]]*$//' <<<"$key")
  [[ -z $key ]] && return 1
  [[ $key == *PRIVATE* ]] && { echo "Это приватный ключ! Нужен публичный (.pub)."; return 1; }
  tmp=$(mktemp); echo "$key" >"$tmp"
  if ! ssh-keygen -l -f "$tmp" >/dev/null 2>&1; then rm -f "$tmp"; echo "Неверный формат ключа."; return 1; fi
  rm -f "$tmp"
  blob=$(awk '{for(i=1;i<=NF;i++) if($i ~ /^(ssh-|ecdsa-|sk-)/){print $(i+1); exit}}' <<<"$key")
  if [[ -s $af ]] && grep -qF -- "$blob" "$af"; then echo "Такой ключ уже есть — не добавляю."; return 2; fi
  install -d -m 700 -o "$u" -g "$grp" "$home/.ssh"
  [[ -f $af ]] || install -m 600 -o "$u" -g "$grp" /dev/null "$af"
  [[ -s $af && -n $(tail -c1 "$af") ]] && echo >>"$af"
  echo "$key" >>"$af"
  chmod 600 "$af"; chown "$u:$grp" "$af"
  echo "Ключ добавлен."
  return 0
}

for u in "${ALLOWED[@]}"; do
  echo -e "${B}Пользователь $u${N}"
  af=$(user_af "$u")
  n=$(key_count "$u")
  if ((n > 0)); then
    echo "Ключи (отпечатки):"; ssh-keygen -l -f "$af" | sed 's/^/   /'
    if ! ((DEFAULTS)) && ask_yn "Добавить ещё один ключ?" n; then add_key "$u"; fi
  else
    ((DEFAULTS)) && die "У $u нет ключей, а в режиме --defaults их не добавить. Остановка: пароли не трогаю."
    echo "У $u нет ни одного ключа."
    until add_key "$u"; do
      read -r -p "Повторить ввод ключа? [Y/n]: " r
      [[ ${r,,} == n ]] && die "У $u нет ключа. Остановка: вход по паролю не отключаю."
    done
  fi
  [[ $(key_count "$u") -gt 0 ]] || die "У $u нет рабочего ключа. Остановка."
  ok "У $u есть рабочий ключ ($(key_count "$u") шт.)"
done

# ───────────────────────── Шаг 5. Параметры sshd ─────────────────────────
echo; echo -e "${B}═══ Шаг 5. Параметры sshd ═══${N}"

ask_param() { # name desc values rec why valid_regex unsafe_regex
  local name=$1 desc=$2 vals=$3 rec=$4 why=$5 valid=$6 unsafe=$7 cur ans
  cur=$(cur_val "$name"); cur=${cur:-—}
  while true; do
    if ((DEFAULTS)); then ans=$rec
    else
      echo; echo -e "${B}─── $name ───${N}"
      echo "Что делает: $desc"
      echo "Значения:"; echo -e "$vals" | sed 's/^/            /'
      echo "Рекомендую: $rec ($why)"
      echo "Сейчас:     $cur"
      read -r -p "Ваш выбор [$rec]: " ans
      ans=${ans:-$rec}
    fi
    if [[ $name == LogLevel ]]; then ans=${ans^^}; else ans=${ans,,}; fi
    if ! [[ $ans =~ $valid ]]; then
      echo "Недопустимое значение."; ((DEFAULTS)) && die "Некорректное значение $name."; continue
    fi
    if [[ -n $unsafe && $ans =~ $unsafe ]]; then
      say_warn "$name $ans — небезопасный выбор."
      ask_yn "Подтвердить небезопасное значение?" n || continue
      REPORT+=("${Y}[ВНИМАНИЕ]${N} Выбрано небезопасное значение: $name $ans")
    fi
    NEW[$name]=$ans
    return
  done
}

while true; do
  ask_param PubkeyAuthentication "вход по публичному ключу." \
    "yes - вход по ключу разрешён\nno  - запрещён (без паролей доступа не будет)" \
    yes "иначе входить будет нечем" '^(yes|no)$' '^no$'
  ask_param PasswordAuthentication "вход по паролю." \
    "yes - вход по паролю разрешён\nno  - только по ключу" \
    no "пароли подбираются ботами" '^(yes|no)$' '^yes$'
  if [[ ${NEW[PubkeyAuthentication]} == no && ${NEW[PasswordAuthentication]} == no ]]; then
    echo -e "${R}[ОТКАЗ]${N} Нельзя отключить и ключи, и пароли — доступа не останется. Выберите заново."
    ((DEFAULTS)) && die "Конфликт параметров."
    continue
  fi
  break
done

ask_param PermitEmptyPasswords "вход с пустым паролем." \
  "yes - пустой пароль допустим\nno  - запрещён" no "пустой пароль — открытая дверь" '^(yes|no)$' '^yes$'

while true; do
  ask_param PermitRootLogin "вход под root." \
    "yes - разрешён (в т.ч. по паролю)\nno  - запрещён полностью\nprohibit-password - только по ключу\nforced-commands-only - только ключ с заданной командой" \
    no "если есть обычный пользователь с sudo" '^(yes|no|prohibit-password|forced-commands-only)$' '^yes$'
  if [[ ${NEW[PermitRootLogin]} == no ]]; then
    if ((${#ALLOWED[@]} == 0)); then echo "Нет пользователей в AllowUsers — запрещено."; ((DEFAULTS)) && die "Нет AllowUsers."; continue; fi
    has_sudo=0
    for u in "${ALLOWED[@]}"; do id -nG "$u" | grep -qwE 'sudo|wheel|admin' && has_sudo=1; done
    ((has_sudo)) || warn "Ни у одного из разрешённых пользователей нет sudo — администрировать будет нечем."
  fi
  break
done

ask_param X11Forwarding "проброс графических приложений через SSH." \
  "yes - разрешён\nno  - запрещён" no "если на сервере нет GUI" '^(yes|no)$' '^yes$'
ask_param LogLevel "подробность логов sshd." \
  "QUIET, FATAL, ERROR - минимум\nINFO - стандартный\nVERBOSE - плюс отпечатки ключей при входе\nDEBUG - отладка (в логах попадают лишние данные)" \
  INFO "VERBOSE удобен для аудита" '^(QUIET|FATAL|ERROR|INFO|VERBOSE|DEBUG|DEBUG1|DEBUG2|DEBUG3)$' '^(QUIET|FATAL|DEBUG.*)$'
ask_param MaxAuthTries "число попыток входа за одно соединение." \
  "число ≥ 1 (чем меньше, тем жёстче; 3–4 — разумно)" 3 "хватает на опечатки и перебор ключей агента" '^[1-9][0-9]*$' '^([7-9]|[1-9][0-9]+)$'

NEW[AllowUsers]="${ALLOWED[*]}"
echo; echo "AllowUsers = ${NEW[AllowUsers]} (выбрано в Шаге 2)"

ORDER=(Port PubkeyAuthentication PasswordAuthentication PermitEmptyPasswords PermitRootLogin X11Forwarding LogLevel MaxAuthTries AllowUsers)
echo; echo -e "${B}Сводка: было → станет${N}"
printf "  %-24s %-24s → %s\n" "Параметр" "Было" "Станет"
for k in "${ORDER[@]}"; do
  o=$(cur_val "$k"); OLD[$k]=$o
  printf "  %-24s %-24s → %s\n" "$k" "${o:-—}" "${NEW[$k]}"
done
echo
ask_yn "Записать изменения в $CONF?" y || { echo "Отменено, ничего не изменено."; exit 0; }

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
      cp -p "$f" "$f.bak.$STAMP"; DROP_BAKS+=("$f.bak.$STAMP")
      cat "$t" >"$f"
      ok "Drop-in изменён: $f (бэкап: $f.bak.$STAMP)"
    fi
    rm -f "$t"
  done
  shopt -u nullglob
}

for k in "${ORDER[@]}"; do set_opt "$k" "${NEW[$k]}"; done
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
echo; echo -e "${B}═══ Шаг 6. ufw ═══${N}"
ufw allow "${PORT}/tcp" >/dev/null || { rollback; die "Не удалось добавить правило ufw."; }
ok "ufw: разрешён ${PORT}/tcp"

if ((SOCKET)); then
  echo "Обнаружена socket-активация (ssh.socket): отключаю, чтобы порт брался из sshd_config."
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
ok "sshd слушает порт $PORT"

for old in 22 "$OLD_PORT"; do
  [[ $old == "$PORT" ]] && continue
  ufw delete allow "$old/tcp" >/dev/null 2>&1
done
ufw delete allow OpenSSH >/dev/null 2>&1
ok "ufw: старые правила SSH (22/tcp, OpenSSH) удалены, если были"

if ufw status | head -1 | grep -q 'Status: active'; then
  ok "ufw активен"
else
  say_warn "ufw выключен. Правило для порта $PORT уже добавлено."
  say_warn "При включении закроются все входящие порты, кроме разрешённых (веб-сервер и др. — добавьте правила!)."
  if ((DEFAULTS)); then
    warn "ufw не включён (режим --defaults). Включите вручную: ufw enable"
  elif ask_yn "Включить ufw сейчас?" n; then
    ufw --force enable >/dev/null && ok "ufw включён" || warn "Не удалось включить ufw"
  else
    warn "ufw остаётся выключенным — фаервол не защищает сервер."
  fi
fi

# ───────────────────────── Шаг 7. Завершение ─────────────────────────
echo; echo -e "${B}═══ Итоговый отчёт ═══${N}"
for line in "${REPORT[@]}"; do echo -e "$line"; done

HOSTADDR=$(hostname -I 2>/dev/null | awk '{print $1}'); HOSTADDR=${HOSTADDR:-<host>}
echo
echo -e "${R}${B}╔══════════════════════════════════════════════════════════════╗${N}"
echo -e "${R}${B}║  НЕ ЗАКРЫВАЙТЕ ТЕКУЩУЮ СЕССИЮ!                               ║${N}"
echo -e "${R}${B}║  Откройте НОВОЕ окно и проверьте вход:                       ║${N}"
echo -e "${R}${B}╚══════════════════════════════════════════════════════════════╝${N}"
echo -e "   ${B}ssh -p $PORT ${ALLOWED[0]}@$HOSTADDR${N}"
echo "Если вход не работает — откат: cp $BAK $CONF && systemctl restart $SVC"
