# SSH-configuration-validation

Проверка конфигурации SSH-сервера (`sshd_config`) для Ubuntu. Скрипт только читает конфиг, ничего не меняет. Запускается из pipe — на диск не скачивается.

Вывод цветной: зелёный `[OK]` — норма, жёлтый `[ВНИМАНИЕ]` — стоит проверить, красный `[ОШИБКА]` — критично. Цвет включается автоматически в терминале и отключается при выводе в файл/`| less`; принудительно: `FORCE_COLOR=1 ... | less -R` или `NO_COLOR=1` для отключения.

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

Начиная с текущей версии скрипт сам за собой убирает каталог `/run/sshd`, если создавал его (через `trap cleanup EXIT` — срабатывает даже при Ctrl+C), и больше не пишет вывод `sshd -t` во временный файл. На диске после работы скрипта ничего не остаётся.

Единственный оставшийся след — сама команда запуска в истории bash. Чтобы её не сохранять:

```bash
unset HISTFILE
```

выполните это перед запуском скрипта (или начните команду запуска с пробела — на Ubuntu такие команды по умолчанию не попадают в историю).
