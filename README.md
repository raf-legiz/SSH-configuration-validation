# SSH-configuration-validation

Небольшой bash-скрипт `check_sshd.sh`, который проверяет значения в `sshd_config` на Ubuntu и предупреждает об ошибках до того, как вы перезапустите SSH и потеряете доступ к серверу.

Скрипт **ничего не меняет** в системе: он только читает конфигурацию и выводит отчёт.

## Быстрый запуск (без скачивания на сервер)

Скрипт можно выполнить сразу по ссылке: файл не сохраняется на диск, а передаётся напрямую в `bash`.

```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash
```

Если `curl` не установлен:

```bash
wget -qO- https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash
```

Проверка другого файла конфигурации (путь передаётся после `--`):

```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash -s -- /путь/к/sshd_config
```

### Перед запуском

Скрипт выполняется с правами root, поэтому сначала можно посмотреть его содержимое:

```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | less
```

Чтобы содержимое не изменилось неожиданно, вместо `refs/heads/main` в ссылке можно указать хеш конкретного коммита.

## Что проверяется

| Проверка | Что именно |
|---|---|
| `Port` | целое число от 1 до 65535, предупреждение для портов ниже 1024 |
| `PubkeyAuthentication`, `PasswordAuthentication`, `X11Forwarding` | допустимы только `yes` и `no` |
| `PermitRootLogin` | `no`, `yes` (с предупреждением), `prohibit-password`, `without-password`, `forced-commands-only` |
| `LogLevel` | один из допустимых уровней (`QUIET`, `FATAL`, `ERROR`, `INFO`, `VERBOSE`, `DEBUG`, `DEBUG1-3`) |
| Ключи и пароли | ошибка, если выключены оба способа входа одновременно |
| `AllowUsers` | нет заглушки `USER`, пользователь существует, у него есть `authorized_keys` (при входе только по ключам) |
| Синтаксис | встроенная проверка `sshd -t` |
| Ubuntu | открыт ли порт в `ufw`, активен ли `ssh.socket` |

## Режимы работы

- **С `sudo`**: скрипт читает итоговую конфигурацию через `sshd -T`. Это важно на Ubuntu, потому что файлы из `/etc/ssh/sshd_config.d/*.conf` (например, `50-cloud-init.conf`) могут переопределять значения из основного файла.
- **Без `sudo`**: скрипт просто читает текст файла конфигурации, часть проверок будет недоступна.

## Пример рабочего конфига

```
Port 45325
PubkeyAuthentication yes
PermitRootLogin no
PasswordAuthentication no
LogLevel VERBOSE
X11Forwarding no
AllowUsers имя_пользователя
```

В `AllowUsers` нужно указать реального пользователя, а не заглушку `USER`.

## Коды возврата

| Код | Значение |
|---|---|
| `0` | ошибок нет (предупреждения допустимы) |
| `1` | найдена хотя бы одна ошибка |
| `2` | конфигурационный файл не удалось прочитать |

## Безопасное применение изменений

1. Проверьте конфиг скриптом и командой `sshd -t`.
2. Откройте новый порт в файрволе: `sudo ufw allow ПОРТ/tcp`.
3. Убедитесь, что ваш публичный ключ добавлен в `~/.ssh/authorized_keys`.
4. Перезапустите службу: `sudo systemctl restart ssh`. Если активен `ssh.socket`, выполните `sudo systemctl daemon-reload && sudo systemctl restart ssh.socket ssh`.
5. **Не закрывайте текущую сессию.** В новом окне проверьте вход: `ssh -p ПОРТ пользователь@сервер`.

## Требования

- Ubuntu (проверялось на логике современных версий с `sshd_config.d` и `ssh.socket`)
- `bash`, `curl` или `wget`
- права `sudo` для полной проверки
