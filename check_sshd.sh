#!/usr/bin/env bash
# =============================================================================
#  ssh_audit.sh - READ-ONLY аудит конфигурации SSH-сервера (sshd)
# =============================================================================
#  Что делает:
#    * читает /etc/ssh/sshd_config (или файл, переданный первым аргументом);
#    * сам идёт по директивам "Include" и читает дополнительные файлы
#      (например /etc/ssh/sshd_config.d/*.conf, где часто лежит
#      50-cloud-init.conf с PasswordAuthentication yes);
#    * разбивает отчёт на блоки и для каждого параметра показывает:
#      значение, ФАЙЛ:СТРОКУ откуда оно взято и оценку [ OK ] / [WARN] / [INFO];
#    * находит КОНФЛИКТЫ: когда один параметр задан в нескольких файлах.
#
#  Чего скрипт НЕ делает:
#    * ничего не записывает, не редактирует, не перезапускает sshd;
#    * не создаёт временных файлов (только чтение + вывод на экран).
#    Единственная "внешняя" команда - необязательный `sshd -T` (только чтение,
#    печатает итоговую конфигурацию), и только если скрипт запущен от root.
#
#  Использование:
#    ./ssh_audit.sh                      # читает /etc/ssh/sshd_config
#    sudo ./ssh_audit.sh                 # + сверка с `sshd -T`
#    ./ssh_audit.sh /path/to/sshd_config # другой файл
#    FORCE_COLOR=1 ./ssh_audit.sh | less -R   # цвета при выводе через pager
#
#  Цвета: зелёный [ OK ] - норма, жёлтый [WARN] - можно улучшить,
#         красный [CRIT] - опасная настройка.
#
#  Основа рекомендаций: статья NetPoint "Повышение безопасности OpenSSH"
#  https://netpoint-dc.com/blog/povishenie-bezopasnosti-ssh/
# =============================================================================

set -u              # ошибка при обращении к необъявленной переменной
export LC_COLLATE=C # предсказуемая сортировка файлов при раскрытии масок (локаль UTF-8 не трогаем)

MAIN_CONF="${1:-/etc/ssh/sshd_config}"
SSH_DIR="$(dirname "$MAIN_CONF")"   # относительные Include считаются от этой папки

# --- Цвета (только если вывод идёт в терминал) --------------------------------
if [[ -t 1 || -n "${FORCE_COLOR:-}" ]]; then
  RED=$'\e[31m'; GRN=$'\e[32m'; YEL=$'\e[33m'; BLU=$'\e[34m'
  CYN=$'\e[36m'; DIM=$'\e[2m'; BLD=$'\e[1m'; RST=$'\e[0m'
else
  RED=""; GRN=""; YEL=""; BLU=""; CYN=""; DIM=""; BLD=""; RST=""
fi

# --- Хранилища данных (всё только в памяти) -----------------------------------
declare -A EFF_VAL      # ключ -> ЭФФЕКТИВНОЕ значение (первое найденное)
declare -A EFF_SRC      # ключ -> "файл:строка" этого значения
declare -A ALL_VALS     # ключ -> все значения через пробел (для списков AllowUsers и т.п.)
declare -a OCC=()       # все вхождения: "ключ|файл:строка|значение"
declare -a FILES_READ=()   # какие файлы были прочитаны, в каком порядке
declare -a MATCH_WARN=()   # найденные блоки Match
declare -a READ_ERR=()     # файлы, которые не удалось прочитать

CNT_OK=0; CNT_WARN=0; CNT_CRIT=0

# =============================================================================
#  1. ПАРСЕР КОНФИГУРАЦИИ
# =============================================================================
# Важное правило sshd: для большинства параметров ПОБЕЖДАЕТ ПЕРВОЕ значение,
# а все последующие игнорируются. Поэтому порядок чтения файлов критичен:
# если в начале sshd_config стоит "Include /etc/ssh/sshd_config.d/*.conf",
# то значения из этих файлов перекрывают всё, что написано ниже в sshd_config.
read_conf() {
  local file="$1" depth="${2:-0}"
  local n=0 line key val in_match=0 pat f

  (( depth > 5 )) && return                    # защита от зацикленных Include

  if [[ ! -r "$file" ]]; then
    READ_ERR+=("$file")
    return
  fi
  FILES_READ+=("$file")

  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))

    line="${line%%#*}"                                   # убрать комментарий
    line="${line#"${line%%[![:space:]]*}"}"              # trim слева
    line="${line%"${line##*[![:space:]]}"}"              # trim справа
    [[ -z "$line" ]] && continue                         # пустая строка

    key="${line%%[[:space:]=]*}"                         # первое слово = директива
    val="${line#"$key"}"
    val="${val#"${val%%[![:space:]=]*}"}"                # убрать пробелы/"=" перед значением
    key="${key,,}"                                       # директивы регистронезависимы

    # --- Include: рекурсивно читаем указанные файлы ---------------------------
    if [[ "$key" == "include" ]]; then
      for pat in $val; do
        [[ "$pat" != /* ]] && pat="$SSH_DIR/$pat"
        for f in $pat; do                                # раскрытие маски *.conf
          [[ -f "$f" ]] && read_conf "$f" $((depth + 1))
        done
      done
      continue
    fi

    # --- Match: дальше идут условные настройки, глобально они не действуют ---
    if [[ "$key" == "match" ]]; then
      in_match=1
      MATCH_WARN+=("$file:$n  Match $val")
      continue
    fi
    if (( in_match )); then
      MATCH_WARN+=("$file:$n    └─ $key $val")
      continue
    fi

    # --- Обычная директива: запоминаем ----------------------------------------
    OCC+=("$key|$file:$n|$val")
    if [[ -z "${EFF_VAL[$key]+x}" ]]; then               # первое значение побеждает
      EFF_VAL[$key]="$val"
      EFF_SRC[$key]="$file:$n"
    fi
    ALL_VALS[$key]+="${ALL_VALS[$key]:+ }$val"
  done < "$file"
}

# =============================================================================
#  2. ФУНКЦИИ ВЫВОДА
# =============================================================================
block() {   # заголовок блока (без правой рамки, чтобы не ломалось на кириллице)
  echo
  echo "${BLD}${BLU}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RST}"
  echo "${BLD}${BLU}  $1${RST}"
  echo "${BLD}${BLU}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RST}"
}

status_line() {   # status_line OK|WARN|CRIT|INFO  "Параметр"  "значение"  "источник"
  local tag col
  case "$1" in
    OK)   tag="[ OK ]"; col="$GRN"; CNT_OK=$((CNT_OK + 1)) ;;
    WARN) tag="[WARN]"; col="$YEL"; CNT_WARN=$((CNT_WARN + 1)) ;;
    CRIT) tag="[CRIT]"; col="$RED"; CNT_CRIT=$((CNT_CRIT + 1)) ;;
    *)    tag="[INFO]"; col="$CYN" ;;
  esac
  printf "  ${col}%s${RST} ${BLD}%-29s${RST} = %-22s ${DIM}%s${RST}\n" "$tag" "$2" "$3" "$4"
}

note() { echo "         ${DIM}↳ $1${RST}"; }

# check: универсальная проверка одного параметра
#   $1 ключ (lowercase)   $2 регэксп "хорошего" значения (пусто = только INFO)
#   $3 значение по умолчанию, если параметр не задан   $4 имя для вывода
#   $5 пояснение (почему это важно)
check() {
  local key="$1" okre="$2" def="$3" label="$4" why="$5" bad="${6:-WARN}"
  local val src
  if [[ -n "${EFF_VAL[$key]+x}" ]]; then
    val="${EFF_VAL[$key]}"; src="${EFF_SRC[$key]}"
  else
    val="$def"; src="(не задан → дефолт OpenSSH)"
  fi
  if [[ -z "$okre" ]]; then
    status_line INFO "$label" "$val" "$src"
  elif [[ "${val,,}" =~ $okre ]]; then
    status_line OK "$label" "$val" "$src"
  else
    status_line "$bad" "$label" "$val" "$src"
  fi
  [[ -n "$why" ]] && note "$why"
}

# =============================================================================
#  3. ЗАПУСК: читаем конфигурацию
# =============================================================================
echo "${BLD}SSH AUDIT (read-only)${RST}  —  $(date '+%Y-%m-%d %H:%M:%S')"
echo "Главный файл: $MAIN_CONF"
echo "Легенда: ${GRN}[ OK ]${RST} норма   ${YEL}[WARN]${RST} можно улучшить   ${RED}[CRIT]${RST} опасно   ${CYN}[INFO]${RST} справка"

if [[ ! -r "$MAIN_CONF" ]]; then
  echo "${RED}Не могу прочитать $MAIN_CONF (нет файла или нет прав). Попробуйте sudo.${RST}"
  exit 1
fi
read_conf "$MAIN_CONF"

# =============================================================================
#  БЛОК 1. Какие файлы участвуют
# =============================================================================
block "1. ФАЙЛЫ КОНФИГУРАЦИИ (порядок чтения)"
i=1
for f in "${FILES_READ[@]}"; do
  echo "  $i) $f"; i=$((i + 1))
done
for f in "${READ_ERR[@]:-}"; do
  [[ -n "$f" ]] && echo "  ${YEL}!${RST} не удалось прочитать: $f"
done
echo
echo "  ${DIM}Правило sshd: первое найденное значение параметра побеждает.${RST}"
if ls "$SSH_DIR"/sshd_config.d/*.conf >/dev/null 2>&1 && (( ${#FILES_READ[@]} == 1 )); then
  echo "  ${YEL}[WARN]${RST} в sshd_config.d есть файлы, но Include не сработал/отсутствует."
fi

# =============================================================================
#  БЛОК 2. Сеть и порт
# =============================================================================
block "2. СЕТЬ И ПОРТ"

# Port: может быть несколько строк, поэтому смотрим ALL_VALS
ports="${ALL_VALS[port]:-22}"
src="${EFF_SRC[port]:-(не задан → дефолт 22)}"
if [[ " $ports " == *" 22 "* ]]; then
  status_line WARN "Port" "$ports" "$src"
else
  status_line OK "Port" "$ports" "$src"
fi
note "Боты сканируют в первую очередь 22-й порт. Смена порта снижает шум, но НЕ заменяет ключи."

check listenaddress "" "0.0.0.0 / ::" "ListenAddress" \
  "На каких адресах слушает sshd. Можно ограничить внутренним интерфейсом."
check logingracetime '^([0-9]|[1-5][0-9]|60)s?$|^1m$' "120" "LoginGraceTime" \
  "Время на аутентификацию. Дефолт 120 сек; меньше (≈30-60) сокращает окно для атак."
if [[ -n "${EFF_VAL[protocol]+x}" ]]; then
  check protocol '^2$' "2" "Protocol" \
    "Протокол v1 небезопасен. В OpenSSH 7.4+ директива удалена (v1 больше нет)." CRIT
fi

# =============================================================================
#  БЛОК 3. Аутентификация
# =============================================================================
block "3. АУТЕНТИФИКАЦИЯ (ключи и пароли)"

check pubkeyauthentication '^yes$' "yes" "PubkeyAuthentication" \
  "Вход по публичному ключу - рекомендуемый способ."
check passwordauthentication '^no$' "yes" "PasswordAuthentication" \
  "Вход по паролю уязвим к перебору. После настройки ключей должен быть no." CRIT
check kbdinteractiveauthentication '^no$' "yes" "KbdInteractiveAuthentication" \
  "Через PAM пароль может приниматься даже при PasswordAuthentication no."
if [[ -n "${EFF_VAL[challengeresponseauthentication]+x}" ]]; then
  check challengeresponseauthentication '^no$' "yes" "ChallengeResponseAuth." \
    "Старое имя KbdInteractiveAuthentication (в новых версиях - синоним)."
fi
check usepam "" "yes" "UsePAM" \
  "С UsePAM yes проверяйте KbdInteractiveAuthentication (см. выше)."
check permitemptypasswords '^no$' "no" "PermitEmptyPasswords" \
  "Пустые пароли должны быть запрещены." CRIT
check maxauthtries '^[1-3]$' "6" "MaxAuthTries" \
  "Статья рекомендует 3. Учтите: каждая попытка ключа тоже считается."
check hostbasedauthentication '^no$' "no" "HostbasedAuthentication" \
  "Доверие по имени хоста - устаревший небезопасный способ." CRIT
check ignorerhosts '^yes$' "yes" "IgnoreRhosts" \
  "Аутентификация через .rhosts основана только на IP - должна быть отключена." CRIT
check authenticationmethods "" "-" "AuthenticationMethods" \
  "Если задан, может требовать несколько факторов подряд (например publickey,password)."

# =============================================================================
#  БЛОК 4. Root
# =============================================================================
block "4. ВХОД ПОД ROOT"
rv="${EFF_VAL[permitrootlogin]:-prohibit-password}"
rs="${EFF_SRC[permitrootlogin]:-(не задан → дефолт OpenSSH)}"
case "${rv,,}" in
  no)
    status_line OK "PermitRootLogin" "$rv" "$rs" ;;
  prohibit-password|without-password)
    status_line WARN "PermitRootLogin" "$rv" "$rs"
    note "root может входить по ключу. Строже и рекомендуемо: no." ;;
  *)
    status_line CRIT "PermitRootLogin" "$rv" "$rs"
    note "Вход root разрешён. Используйте обычного пользователя + sudo." ;;
esac
note "Вход под root мешает аудиту: непонятно, кто именно совершил действие."

# =============================================================================
#  БЛОК 5. Кому разрешён вход
# =============================================================================
block "5. ОГРАНИЧЕНИЕ ПОЛЬЗОВАТЕЛЕЙ (белые/чёрные списки)"
have_allow=0
for k in allowusers allowgroups denyusers denygroups; do
  if [[ -n "${ALL_VALS[$k]+x}" ]]; then
    status_line INFO "$k" "${ALL_VALS[$k]}" "${EFF_SRC[$k]}"
    [[ "$k" == allow* ]] && have_allow=1
  fi
done
if (( have_allow )); then
  status_line OK "Белый список" "задан" ""
else
  status_line WARN "Белый список" "НЕ задан" "(AllowUsers/AllowGroups отсутствуют)"
  note "Без него по SSH может войти любой пользователь системы."
fi
note "Порядок проверки sshd: DenyUsers → AllowUsers → DenyGroups → AllowGroups."

# =============================================================================
#  БЛОК 6. Прочее
# =============================================================================
block "6. ПРОЧИЕ ПАРАМЕТРЫ"
check x11forwarding '^no$' "no" "X11Forwarding" \
  "X11 не имеет собственной защиты; без необходимости отключайте."
check usedns "" "no" "UseDNS" \
  "Статья советует yes, но это даёт задержки при проблемах с DNS; дефолт no."
check clientaliveinterval "" "0" "ClientAliveInterval" \
  "Интервал проверки живости клиента (сек). 0 = отключено."
check clientalivecountmax "" "3" "ClientAliveCountMax" \
  "Сколько проверок подряд можно пропустить до разрыва сессии."
check loglevel '^(verbose|debug.*)$' "INFO" "LogLevel" \
  "VERBOSE пишет отпечаток ключа входа - удобно для расследований."

# =============================================================================
#  БЛОК 7. КОНФЛИКТЫ: параметр задан в нескольких местах
# =============================================================================
block "7. ВСЕ ВХОЖДЕНИЯ КЛЮЧЕВЫХ ПАРАМЕТРОВ (поиск конфликтов)"
echo "  ${DIM}Здесь видно, в каком ИМЕННО файле лежит вход по паролю и т.п.${RST}"
for k in passwordauthentication kbdinteractiveauthentication \
         permitrootlogin pubkeyauthentication permitemptypasswords; do
  found=0; declare -A seen=(); uniq_cnt=0
  for e in "${OCC[@]:-}"; do
    [[ -z "$e" ]] && continue
    IFS='|' read -r ek loc ev <<<"$e"
    [[ "$ek" != "$k" ]] && continue
    if (( found == 0 )); then echo; echo "  ${BLD}$k${RST}"; fi
    found=$((found + 1))
    mark=" "; (( found == 1 )) && mark="${GRN}◀ действует${RST}"
    [[ -z "${seen[${ev,,}]+x}" ]] && { seen[${ev,,}]=1; uniq_cnt=$((uniq_cnt + 1)); }
    printf "     %-42s %-12s %s\n" "$loc" "$ev" "$mark"
  done
  if (( found > 1 && uniq_cnt > 1 )); then
    c="$YEL"; [[ "${EFF_VAL[$k]:-}" == "yes" && "$k" == "passwordauthentication" ]] && c="$RED"
    echo "     ${c}[$([[ $c == "$RED" ]] && echo CRIT || echo WARN)] разные значения в разных файлах: работает только первое!${RST}"
  fi
  unset seen
done

# =============================================================================
#  БЛОК 8. Match
# =============================================================================
block "8. БЛОКИ Match (условные переопределения)"
if (( ${#MATCH_WARN[@]} == 0 )); then
  echo "  Блоков Match нет."
else
  echo "  ${YEL}Найдены Match-блоки. Для отдельных пользователей/адресов настройки могут отличаться:${RST}"
  for m in "${MATCH_WARN[@]}"; do echo "    $m"; done
fi

# =============================================================================
#  БЛОК 9. Фактическая конфигурация (sshd -T), только чтение
# =============================================================================
block "9. ФАКТИЧЕСКИЕ ЗНАЧЕНИЯ ИЗ ДЕМОНА (sshd -T)"
SSHD_BIN="$(command -v sshd || true)"
[[ -z "$SSHD_BIN" && -x /usr/sbin/sshd ]] && SSHD_BIN=/usr/sbin/sshd
if [[ -z "$SSHD_BIN" ]]; then
  echo "  sshd не найден в PATH - блок пропущен."
elif (( EUID != 0 )); then
  echo "  Запустите через sudo, чтобы увидеть то, что реально применяет sshd."
  echo "  ${DIM}(sshd -T только печатает итоговую конфигурацию, ничего не меняет)${RST}"
else
  "$SSHD_BIN" -T 2>/dev/null | grep -E '^(port|permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|permitemptypasswords|maxauthtries|x11forwarding|allowusers|allowgroups|denyusers|denygroups|loglevel|logingracetime|usedns) ' \
    | sed 's/^/    /' || echo "  sshd -T не вернул данных."
  echo "  ${DIM}Если значения отличаются от блоков выше - доверяйте этому блоку.${RST}"
fi

# =============================================================================
#  ИТОГ
# =============================================================================
block "ИТОГ"
echo "  ${GRN}OK: $CNT_OK${RST}     ${YEL}WARN: $CNT_WARN${RST}     ${RED}CRIT: $CNT_CRIT${RST}"
if   (( CNT_CRIT > 0 )); then echo "  ${RED}${BLD}Есть критичные проблемы - исправьте в первую очередь красные пункты.${RST}"
elif (( CNT_WARN > 0 )); then echo "  ${YEL}Критичного нет, но есть что улучшить (жёлтые пункты).${RST}"
else                          echo "  ${GRN}${BLD}Конфигурация выглядит хорошо.${RST}"; fi
echo
echo "  ${DIM}Скрипт ничего не менял. Если будете править конфигурацию:${RST}"
echo "  ${DIM} - сделайте копию: cp /etc/ssh/sshd_config /etc/ssh/sshd_config.orig${RST}"
echo "  ${DIM} - проверьте синтаксис: sudo sshd -t${RST}"
echo "  ${DIM} - НЕ закрывайте текущую сессию, пока новая не подключится успешно.${RST}"
echo
