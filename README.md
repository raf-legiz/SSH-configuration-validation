# SSH-configuration-validation

Скрипт `check_sshd.sh` проверяет значения в `sshd_config` на Ubuntu и предупреждает об ошибках до перезапуска SSH, чтобы вы не потеряли доступ к серверу. Скрипт только читает конфигурацию и ничего не меняет в системе.

## Запуск

Одна команда, файл на сервер не скачивается:

```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash
```

Скрипт выполняется с правами root, поэтому при желании сначала посмотрите его содержимое:

```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | less
```

## Что проверяется

- `Port`: число от 1 до 65535
- `PubkeyAuthentication`, `PasswordAuthentication`, `X11Forwarding`: только `yes` или `no`
- `PermitRootLogin` и `LogLevel`: допустимые значения
- ключи и пароли не отключены одновременно
- `AllowUsers`: нет заглушки `USER`, пользователь существует, у него есть `authorized_keys`
- синтаксис конфига через `sshd -t`
- порт открыт в `ufw`, учтён `ssh.socket` на Ubuntu

## Результат

В конце скрипт выводит число ошибок и предупреждений. Код возврата: `0` без ошибок, `1` есть ошибки, `2` конфиг не удалось прочитать.

## Пример конфига

```
Port 45325
PubkeyAuthentication yes
PermitRootLogin no
PasswordAuthentication no
LogLevel VERBOSE
X11Forwarding no
AllowUsers имя_пользователя
```

## Требования

Ubuntu, `bash`, `curl` и `sudo` для полной проверки.
