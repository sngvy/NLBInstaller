# NLBInstaller

## Описание

Классификация входящих IPv4/IPv6 через proxycheck.io и ip-api.com с блокировкой немобильных адресов через ipset. Поддерживает анализ журнала Xray или conntrack и исключения для доверенных адресов. Возможны ошибки классификации.

Поддерживаемые системы: Debian/Ubuntu; root, systemd, cron.

## Установка

```bash
sudo bash -c 's=$(curl -fsSL https://raw.githubusercontent.com/sngvy/NLBInstaller/main/NLBInstaller.sh) && [[ -n $s ]] && bash <(printf "%s\n" "$s")'
```

## Настройка

- **Ключи API:** proxycheck.io и ip-api.com (необязательно).
- **Прокси:** адрес прокси для запросов к API и GitHub (необязательно).
- **Источник IP:** `xray` — access.log; `conntrack` — сетевые соединения.
- **Файрвол:** UFW или iptables (FILTER); для SNAT/DNAT используйте conntrack + iptables.

## Удаление

```bash
sudo bash -c 's=$(curl -fsSL https://raw.githubusercontent.com/sngvy/NLBInstaller/main/NLBInstaller.sh) && [[ -n $s ]] && bash <(printf "%s\n" "$s") --uninstall'
```

## Файлы и службы

| Путь | Назначение |
|---|---|
| `/etc/nlb/nlb.conf` | Конфигурация |
| `/usr/local/etc/nlb_whitelist.txt` | Общий список доверенных адресов |
| `/usr/local/etc/nlb_whitelist.local.txt` | Локальные дополнения whitelist |
| `/var/lib/nlb/` | Состояние и кэш |
| `/usr/local/bin/update-nlb.sh` | Обновление и управление фильтрацией |
| `/var/log/nlb_update.log` | Журнал обновлений |
| `/var/log/nlb_decisions.log` | Журнал решений классификации |
| `/etc/logrotate.d/nlb` | Ротация журналов |

| Служба | Назначение |
|---|---|
| `nlb-ipset.service` | Восстановление ipset и правил при загрузке |
| `cron` | Обработка адресов каждые 2 минуты |

Дополнительные настройки в `/etc/nlb/nlb.conf`:

- `BAN_TTL`, `OK_TTL`, `ERR_TTL` — сроки кэша в секундах.
- `PROXYCHECK_DAILY_LIMIT`, `IPAPI_MIN_INTERVAL` — ограничения запросов к API.
- `MAX_PENDING` — максимальный размер очереди.
- `WL_INTERVAL`, `CONNTRACK_INTERVAL` — интервалы обработки whitelist и conntrack.
- `LOG_FILE` — путь к журналу Xray.

## Диагностика

```bash
# Проверка защиты
sudo /usr/local/bin/update-nlb.sh verify

# Список ipset
sudo ipset list -n

# Расписание cron
sudo crontab -l

# Состояние службы
systemctl status nlb-ipset.service

# Последние решения классификации
sudo tail -n 50 /var/log/nlb_decisions.log
```
