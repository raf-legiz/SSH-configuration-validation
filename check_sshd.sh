#!/usr/bin/env bash
# =============================================================================
# port_picker.sh — меню подбора (случайного) порта для SSH на Ubuntu
# =============================================================================
# Что умеет:
#   1) Подобрать случайный СВОБОДНЫЙ порт в заданном диапазоне
#   2) Ввести порт вручную (с проверкой: число, диапазон, занят ли, зарезервирован ли)
#   3) Изменить диапазон, из которого выбирается случайный порт
#   4) Показать текущие настройки и текущий Port из sshd_config
#   5) Применить выбранный порт в sshd_config (с бэкапом и проверкой sshd -t)
#   0) Выход
#
# Запуск:
#   bash port_picker.sh            # подбор и проверка (без root)
#   sudo bash port_picker.sh       # нужен root только для пункта 5 (применение)
#
# Как изменять скрипт:
#   - Все настройки по умолчанию — в блоке "НАСТРОЙКИ" ниже.
#   - Каждая функция делает ОДНУ вещь; новые пункты меню добавляются
#     в функции show_menu() и в блок case внутри main().
# =============================================================================

# -----------------------------------------------------------------------------
# НАСТРОЙКИ (меняйте здесь)
# -----------------------------------------------------------------------------

# Диапазон для случайного порта. 1024 и ниже — привилегированные порты,
# их лучше не трогать. Верхняя граница по стандарту — 65535.
MIN_PORT=10000
MAX_PORT=65000

# Сколько раз пробовать найти свободный случайный порт, прежде чем сдаться.
MAX_ATTEMPTS=50

# Путь к конфигу sshd.
SSHD_CONFIG="/etc/ssh/sshd_config"

# Порты, которые нельзя выбирать: известные сервисы и типичные порты
# сканеров. Список можно дополнять (через пробел).
RESERVED_PORTS="21 22 23 25 53 80 110 143 443 465 587 993 995 1080 3306 3389 5432 5900 6379 8080 8443 27017"

# Выбранный порт хранится здесь. Пусто = ещё ничего не выбрано.
SELECTED_PORT=""

# -----------------------------------------------------------------------------
# ОФОРМЛЕНИЕ (цвета). Если вывод идёт не в терминал — цвета отключаются.
# -----------------------------------------------------------------------------
if [[ -t 1 ]]; then
    RED=$'\e[31m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; BOLD=$'\e[1m'; RESET=$'\e[0m'
else
    RED=""; GREEN=""; YELLOW=""; BOLD=""; RESET=""
fi

# Короткие функции для сообщений — так проще менять оформление в одном месте.
info()  { echo "${GREEN}[OK]${RESET} $*"; }
warn()  { echo "${YELLOW}[!]${RESET}  $*"; }
error() { echo "${RED}[ОШИБКА]${RESET} $*"; }

# -----------------------------------------------------------------------------
# ПРОВЕРКИ (каждая функция возвращает 0 = "да/верно", 1 = "нет/неверно")
# -----------------------------------------------------------------------------

# Проверяет, что строка — целое число (только цифры).
is_number() {
    [[ "$1" =~ ^[0-9]+$ ]]
}

# Проверяет, что порт в допустимом диапазоне 1..65535.
is_valid_port() {
    is_number "$1" && (( $1 >= 1 && $1 <= 65535 ))
}

# Проверяет, что порт входит в список RESERVED_PORTS.
is_reserved() {
    local p
    for p in $RESERVED_PORTS; do
        [[ "$p" == "$1" ]] && return 0
    done
    return 1
}

# Проверяет, слушает ли уже кто-то этот порт (TCP или UDP).
# `ss -tuln` — список слушающих сокетов; ищем строку, оканчивающуюся на ":ПОРТ".
is_in_use() {
    ss -tuln 2>/dev/null | awk '{print $5}' | grep -qE "[:.]$1$"
}

# Полная проверка порта. Печатает причину, если порт не подходит.
# Возвращает 0, если порт можно использовать.
check_port() {
    local port="$1"

    if ! is_valid_port "$port"; then
        error "«$port» — не порт. Нужно число от 1 до 65535."
        return 1
    fi
    if (( port < 1024 )); then
        warn "Порт $port < 1024 — привилегированный. Лучше выбрать выше."
        return 1
    fi
    if is_reserved "$port"; then
        error "Порт $port в списке зарезервированных (RESERVED_PORTS)."
        return 1
    fi
    if is_in_use "$port"; then
        error "Порт $port уже занят другой службой."
        return 1
    fi
    return 0
}

# -----------------------------------------------------------------------------
# ГЕНЕРАЦИЯ СЛУЧАЙНОГО ПОРТА
# -----------------------------------------------------------------------------

# Возвращает (печатает) один случайный порт из диапазона MIN_PORT..MAX_PORT.
# shuf — стандартная утилита Ubuntu: -i задаёт диапазон, -n1 берёт одно число.
random_port() {
    shuf -i "${MIN_PORT}-${MAX_PORT}" -n 1
}

# Пытается найти СВОБОДНЫЙ случайный порт: до MAX_ATTEMPTS попыток.
# Успех -> записывает порт в SELECTED_PORT и возвращает 0.
pick_random_free_port() {
    local attempt candidate

    for (( attempt = 1; attempt <= MAX_ATTEMPTS; attempt++ )); do
        candidate=$(random_port)
        # check_port печатает причину отказа; здесь она нам не нужна — глушим вывод.
        if check_port "$candidate" >/dev/null 2>&1; then
            SELECTED_PORT="$candidate"
            info "Подобран свободный порт: ${BOLD}${SELECTED_PORT}${RESET} (попытка $attempt)"
            return 0
        fi
    done

    error "За $MAX_ATTEMPTS попыток свободный порт не найден. Расширьте диапазон (пункт 3)."
    return 1
}

# -----------------------------------------------------------------------------
# ПУНКТЫ МЕНЮ
# -----------------------------------------------------------------------------

# Пункт 1: случайный порт. Даём возможность повторить, пока не понравится.
menu_random() {
    local answer
    while true; do
        pick_random_free_port || return
        read -r -p "Взять этот порт? [y — да / n — другой / q — отмена]: " answer
        case "$answer" in
            y|Y|д|Д) info "Порт $SELECTED_PORT выбран."; return ;;
            q|Q)     SELECTED_PORT=""; warn "Выбор отменён."; return ;;
            *)       ;;  # любой другой ответ — генерируем новый порт
        esac
    done
}

# Пункт 2: ручной ввод порта.
menu_manual() {
    local port
    read -r -p "Введите порт (1024-65535): " port
    if check_port "$port"; then
        SELECTED_PORT="$port"
        info "Порт $SELECTED_PORT выбран."
    fi
}

# Пункт 3: изменение диапазона случайного выбора.
menu_set_range() {
    local new_min new_max
    read -r -p "Минимальный порт [сейчас $MIN_PORT]: " new_min
    read -r -p "Максимальный порт [сейчас $MAX_PORT]: " new_max

    # Пустой ввод = оставить как было.
    new_min=${new_min:-$MIN_PORT}
    new_max=${new_max:-$MAX_PORT}

    if ! is_valid_port "$new_min" || ! is_valid_port "$new_max"; then
        error "Оба значения должны быть числами от 1 до 65535."
        return
    fi
    if (( new_min < 1024 )); then
        error "Минимум не может быть меньше 1024."
        return
    fi
    if (( new_min >= new_max )); then
        error "Минимум должен быть меньше максимума."
        return
    fi

    MIN_PORT="$new_min"
    MAX_PORT="$new_max"
    info "Новый диапазон: $MIN_PORT-$MAX_PORT"
}

# Пункт 4: показать текущее состояние.
menu_show_status() {
    echo "-----------------------------------------"
    echo "Диапазон случайного порта : $MIN_PORT-$MAX_PORT"
    echo "Попыток подбора           : $MAX_ATTEMPTS"
    echo "Выбранный порт            : ${SELECTED_PORT:-<не выбран>}"
    if [[ -r "$SSHD_CONFIG" ]]; then
        # Берём первую незакомментированную строку Port из конфига.
        echo "Port в $SSHD_CONFIG : $(grep -E '^[[:space:]]*Port[[:space:]]+' "$SSHD_CONFIG" | head -n1 || true)"
    fi
    echo "-----------------------------------------"
}

# Пункт 5: применить порт к sshd_config.
# Шаги: проверка root -> бэкап -> замена строки Port -> проверка sshd -t ->
# перезапуск. При ошибке проверки конфиг восстанавливается из бэкапа.
menu_apply() {
    if [[ -z "$SELECTED_PORT" ]]; then
        error "Сначала выберите порт (пункт 1 или 2)."
        return
    fi
    if (( EUID != 0 )); then
        error "Для применения нужен root. Запустите: sudo bash $0"
        return
    fi

    warn "ВАЖНО: НЕ закрывайте текущую SSH-сессию, пока не проверите вход на новый порт!"
    warn "Сначала откройте порт в файрволе: ufw allow $SELECTED_PORT/tcp"
    local confirm
    read -r -p "Применить порт $SELECTED_PORT в $SSHD_CONFIG? [y/N]: " confirm
    [[ "$confirm" =~ ^[yYдД]$ ]] || { warn "Отменено."; return; }

    # 1) Бэкап с датой в имени.
    local backup="${SSHD_CONFIG}.bak.$(date +%Y%m%d-%H%M%S)"
    cp -p "$SSHD_CONFIG" "$backup" || { error "Не удалось сделать бэкап."; return; }
    info "Бэкап: $backup"

    # 2) Замена: если строка Port уже есть — меняем, иначе добавляем в конец.
    if grep -qE '^[[:space:]]*Port[[:space:]]+' "$SSHD_CONFIG"; then
        sed -i -E "s/^[[:space:]]*Port[[:space:]]+.*/Port $SELECTED_PORT/" "$SSHD_CONFIG"
    else
        echo "Port $SELECTED_PORT" >> "$SSHD_CONFIG"
    fi

    # 3) Проверка синтаксиса. Если ошибка — откат из бэкапа.
    if ! sshd -t; then
        error "sshd -t нашёл ошибку. Восстанавливаю конфиг из бэкапа."
        cp -p "$backup" "$SSHD_CONFIG"
        return
    fi

    # 4) Перезапуск. На Ubuntu с socket activation порт задаёт ssh.socket,
    #    поэтому нужен daemon-reload и перезапуск сокета (см. комментарий в sshd_config).
    systemctl daemon-reload
    if systemctl is-active --quiet ssh.socket; then
        systemctl restart ssh.socket
    fi
    systemctl restart ssh

    info "Готово. Проверьте вход В НОВОМ ОКНЕ: ssh -p $SELECTED_PORT user@server"
    warn "Если в /etc/ssh/sshd_config.d/*.conf есть свой Port — он тоже учитывается. Проверка: sshd -T | grep -i '^port'"
}

# -----------------------------------------------------------------------------
# ГЛАВНОЕ МЕНЮ
# -----------------------------------------------------------------------------

show_menu() {
    echo
    echo "${BOLD}=========== Подбор порта SSH ===========${RESET}"
    echo " 1) Случайный свободный порт"
    echo " 2) Ввести порт вручную"
    echo " 3) Изменить диапазон ($MIN_PORT-$MAX_PORT)"
    echo " 4) Показать текущие настройки"
    echo " 5) Применить порт в sshd_config"
    echo " 0) Выход"
    echo "Выбранный порт: ${BOLD}${SELECTED_PORT:-—}${RESET}"
    echo "========================================="
}

main() {
    # Проверяем, что нужные утилиты есть (ss — пакет iproute2, shuf — coreutils).
    local tool
    for tool in ss shuf awk; do
        command -v "$tool" >/dev/null 2>&1 || { error "Не найдена утилита: $tool"; exit 1; }
    done

    local choice
    while true; do
        show_menu
        read -r -p "Ваш выбор: " choice
        case "$choice" in
            1) menu_random ;;
            2) menu_manual ;;
            3) menu_set_range ;;
            4) menu_show_status ;;
            5) menu_apply ;;
            0) echo "Выход."; exit 0 ;;
            *) warn "Неизвестный пункт: «$choice»" ;;
        esac
    done
}

main
