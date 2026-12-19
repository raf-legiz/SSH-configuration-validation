# SSH-configuration-validation

Проверка конфигурации SSH-сервера (`sshd_config`) для Ubuntu. Скрипт только читает конфиг, ничего не меняет. Запускается из pipe — на диск не скачивается.

## Запуск

**От root:**
```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | bash
```

**Через sudo:**
```bash
curl -fsSL https://raw.githubusercontent.com/raf-legiz/SSH-configuration-validation/refs/heads/main/check_sshd.sh | sudo bash
```

## Очистка следов

Скрипт оставляет файл `/tmp/sshd_t.err` и, если его не было, каталог `/run/sshd`. Плюс в истории bash остаётся сама команда запуска. Выполните после проверки:

```bash
rm -f /tmp/sshd_t.err; rmdir /run/sshd 2>/dev/null; history -d $(history 1 | awk '{print $1}'); unset HISTFILE
```

> `history -d` удаляет саму эту команду очистки из истории текущей сессии, `unset HISTFILE` запрещает сохранить всю сессию в файл истории при выходе.
