# SSH-configuration-validation

`check_sshd.sh` — скрипт проверки конфигурации SSH-сервера (`sshd_config`) для **Ubuntu**.
Он ничего не меняет в настройках: только читает конфиг, выводит отчёт и завершается с понятным кодом возврата.

Скрипт **не нужно скачивать на сервер**: его можно запустить одной командой прямо из GitHub, он выполнится из памяти (через pipe) и не будет сохранён в файловой системе.

---

## Быстрый запуск

> Для полной проверки нужны права root (см. [«Зачем root»](#зачем-root)).

### Вариант 1. Если вы уже root

```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | bash
```

### Вариант 2. Через sudo (обычный пользователь)

```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash
```

### Проверить другой файл конфигурации

Аргументы передаются после `-s --`:

```bash
# root
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | bash -s -- /путь/к/sshd_config

# sudo
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash -s -- /путь/к/sshd_config
```

### Если нет curl

```bash
wget -qO- https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash
```

> Флаги `curl`: `-f` — не выполнять ничего при HTTP-ошибке, `-s` — без индикатора загрузки, `-S` — но показывать ошибки, `-L` — следовать редиректам.
> Конструкция `sudo bash <(curl ...)` **не работает**: `sudo` закрывает лишние файловые дескрипторы, поэтому используйте именно pipe.

---

## Что проверяет скрипт

| № | Проверка | Что считается ошибкой / предупреждением |
|---|----------|------------------------------------------|
| 1 | `Port` | ошибка, если не число 1–65535; предупреждение, если порт < 1024 |
| 2 | `PubkeyAuthentication`, `PasswordAuthentication`, `X11Forwarding` | ошибка, если значение не `yes` / `no` |
| 3 | `PermitRootLogin` | `yes` — предупреждение; `no`, `prohibit-password`, `without-password`, `forced-commands-only` — ок; остальное — ошибка |
| 4 | `LogLevel` | ошибка, если уровень не из списка: QUIET, FATAL, ERROR, INFO, VERBOSE, DEBUG, DEBUG1–3 |
| 5 | Опасная комбинация | ошибка, если ключи **и** пароли выключены одновременно (потеря доступа) |
| 6 | `AllowUsers` | предупреждение, если не задан; ошибка, если есть заглушка `USER` или пользователя нет в системе; при входе только по ключам проверяется непустой `~/.ssh/authorized_keys` |
| 7 | Синтаксис | `sshd -t` — ошибка при невалидном конфиге |
| 8 | Особенности Ubuntu | порт в правилах `ufw`; активный `ssh.socket` (порт тогда задаёт сокет, а не `Port`) |

### Зачем root

- От root скрипт использует `sshd -T`: эта команда печатает **итоговую** конфигурацию с учётом всех `Include`, в том числе `/etc/ssh/sshd_config.d/*.conf` (например, `50-cloud-init.conf`).
- Без root скрипт просто читает файл как текст и **не видит** переопределения из `sshd_config.d`. Для большинства директив действует правило «побеждает первое найденное значение», поэтому такая проверка может показать не то, что реально применяет sshd.

---

## Пример вывода

```text
Режим: sshd -T (итоговая конфигурация)
[OK] Port 45325
[OK] PubkeyAuthentication yes
[OK] PasswordAuthentication no
[OK] X11Forwarding no
[OK] PermitRootLogin no
[OK] LogLevel VERBOSE
[ОШИБКА] AllowUsers содержит заглушку USER — подставьте реальное имя
[OK] sshd -t: конфиг валиден
---
Ошибок: 1, предупреждений: 0
```

## Коды возврата

| Код | Значение |
|-----|----------|
| `0` | ошибок нет (предупреждения допустимы) |
| `1` | найдена хотя бы одна ошибка |
| `2` | конфигурационный файл не удалось прочитать |

Код возврата удобно использовать в автоматизации:

```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash && echo "SSH-конфиг в порядке"
```

---

## Следы на сервере: что остаётся, а что нет

Запуск через pipe означает, что **файл скрипта на диск не записывается**. Но полностью «без следов» не получится, и важно знать, где они остаются.

| Где | Остаётся ли след | Комментарий |
|-----|------------------|-------------|
| Файл `check_sshd.sh` на диске | нет | выполняется из pipe |
| `/tmp/sshd_t.err` | **да** (в текущей версии) | скрипт пишет туда вывод `sshd -t`, файл не удаляется |
| Каталог `/run/sshd` | возможно | `mkdir -p /run/sshd` выполняется от root; обычно каталог уже есть, а `/run` очищается при перезагрузке |
| История команд (`~/.bash_history`) | **да** | см. ниже |
| Журнал `sudo` (`/var/log/auth.log`, journald) | **да** | пишется всегда, отключать это не стоит |
| Сетевой запрос к `raw.githubusercontent.com` | на стороне сети | виден в логах прокси / файрвола, если они есть |

### Убрать запись из истории bash

На Ubuntu по умолчанию `HISTCONTROL=ignoreboth`, поэтому команда, начатая с **пробела**, в историю не попадает:

```bash
 curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash
```

(перед `curl` стоит пробел). Надёжнее на время сессии отключить запись истории:

```bash
unset HISTFILE
```

### Убрать `/tmp/sshd_t.err` и `/run/sshd` из самого скрипта

Чтобы скрипт вообще ничего не оставлял, в `check_sshd.sh` достаточно двух правок.

**1. Не писать ошибку `sshd -t` во временный файл**, а держать её в переменной (блок «7. Встроенная проверка синтаксиса»):

```bash
if command -v sshd &>/dev/null; then
  T_ERR=$(sshd -t -f "$CONF" 2>&1) \
    && ok "sshd -t: конфиг валиден" \
    || err "sshd -t: $T_ERR"
fi
```

**2. Удалять `/run/sshd`, только если его создал сам скрипт.** Вместо `mkdir -p /run/sshd`:

```bash
CREATED_RUN_SSHD=0
if [ ! -d /run/sshd ]; then
  mkdir -p /run/sshd && CREATED_RUN_SSHD=1
fi
```

и перед самой последней строкой скрипта `(( ERR == 0 ))` (она задаёт код возврата) добавить:

```bash
(( CREATED_RUN_SSHD )) && rmdir /run/sshd 2>/dev/null
```

---

## Безопасность запуска `curl | bash`

Команда выполняет код из интернета с правами root, поэтому:

- убедитесь, что ссылка ведёт на **ваш** репозиторий (`raf-legiz/SSH-configuration-validation`);
- перед первым запуском на боевом сервере просмотрите скрипт: откройте ссылку в браузере или выполните `curl -fsSL <ссылка> | less`;
- для воспроизводимости можно ссылаться не на ветку `main`, а на конкретный коммит — тогда содержимое не изменится незаметно:

  ```text
  https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/<хеш-коммита>/check_sshd.sh
  ```

## Требования

- Ubuntu (учтены `ufw` и `ssh.socket`; на других дистрибутивах часть проверок может быть неприменима)
- `bash` 4+, `curl` или `wget`
- установленный `openssh-server` (для режима `sshd -T` и проверки `sshd -t`)
- права root или `sudo` для полной проверки

## Что скрипт НЕ делает

- не редактирует `sshd_config` и файлы в `sshd_config.d`;
- не перезапускает и не перезагружает `ssh` / `sshd`;
- не меняет правила `ufw` (только подсказывает команду, если порт не открыт).
